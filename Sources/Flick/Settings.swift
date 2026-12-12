import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

/// Permission checks for Settings and onboarding (SPEC §1, §7).
enum Permissions {
    enum State: Equatable {
        case granted, denied, notAsked, notRunning

        var label: String {
            switch self {
            case .granted: return "Allowed"
            case .denied: return "Not allowed"
            case .notAsked: return "Not asked yet"
            case .notRunning: return "Asks when first used"
            }
        }
    }

    static var accessibility: State { AXIsProcessTrusted() ? .granted : .denied }

    /// Apple Events permission for Finder, Keynote or Pages, without prompting.
    static func automation(_ bundleID: String, ask: Bool = false) -> State {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        switch AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        default: return .notRunning
        }
    }

    static func openPane(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }
}

final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    var onChange: (() -> Void)?

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(onChange: { [weak self] in self?.onChange?() })))
            w.title = "Flick Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    let onChange: () -> Void

    @AppStorage("holdMilliseconds") private var holdMs = 250
    @AppStorage("hotkeyEnabled") private var hotkey = true
    @AppStorage("emailMaxDimension") private var maxDimension = 2000
    @AppStorage("emailJPEGQuality") private var quality = 0.82
    @AppStorage("emailTargetKB") private var targetKB = 500
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var customCount = CustomActionStore.shared.actions.filter { !$0.builtIn }.count
    @State private var customErrors = CustomActionStore.shared.errors
    @State private var states: [String: Permissions.State] = [:]
    @State private var notifications: Permissions.State = .notAsked

    private let apps = [("Finder", "com.apple.finder"), ("Keynote", "com.apple.iWork.Keynote"), ("Pages", "com.apple.iWork.Pages")]
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Trigger") {
                LabeledContent("Middle-button hold") {
                    HStack {
                        Slider(value: Binding(get: { Double(holdMs) }, set: { holdMs = Int($0); onChange() }), in: 150...600, step: 25)
                        Text("\(holdMs) ms").monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                }
                Toggle("⌃⌥Space opens the menu (for trackpads)", isOn: Binding(get: { hotkey }, set: { hotkey = $0; onChange() }))
            }
            Section("Email-ready images") {
                Stepper("Longest side: \(maxDimension) px", value: $maxDimension, in: 800...6000, step: 100)
                LabeledContent("JPEG quality") {
                    HStack {
                        Slider(value: $quality, in: 0.5...0.95, step: 0.01)
                        Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                }
                Stepper("Aim for under \(targetKB) KB", value: $targetKB, in: 100...10_000, step: 100)
            }
            Section("Custom actions") {
                LabeledContent("Folder") {
                    Text(CustomActionStore.userFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .truncationMode(.middle).lineLimit(1).textSelection(.enabled)
                }
                Text("\(customCount) custom action\(customCount == 1 ? "" : "s") loaded").foregroundStyle(.secondary)
                ForEach(customErrors, id: \.self) { Text($0).foregroundStyle(.red).font(.caption) }
                HStack {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([CustomActionStore.userFolder]) }
                    Button("Reload") { reloadCustom() }
                }
            }
            Section("Permissions") {
                permissionRow("Accessibility", detail: "Middle-button trigger and finding the file under the cursor",
                              state: states["ax"] ?? .denied) { Permissions.openPane("Privacy_Accessibility") }
                ForEach(apps, id: \.1) { name, id in
                    permissionRow("Control \(name)", detail: name == "Finder" ? "Reading the selection" : "Exporting PDFs",
                                  state: states[id] ?? .notRunning) { fixAutomation(id) }
                }
                permissionRow("Notifications", detail: "Done and failure messages", state: notifications) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                if let loginError { Text(loginError).foregroundStyle(.red).font(.caption) }
                HStack {
                    Button("Check for Updates…") { Updater.check(quiet: false) }
                    Spacer()
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private func permissionRow(_ title: String, detail: String, state: Permissions.State, fix: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Label(state.label, systemImage: state == .granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(state == .granted ? .green : .orange)
                .labelStyle(.titleAndIcon)
            if state != .granted && state != .notRunning { Button("Fix", action: fix) }
        }
    }

    private func refresh() {
        states["ax"] = Permissions.accessibility
        for (_, id) in apps { states[id] = Permissions.automation(id) }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let state: Permissions.State = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional ? .granted
                : s.authorizationStatus == .denied ? .denied : .notAsked
            DispatchQueue.main.async { notifications = state }
        }
    }

    private func fixAutomation(_ bundleID: String) {
        if states[bundleID] == .notAsked {
            // Asking blocks until the user answers the system prompt.
            DispatchQueue.global().async {
                _ = Permissions.automation(bundleID, ask: true)
                DispatchQueue.main.async(execute: refresh)
            }
        } else {
            Permissions.openPane("Privacy_Automation")
        }
    }

    private func reloadCustom() {
        CustomActionStore.shared.reload()
        customCount = CustomActionStore.shared.actions.filter { !$0.builtIn }.count
        customErrors = CustomActionStore.shared.errors
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't change it: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
