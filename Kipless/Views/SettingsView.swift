import AppKit
#if !KIPLESS_APP_STORE
import IOKit.ps
#endif
import Observation
import SwiftUI

private enum SettingsLinks {
    static let policyURL = URL(string: "https://shiinalabs.com/kipless/privacy")!
    static let supportURL = URL(string: "https://github.com/ShiinaLabs/Kipless/issues")!
}

#if !KIPLESS_APP_STORE
enum InternalBattery {
    static func isPresent() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        return sources.contains { source in
            guard let description = IOPSGetPowerSourceDescription(info, source)?
                .takeUnretainedValue() as? [String: Any] else { return false }
            return matches(description)
        }
    }

    static func matches(_ description: [String: Any]) -> Bool {
        (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
            && (description[kIOPSIsPresentKey] as? Bool) != false
    }
}
#endif

enum SettingsCopy {
    static var launchAtLoginDescription: String {
        String(localized: LocalizedStringResource.settingsLaunchAtLoginDescription)
    }

    static var aboutDescription: String {
        String(localized: LocalizedStringResource.settingsAboutDescription)
    }

    static var menuBarCountdownDescription: String {
        String(localized: LocalizedStringResource.settingsMenuBarCountdownDescription)
    }

#if !KIPLESS_APP_STORE
    static var updatesDescription: String {
        String(localized: LocalizedStringResource.settingsUpdatesDescription)
    }

    static var closedLidApprovalTitle: String {
        String(localized: LocalizedStringResource.permissionClosedLidApprovalTitle)
    }

    static var closedLidApprovalMessage: String {
        String(localized: LocalizedStringResource.permissionClosedLidApprovalMessage)
    }

    static var closedLidApprovedTitle: String {
        String(localized: LocalizedStringResource.permissionClosedLidApprovedTitle)
    }

    static var closedLidApprovedMessage: String {
        String(localized: LocalizedStringResource.permissionClosedLidApprovedMessage)
    }
#endif
}

private struct SettingsModeRow: Identifiable {
    let mode: WakeMode
    let idleSleep: SettingsModeStatus
    let displaySleep: SettingsModeStatus
    let lidSleep: SettingsModeStatus

    var id: String { mode.rawValue }
}

private enum SettingsModeStatus {
    case blocked
    case allowed

    var icon: String {
        switch self {
        case .blocked: "❌"
        case .allowed: "✅"
        }
    }

    var accessibilityLabel: LocalizedStringResource {
        switch self {
        case .blocked: LocalizedStringResource.settingsModeTableStatusBlocked
        case .allowed: LocalizedStringResource.settingsModeTableStatusAllowed
        }
    }
}

private let settingsModeColumnWidth: CGFloat = 72
private let settingsModeTitleWidth: CGFloat = 184

enum SettingsPane: String, CaseIterable, Sendable {
    case general, wakeModes
#if !KIPLESS_APP_STORE
    case closedLid
#endif
    case about

    var title: LocalizedStringResource {
        switch self {
        case .general: .settingsSectionGeneral
        case .wakeModes: .settingsSectionWakeModes
#if !KIPLESS_APP_STORE
        case .closedLid: .sessionModeClosedLidTitle
#endif
        case .about: .settingsSectionAbout
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .wakeModes: "moon.zzz"
#if !KIPLESS_APP_STORE
        case .closedLid: "laptopcomputer"
#endif
        case .about: "info.circle"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier(rawValue: rawValue)
    }
}

@Observable @MainActor
final class SettingsNavigation {
    var selection: SettingsPane = .general
}

enum SettingsWindowSizing {
    static let width: CGFloat = 640
    static let initialHeight: CGFloat = 280
    static let minimumHeight: CGFloat = 144
    static let maximumHeight: CGFloat = 420
    /// Reserve room for the native toolbar, title bar and screen margins.
    static let screenMargin: CGFloat = 120

    static func height(for contentHeight: CGFloat, visibleScreenHeight: CGFloat) -> CGFloat {
        let upper = min(maximumHeight, max(96, visibleScreenHeight - screenMargin))
        let lower = min(minimumHeight, upper)
        return min(upper, max(lower, ceil(contentHeight)))
    }
}

struct SettingsPaneMeasurement: Equatable, Sendable {
    let pane: SettingsPane
    let height: CGFloat
}

struct SettingsView: View {
    let navigation: SettingsNavigation
    let onMeasure: @MainActor (SettingsPaneMeasurement) -> Void

