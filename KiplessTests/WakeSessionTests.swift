import AppKit
import XCTest
@testable import Kipless

final class WakeSessionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testTimedSessionGetsAnAbsoluteDeadline() {
        let session = WakeSession(mode: .system, startedAt: start, duration: .minutes15)

        XCTAssertEqual(session.expiresAt, start.addingTimeInterval(15 * 60))
    }

    func testPresetDurations() {
        XCTAssertEqual(WakeDuration.minutes15.seconds, 900)
        XCTAssertEqual(WakeDuration.minutes30.seconds, 1800)
        XCTAssertEqual(WakeDuration.hour1.seconds, 3600)
        XCTAssertEqual(WakeDuration.hour2.seconds, 7200)
        XCTAssertNil(WakeDuration.indefinite.seconds)
    }

    func testIndefiniteSessionHasNoDeadline() {
        let session = WakeSession(mode: .display, startedAt: start, duration: .indefinite)

        XCTAssertNil(session.expiresAt)
    }

    func testEveryDurationIsOfferedExactlyOnce() {
        XCTAssertEqual(
            WakeDuration.allCases,
            [.minutes15, .minutes30, .hour1, .hour2, .indefinite]
        )
        XCTAssertEqual(WakeMode.allCases, [.system, .display, .closedLid])
    }

    func testWakeModesUseHierarchicalUserFacingLabels() {
        XCTAssertEqual(WakeMode.system.title, "System")
        XCTAssertEqual(
            WakeMode.system.subtitle,
            "Keep Mac awake. Display may turn off."
        )
        XCTAssertEqual(WakeMode.display.title, "Display")
        XCTAssertEqual(WakeMode.display.subtitle, "Keep Mac and display awake.")
        XCTAssertEqual(WakeMode.closedLid.title, "Closed Lid")
        XCTAssertEqual(
            WakeMode.closedLid.subtitle,
            "Keep Mac awake when the lid is closed."
        )
    }

    func testSettingsCopyKeepsThePanelConcise() {
        XCTAssertEqual(SettingsCopy.launchAtLoginDescription, "Start Kipless automatically when you sign in.")
        XCTAssertEqual(
            SettingsCopy.menuBarCountdownDescription,
            "Show the time remaining in the menu bar while a session is running."
        )
        XCTAssertEqual(
            SettingsCopy.updatesDescription,
            "Check for new versions in the background."
        )
        XCTAssertEqual(SettingsCopy.aboutDescription, "Lightweight and private.")
        XCTAssertEqual(SettingsCopy.closedLidApprovalTitle, "Allow Closed Lid")
        XCTAssertEqual(
            SettingsCopy.closedLidApprovalMessage,
            "In System Settings › General › Login Items, turn on Kipless in the background apps list to use Closed Lid mode."
        )
    }

    func testKiplessAccentUsesTheCurrentControlAccent() {
        XCTAssertEqual(KiplessTheme.accentNSColor, NSColor.controlAccentColor)
    }

    func testAppDoesNotOverrideTheSystemAccent() {
        let appBundle = Bundle(identifier: "com.kaoru.kipless")

        XCTAssertNotNil(appBundle)
        XCTAssertNil(appBundle?.object(forInfoDictionaryKey: "NSAccentColorName"))
    }

    func testSettingsOpenerUsesTheDedicatedSettingsWindow() {
        XCTAssertEqual(KiplessSettingsOpener.windowTitle, "Kipless Settings")
    }

    @MainActor
    func testApprovalAlertOpensLoginItemsOnlyWhenAccepted() {
        let recorder = ApprovalAlertRecorder()

        ClosedLidApprovalAlert.present(
            runAlert: { title, message, accept, dismiss in
                recorder.texts = [title, message, accept, dismiss]
                return true
            },
            openLoginItems: { recorder.openCount += 1 }
        )

        XCTAssertEqual(recorder.texts.first, "Allow Closed Lid")
        XCTAssertEqual(recorder.texts[2], "Open Login Items")
        XCTAssertEqual(recorder.texts.last, "Not Now")
        XCTAssertEqual(recorder.openCount, 1)

        ClosedLidApprovalAlert.present(
            runAlert: { _, _, _, _ in false },
            openLoginItems: { recorder.openCount += 1 }
        )

        XCTAssertEqual(recorder.openCount, 1, "Dismissing the dialog must not open Login Items")
    }

    @MainActor
    func testSettingsHeightFollowsContentSubjectToMinimumAndScreenCap() {
        XCTAssertEqual(SettingsWindowSizing.height(for: 90, visibleScreenHeight: 900), 144)
        XCTAssertEqual(SettingsWindowSizing.height(for: 222.3, visibleScreenHeight: 900), 223)
        XCTAssertEqual(SettingsWindowSizing.height(for: 800, visibleScreenHeight: 900), 420)
        XCTAssertEqual(SettingsWindowSizing.height(for: 800, visibleScreenHeight: 300), 180)
        XCTAssertGreaterThan(SettingsWindowSizing.width, SettingsWindowSizing.maximumHeight)
    }

    @MainActor
    func testNativeSettingsToolbarResizesToSelectedPaneAndKeepsWindowWidth() async throws {
        KiplessSettingsOpener.open()
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == KiplessSettingsOpener.windowTitle })
        defer { window.close() }
        let toolbar = try XCTUnwrap(window.toolbar)

        XCTAssertEqual(window.toolbarStyle, .preference)
        XCTAssertEqual(toolbar.displayMode, .iconAndLabel)
        XCTAssertEqual(toolbar.items.map(\.itemIdentifier), SettingsPane.allCases.map(\.toolbarIdentifier))
        for item in toolbar.items {
            XCTAssertNotNil(item.image)
            XCTAssertFalse(item.label.isEmpty)
        }

        func select(_ pane: SettingsPane) throws {
            let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == pane.toolbarIdentifier })
            let action = try XCTUnwrap(item.action)
            XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
            XCTAssertEqual(toolbar.selectedItemIdentifier, item.itemIdentifier)
        }

        let width = window.frame.width
        try select(.about)
        try await Task.sleep(for: .milliseconds(350))
        let aboutFrame = window.frame

        try select(.general)
        for _ in 0..<70 {
            if window.frame.height > aboutFrame.height + 8 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let generalFrame = window.frame
        XCTAssertGreaterThan(generalFrame.height, aboutFrame.height + 8)
        XCTAssertEqual(generalFrame.width, width, accuracy: 1)
        XCTAssertEqual(generalFrame.maxY, aboutFrame.maxY, accuracy: 1)

        try select(.about)
        for _ in 0..<70 {
            if abs(window.frame.height - aboutFrame.height) < 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(window.frame.height, aboutFrame.height, accuracy: 1)
        try select(.general)
    }

    @MainActor
    func testSettingsOpenerShowsTheDedicatedSettingsWindow() {
        KiplessSettingsOpener.open()
        defer { NSApp.windows.first(where: { $0.title == KiplessSettingsOpener.windowTitle })?.close() }

        XCTAssertTrue(NSApp.windows.contains(where: { $0.title == KiplessSettingsOpener.windowTitle && $0.isVisible }))
    }

    @MainActor
    func testLoginItemsOpenerWaitsForSystemSettingsBeforeOpeningTheDeepLink() {
        let recorder = LoginItemsOpenRecorder()

        KiplessLoginItemsOpener.openLoginItems(
            launchSystemSettings: { completion in
                recorder.launchCompletion = completion
            },
            openURL: { url in
                recorder.openedURL = url
                return true
            },
            activate: { _ in }
        )

        XCTAssertNil(recorder.openedURL)

        recorder.launchCompletion?(nil)

        XCTAssertEqual(
            recorder.openedURL?.absoluteString,
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        )
    }
}

private final class LoginItemsOpenRecorder: @unchecked Sendable {
    var launchCompletion: (@Sendable (NSRunningApplication?) -> Void)?
    var openedURL: URL?
}

private final class ApprovalAlertRecorder: @unchecked Sendable {
    var texts: [String] = []
    var openCount = 0
}
