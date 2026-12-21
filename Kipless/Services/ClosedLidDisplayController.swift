import CoreGraphics
import Foundation
import IOKit

/// Observes lid-close transitions during an active Closed Lid session and puts
/// the built-in display to sleep when no external display is attached.
@MainActor
protocol ClosedLidDisplayControlling: AnyObject {
    var isLidClosed: Bool { get }
    func startObserving(onLidChange: @escaping @MainActor (Bool) -> Void)
    func stopObserving()
}

protocol LidStateObserving: AnyObject, Sendable {
    var isLidClosed: Bool { get }
    func start(onChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

protocol ExternalDisplayDetecting: AnyObject, Sendable {
    func hasExternalDisplay() -> Bool
}

@MainActor
protocol DisplaySleepTriggering: AnyObject {
    // Launch synchronously on the caller's actor; never wait for the process.
    func sleepDisplayNow()
}

@MainActor
final class ClosedLidDisplayController: ClosedLidDisplayControlling {
    typealias DebounceSleeper = @MainActor (Duration) async -> Void

    static let defaultDebounceDelay: Duration = .milliseconds(400)

    private let lidObserver: LidStateObserving
    private let externalDisplayDetector: ExternalDisplayDetecting
    private let displaySleepTrigger: DisplaySleepTriggering
    private let debounceDelay: Duration
    private let sleeper: DebounceSleeper

    private var observationID: UUID?
    private var lastKnownLidClosed = false
    private var pendingSleepTask: Task<Void, Never>?

    init(
        lidObserver: LidStateObserving = IOKitLidStateObserver(),
        externalDisplayDetector: ExternalDisplayDetecting = CoreGraphicsExternalDisplayDetector(),
        displaySleepTrigger: DisplaySleepTriggering = PMSetDisplaySleepTrigger(),
        debounceDelay: Duration = ClosedLidDisplayController.defaultDebounceDelay,
        sleeper: @escaping DebounceSleeper = { try? await Task.sleep(for: $0) }
    ) {
        self.lidObserver = lidObserver
        self.externalDisplayDetector = externalDisplayDetector
        self.displaySleepTrigger = displaySleepTrigger
        self.debounceDelay = debounceDelay
        self.sleeper = sleeper
    }

    var isLidClosed: Bool { lidObserver.isLidClosed }

    func startObserving(onLidChange: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard observationID == nil else { return }

        let id = UUID()
        observationID = id
        lastKnownLidClosed = lidObserver.isLidClosed
        lidObserver.start { [weak self] isClosed in
            Task { @MainActor [weak self] in
                guard let self, self.observationID == id else { return }
                onLidChange(isClosed)
                guard self.observationID == id else { return }
                self.handleLidStateChange(isClosed)
            }
        }
    }

    func stopObserving() {
        guard observationID != nil || pendingSleepTask != nil else { return }

        observationID = nil
        pendingSleepTask?.cancel()
        pendingSleepTask = nil
        lidObserver.stop()
    }

    private func handleLidStateChange(_ isClosed: Bool) {
        guard let id = observationID else { return }

        let wasClosed = lastKnownLidClosed
        lastKnownLidClosed = isClosed

        guard isClosed else {
            pendingSleepTask?.cancel()
            pendingSleepTask = nil
            return
        }

        guard !wasClosed else { return }

        pendingSleepTask?.cancel()
        pendingSleepTask = Task { @MainActor [weak self] in
            guard let self else { return }

            await self.sleeper(self.debounceDelay)

            guard !Task.isCancelled, self.observationID == id, self.lidObserver.isLidClosed else { return }
            guard !self.externalDisplayDetector.hasExternalDisplay() else { return }

            self.displaySleepTrigger.sleepDisplayNow()
        }
    }
}

// MARK: - Production macOS drivers

/// Event-driven IOKit observer for `IOPMrootDomain`'s `AppleClamshellState`.
/// No polling is used; callbacks arrive only on root-domain interest changes.
final class IOKitLidStateObserver: LidStateObserving, @unchecked Sendable {
    // The callback is immutable; the weak observer is only assigned during initialization.
    private final class CallbackContext: @unchecked Sendable {
        private(set) weak var observer: IOKitLidStateObserver?
        let onChange: @Sendable (Bool) -> Void

        init(observer: IOKitLidStateObserver, onChange: @escaping @Sendable (Bool) -> Void) {
            self.observer = observer
            self.onChange = onChange
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.kaoru.kipless.lid-observer")

    private var service: io_service_t = IO_OBJECT_NULL
    private var notificationPort: IONotificationPortRef?
    private var notification: io_object_t = IO_OBJECT_NULL
    private var contextPointer: UnsafeMutableRawPointer?
    private var lastReportedState: Bool?

    deinit {
        stop()
    }

    var isLidClosed: Bool {
        lock.lock()
        let activeService = service
        if activeService != IO_OBJECT_NULL {
            IOObjectRetain(activeService)
        }
        lock.unlock()

        if activeService != IO_OBJECT_NULL {
            defer { IOObjectRelease(activeService) }
            return Self.readClamshellState(from: activeService)
        }

        let rootDomain = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPMrootDomain")
        )
        guard rootDomain != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(rootDomain) }
        return Self.readClamshellState(from: rootDomain)
    }

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        stop()

        let rootDomain = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPMrootDomain")
        )
        guard rootDomain != IO_OBJECT_NULL else { return }

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            IOObjectRelease(rootDomain)
            return
        }

