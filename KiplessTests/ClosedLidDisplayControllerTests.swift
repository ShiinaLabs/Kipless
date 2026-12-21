import XCTest
@testable import Kipless

@MainActor
final class ClosedLidDisplayControllerTests: XCTestCase {
    private var lidObserver = FakeLidStateObserver()
    private var externalDisplayDetector = FakeExternalDisplayDetector()
    private var displaySleepTrigger = FakeDisplaySleepTrigger()
    private var sleeper = DebounceGateSleeper()
    private var controller: ClosedLidDisplayController!

    override func setUp() async throws {
        try await super.setUp()
        lidObserver = FakeLidStateObserver()
        externalDisplayDetector = FakeExternalDisplayDetector()
        displaySleepTrigger = FakeDisplaySleepTrigger()
        sleeper = DebounceGateSleeper()
        controller = ClosedLidDisplayController(
            lidObserver: lidObserver,
            externalDisplayDetector: externalDisplayDetector,
            displaySleepTrigger: displaySleepTrigger,
            debounceDelay: .milliseconds(400),
            sleeper: { [sleeper] duration in await sleeper.sleep(for: duration) }
        )
    }

    func testClosingLidWithoutExternalDisplaySleepsDisplayAfterDebounce() async {
        controller.startObserving()

        lidObserver.emit(closed: true)
        await waitUntil { self.sleeper.waiterCount == 1 }
        XCTAssertEqual(displaySleepTrigger.triggerCount, 0)
        XCTAssertEqual(sleeper.requestedDurations, [.milliseconds(400)])

        sleeper.releaseAll()
        await waitUntil { self.displaySleepTrigger.triggerCount == 1 }
        XCTAssertEqual(displaySleepTrigger.triggerCount, 1)
    }

    func testClosingLidWithExternalDisplayDoesNotSleepDisplay() async {
        externalDisplayDetector.externalDisplayConnected = true
        controller.startObserving()

        lidObserver.emit(closed: true)
        await waitUntil { self.sleeper.waiterCount == 1 }

        sleeper.releaseAll()
        await flushMainActor()
        XCTAssertEqual(displaySleepTrigger.triggerCount, 0)
    }

    func testReopeningLidDuringDebounceCancelsDisplaySleep() async {
        controller.startObserving()

        lidObserver.emit(closed: true)
        await waitUntil { self.sleeper.waiterCount == 1 }

        lidObserver.emit(closed: false)
        await flushMainActor()
        sleeper.releaseAll()
        await flushMainActor()

        XCTAssertEqual(displaySleepTrigger.triggerCount, 0)
    }

    func testStartingWhileLidAlreadyClosedDoesNotImmediatelySleepDisplay() async {
        lidObserver.setInitialClosed(true)
        controller.startObserving()

        lidObserver.emit(closed: true)
        await flushMainActor()
        XCTAssertEqual(sleeper.waiterCount, 0)
        XCTAssertEqual(displaySleepTrigger.triggerCount, 0)

        // Once opened and closed again, display sleep triggers normally.
        lidObserver.emit(closed: false)
        await flushMainActor()
        lidObserver.emit(closed: true)
        await waitUntil { self.sleeper.waiterCount == 1 }

        sleeper.releaseAll()
        await waitUntil { self.displaySleepTrigger.triggerCount == 1 }
        XCTAssertEqual(displaySleepTrigger.triggerCount, 1)
    }

    func testStoppingDuringDebounceCancelsDisplaySleepAndStopsObserver() async {
        controller.startObserving()

        lidObserver.emit(closed: true)
        await waitUntil { self.sleeper.waiterCount == 1 }

        controller.stopObserving()
        sleeper.releaseAll()
        await flushMainActor()

        XCTAssertEqual(lidObserver.stopCount, 1)
        XCTAssertEqual(displaySleepTrigger.triggerCount, 0)
    }

    func testQueuedLidCallbackDoesNotCrossSessions() async {
        controller.startObserving()
        // Enqueue a close, then restart before the MainActor processes it.
        // Reset only the physical state: the callback for the old close
        // was dispatched already and must not affect this observation.
        lidObserver.emit(closed: true)
        controller.stopObserving()
        lidObserver.setInitialClosed(false)
        controller.startObserving()

        await flushMainActor()
        XCTAssertTrue(sleeper.requestedDurations.isEmpty)

        lidObserver.emit(closed: true)
        await waitUntil { self.sleeper.waiterCount == 1 }
        sleeper.releaseAll()
        await waitUntil { self.displaySleepTrigger.triggerCount == 1 }
        XCTAssertEqual(displaySleepTrigger.triggerCount, 1)
    }