    var body: some View {
        let pane = navigation.selection
        ScrollViewReader { scroll in
            ScrollView(.vertical) {
                SettingsContentView(navigation: navigation)
                    .id("settings-top")
                    .onGeometryChange(for: SettingsPaneMeasurement.self) { geometry in
                        SettingsPaneMeasurement(pane: pane, height: geometry.size.height)
                    } action: { measurement in
                        Task { @MainActor in onMeasure(measurement) }
                    }
            }
            .scrollIndicators(.visible)
            .onChange(of: pane) { _, _ in
                scroll.scrollTo("settings-top", anchor: .top)
            }
        }
        .tint(KiplessTheme.accentColor)
    }
}

private struct SettingsContentView: View {
    let navigation: SettingsNavigation
    @State private var launchAtLogin = LaunchAtLoginService()
    @AppStorage(MenuBarCountdownPreference.storageKey)
    private var showsMenuBarCountdown = MenuBarCountdownPreference.defaultValue
#if !KIPLESS_APP_STORE
    @State private var updater = UpdaterService.shared
    @State private var closedLidHelperStatus = ClosedLidHelperStatusService()
    @State private var hasInternalBattery = InternalBattery.isPresent()
    @AppStorage(ClosedLidThermalPreference.enabledKey)
    private var thermalProtectionEnabled = ClosedLidThermalPreference.enabledByDefault
    @AppStorage(ClosedLidThermalThreshold.storageKey)
    private var thermalThreshold = ClosedLidThermalThreshold.defaultValue
#endif

    var body: some View {
        Group {
            switch navigation.selection {
            case .general: generalSection
            case .wakeModes: wakeModesSection
#if !KIPLESS_APP_STORE
            case .closedLid: closedLidSection
#endif
            case .about: aboutSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
#if !KIPLESS_APP_STORE
        .onAppear { refreshServiceStatuses() }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            refreshServiceStatuses()
        }
#else
        .onAppear { launchAtLogin.refresh() }
#endif
    }

#if !KIPLESS_APP_STORE
    private func refreshServiceStatuses() {
        launchAtLogin.refresh()
        closedLidHelperStatus.refresh()
    }
#endif

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The launch-at-login row keeps its own messages underneath it, so
            // the countdown row below reads as a separate setting rather than
            // as something the messages belong to.
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringResource.settingsLaunchAtLoginTitle)
                            .font(.system(size: 13, weight: .medium))

                        Text(SettingsCopy.launchAtLoginDescription)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    Toggle(
                        String(localized: LocalizedStringResource.settingsLaunchAtLoginTitle),
                        isOn: Binding(
                            get: { launchAtLogin.isEnabled },
                            set: { launchAtLogin.setEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .controlSize(.small)
                }

                if launchAtLogin.requiresApproval {
                    inlineMessage(
                        String(localized: LocalizedStringResource.settingsLaunchAtLoginApproval),
                        systemImage: "info.circle"
                    )
                }

                if let message = launchAtLogin.errorMessage {
                    inlineMessage(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            menuBarCountdownRow

#if !KIPLESS_APP_STORE
            updatesRow
#endif
        }
        .padding(14)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var menuBarCountdownRow: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringResource.settingsMenuBarCountdownTitle)
                    .font(.system(size: 13, weight: .medium))

                Text(SettingsCopy.menuBarCountdownDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Toggle(
                String(localized: LocalizedStringResource.settingsMenuBarCountdownTitle),
                isOn: $showsMenuBarCountdown
            )
            .labelsHidden()
            .controlSize(.small)
        }
    }

#if !KIPLESS_APP_STORE
    private var updatesRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringResource.settingsUpdatesTitle)
                        .font(.system(size: 13, weight: .medium))

                    Text(SettingsCopy.updatesDescription)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                Toggle(
                    String(localized: LocalizedStringResource.settingsUpdatesTitle),
                    isOn: Binding(
                        get: { updater.automaticallyChecksForUpdates },
                        set: { updater.setAutomaticallyChecksForUpdates($0) }
                    )
                )
                .labelsHidden()
                .controlSize(.small)
            }

            // Manual, and always available — including when the toggle above is
            // off, which is what the default is.
            Button(String(localized: LocalizedStringResource.settingsUpdatesCheckNow)) {
                updater.checkForUpdates()
            }
            .controlSize(.small)
        }
    }