        IONotificationPortSetDispatchQueue(port, queue)

        let context = CallbackContext(observer: self, onChange: onChange)
        let pointer = Unmanaged.passRetained(context).toOpaque()
        var interestNotification: io_object_t = IO_OBJECT_NULL

        let status = IOServiceAddInterestNotification(
            port,
            rootDomain,
            kIOGeneralInterest,
            Self.interestCallback,
            pointer,
            &interestNotification
        )

        guard status == kIOReturnSuccess else {
            Unmanaged<CallbackContext>.fromOpaque(pointer).release()
            IONotificationPortDestroy(port)
            IOObjectRelease(rootDomain)
            return
        }

        let initialClosed = Self.readClamshellState(from: rootDomain)

        lock.lock()
        service = rootDomain
        notificationPort = port
        notification = interestNotification
        contextPointer = pointer
        lastReportedState = initialClosed
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let oldNotification = notification
        let oldPort = notificationPort
        let oldService = service
        let oldContext = contextPointer

        notification = IO_OBJECT_NULL
        notificationPort = nil
        service = IO_OBJECT_NULL
        contextPointer = nil
        lastReportedState = nil
        lock.unlock()

        if oldNotification != IO_OBJECT_NULL {
            IOObjectRelease(oldNotification)
        }
        if let oldPort {
            IONotificationPortDestroy(oldPort)
        }
        if oldService != IO_OBJECT_NULL {
            IOObjectRelease(oldService)
        }
        if let oldContext {
            // Drain any callback already queued on `queue` before releasing the context.
            let context = Unmanaged<CallbackContext>.fromOpaque(oldContext)
            queue.async {
                context.release()
            }
        }
    }

    private func handleInterestNotification(
        service: io_service_t,
        context: UnsafeMutableRawPointer,
        onChange: @Sendable (Bool) -> Void
    ) {
        let currentClosed = Self.readClamshellState(from: service)

        lock.lock()
        guard contextPointer == context, lastReportedState != currentClosed else {
            lock.unlock()
            return
        }
        lastReportedState = currentClosed
        lock.unlock()

        onChange(currentClosed)
    }

    private static let interestCallback: IOServiceInterestCallback = { refCon, service, _, _ in
        guard let refCon else { return }
        let context = Unmanaged<CallbackContext>.fromOpaque(refCon).takeUnretainedValue()
        context.observer?.handleInterestNotification(service: service, context: refCon, onChange: context.onChange)
    }

    private static func readClamshellState(from service: io_service_t) -> Bool {
        guard let property = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }
        return (property as? Bool) ?? false
    }
}

final class CoreGraphicsExternalDisplayDetector: ExternalDisplayDetecting {
    func hasExternalDisplay() -> Bool {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success else {
            // Fail safe: avoid turning off displays if display topology cannot be read.
            return true
        }
        guard displayCount > 0 else { return false }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        var actualCount: UInt32 = 0
        guard CGGetOnlineDisplayList(displayCount, &displays, &actualCount) == .success else {
            return true
        }

        return displays.prefix(Int(actualCount)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}

/// Triggers immediate display sleep via `/usr/bin/pmset displaysleepnow`.
///
/// On Apple Silicon macOS, writing `IORequestIdle` to `IODisplayWrangler`
/// returns `kIOReturnSuccess` without turning off the built-in display, whereas
/// `pmset displaysleepnow` turns off the display immediately without root
/// privileges and without sleeping the system.
final class PMSetDisplaySleepTrigger: DisplaySleepTriggering {
    private let launch: (Process) throws -> Void

    init(launch: @escaping (Process) throws -> Void = { try $0.run() }) {
        self.launch = launch
    }

    func sleepDisplayNow() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Keep the launch on the same actor turn as the final state checks.
        // Process.run() starts the child; waiting for its exit is unnecessary.
        try? launch(process)
    }
}