    func testPMSetLaunchHappensBeforeTriggerReturns() {
        var arguments: [String]?
        let trigger = PMSetDisplaySleepTrigger { process in
            arguments = process.arguments
        }
        trigger.sleepDisplayNow()
        XCTAssertEqual(arguments, ["displaysleepnow"])
    }

    func testWakeSessionManagerObservesLidOnlyDuringActiveClosedLidSession() async {
        let assertions = MockSleepAssertionManager()
        let helper = ImmediateSuccessLidOverrideClient()
        let displayController = SpyClosedLidDisplayController()
        let manager = WakeSessionManager(
            assertions: assertions,
            lidSleepOverride: helper,
            closedLidDisplayController: displayController
        )

        manager.start(mode: .system, duration: .minutes30)
        XCTAssertEqual(displayController.startCount, 0)

        manager.start(mode: .closedLid, duration: .hour1)
        for _ in 0..<20 where manager.isTransitioning {
            await Task.yield()
        }

        XCTAssertTrue(manager.isActive)
        XCTAssertEqual(displayController.startCount, 1)

        manager.stop()
        XCTAssertGreaterThanOrEqual(displayController.stopCount, 1)
    }

    func testWakeSessionManagerDoesNotObserveLidWhenClosedLidStartFails() async {
        let assertions = MockSleepAssertionManager()
        let helper = ImmediateFailureLidOverrideClient()
        let displayController = SpyClosedLidDisplayController()
        let manager = WakeSessionManager(
            assertions: assertions,
            lidSleepOverride: helper,
            closedLidDisplayController: displayController
        )

        manager.start(mode: .closedLid, duration: .hour1)
        for _ in 0..<20 where manager.isTransitioning {
            await Task.yield()
        }

        XCTAssertFalse(manager.isActive)
        XCTAssertEqual(displayController.startCount, 0)
    }

    // MARK: - Helpers

    private func waitUntil(
        maxTicks: Int = 50,
        condition: () -> Bool
    ) async {
        for _ in 0..<maxTicks {
            if condition() { return }
            await Task.yield()
        }
    }

    private func flushMainActor() async {
        for _ in 0..<10 {
            await Task.yield()
        }
    }
}

// MARK: - Test doubles

private final class FakeLidStateObserver: LidStateObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var onChange: (@Sendable (Bool) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    var isLidClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func setInitialClosed(_ value: Bool) {
        lock.lock()
        closed = value
        lock.unlock()
    }

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        self.onChange = onChange
        startCount += 1
        lock.unlock()
    }

    func stop() {
        lock.lock()
        onChange = nil
        stopCount += 1
        lock.unlock()
    }

    func emit(closed value: Bool) {
        lock.lock()
        closed = value
        let callback = onChange
        lock.unlock()
        callback?(value)
    }
}

private final class FakeExternalDisplayDetector: ExternalDisplayDetecting, @unchecked Sendable {
    var externalDisplayConnected = false

    func hasExternalDisplay() -> Bool {
        externalDisplayConnected
    }
}

private final class FakeDisplaySleepTrigger: DisplaySleepTriggering, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var triggerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func sleepDisplayNow() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

@MainActor
private final class DebounceGateSleeper {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var requestedDurations: [Duration] = []

    var waiterCount: Int { continuations.count }

    func sleep(for duration: Duration) async {
        requestedDurations.append(duration)
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func releaseAll() {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

@MainActor
private final class SpyClosedLidDisplayController: ClosedLidDisplayControlling {
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func startObserving() {
        startCount += 1
    }

    func stopObserving() {
        stopCount += 1
    }
}

private final class ImmediateSuccessLidOverrideClient: LidSleepOverrideClient, @unchecked Sendable {
    func acquireLidSleepOverride() async throws {}
    func releaseLidSleepOverride() async throws {}
    func helperApprovalIsRequired() -> Bool { false }
    func invalidate() {}
}

private final class ImmediateFailureLidOverrideClient: LidSleepOverrideClient, @unchecked Sendable {
    func acquireLidSleepOverride() async throws {
        throw PrivilegedHelperClientError.helperNotResponding
    }
    func releaseLidSleepOverride() async throws {}
    func helperApprovalIsRequired() -> Bool { false }
    func invalidate() {}
}