#endif

    private var wakeModesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                Text(LocalizedStringResource.settingsModeTableColumnMode)
                    .frame(width: settingsModeTitleWidth, alignment: .leading)

                Text(LocalizedStringResource.settingsModeTableColumnIdleSleep)
                    .frame(width: settingsModeColumnWidth)

                Text(LocalizedStringResource.settingsModeTableColumnDisplaySleep)
                    .frame(width: settingsModeColumnWidth)

                Text(LocalizedStringResource.settingsModeTableColumnLidSleep)
                    .frame(width: settingsModeColumnWidth)
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)

            Divider()

            ForEach(Array(modeRows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Divider()
                }

                HStack(alignment: .top, spacing: 8) {
                    Text(row.mode.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: settingsModeTitleWidth, alignment: .leading)

                    statusCell(row.idleSleep)
                    statusCell(row.displaySleep)
                    statusCell(row.lidSleep)
                }
                .padding(.vertical, 8)
            }
        }
        .padding(14)
        .background(
            Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

#if !KIPLESS_APP_STORE
    private var closedLidSection: some View {
        let isApproved = closedLidHelperStatus.isApproved

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: isApproved ? .center : .top, spacing: 12) {
                Image(systemName: isApproved ? "checkmark.shield.fill" : "lock.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isApproved ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .frame(width: 32, height: 32)
                    .background(
                        isApproved ? Color.green.opacity(0.14) : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: isApproved ? 3 : 4) {
                    Text(isApproved ? SettingsCopy.closedLidApprovedTitle : SettingsCopy.closedLidApprovalTitle)
                        .font(.system(size: 13, weight: .medium))

                    Text(isApproved ? SettingsCopy.closedLidApprovedMessage : SettingsCopy.closedLidApprovalMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !isApproved {
                Button(LocalizedStringResource.permissionClosedLidApprovalOpenSettings) {
                    KiplessLoginItemsOpener.openLoginItems()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $thermalProtectionEnabled) {
                    HStack(spacing: 8) {
                        Text(LocalizedStringResource.thermalProtectionTitle)
                            .font(.system(size: 13, weight: .medium))
                        if hasInternalBattery {
                            Text(LocalizedStringResource.thermalProtectionRecommended)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: thermalProtectionEnabled) { _, _ in
                    WakeSessionManager.shared.refreshClosedLidThermalProtection()
                }

                Text(LocalizedStringResource.thermalProtectionDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if thermalProtectionEnabled {
                    Picker(LocalizedStringResource.thermalProtectionThreshold, selection: $thermalThreshold) {
                        ForEach(ClosedLidThermalThreshold.allCases, id: \.self) { threshold in
                            Text(threshold.title).tag(threshold)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: thermalThreshold) { _, _ in
                        WakeSessionManager.shared.recheckClosedLidThermalProtection()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
#endif

    private func statusCell(_ status: SettingsModeStatus) -> some View {
        Text(status.icon)
            .font(.system(size: 13))
            .frame(width: settingsModeColumnWidth)
            .accessibilityLabel(String(localized: status.accessibilityLabel))
    }

    private var modeRows: [SettingsModeRow] {
        var rows = [
            SettingsModeRow(
                mode: .system,
                idleSleep: .blocked,
                displaySleep: .allowed,
                lidSleep: .allowed
            ),
            SettingsModeRow(
                mode: .display,
                idleSleep: .blocked,
                displaySleep: .blocked,
                lidSleep: .allowed
            )
        ]
#if !KIPLESS_APP_STORE
        rows.append(
            SettingsModeRow(
                mode: .closedLid,
                idleSleep: .blocked,
                displaySleep: .allowed,
                lidSleep: .blocked
            )
        )
#endif
        return rows
    }

    private var aboutSection: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(SettingsCopy.aboutDescription)
                    .font(.system(size: 12, weight: .medium))

                VStack(alignment: .leading, spacing: 3) {
                    Link(destination: SettingsLinks.policyURL) {
                        Text(LocalizedStringResource.settingsAboutPrivacy)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .underline()
                    }

                    Link(destination: SettingsLinks.supportURL) {
                        Text(LocalizedStringResource.settingsAboutSupport)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .underline()
                    }
                }
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 3) {
                Text(String(localized: LocalizedStringResource.settingsAboutVersion(versionText)))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)

                Text(LocalizedStringResource.settingsAboutLicense)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func inlineMessage(_ message: String, systemImage: String) -> some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }

    private var versionText: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
}
