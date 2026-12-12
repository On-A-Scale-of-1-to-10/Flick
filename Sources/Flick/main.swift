import AppKit
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let trigger = MiddleClickTrigger()
    private let menu = RadialMenu()
    private lazy var hotkey = Hotkey { [weak self] in self?.hotkeyPressed() }
    private var status: StatusMenu!
    private let log = Logger(subsystem: "io.github.on-a-scale-of-1-to-10.flick", category: "app")

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        Notifier.shared.setUp()
        CustomActionStore.shared.reload()
        CustomActionStore.shared.watch()

        status = StatusMenu()
        status.extraItems = { [weak self] in self?.menuItems() ?? [] }
        JobCenter.shared.onChange = { [weak self] in self?.status.update() }

        trigger.onTrigger = { [weak self] location in self?.open(at: location, holding: true) }
        trigger.onRelease = { [weak self] _ in self?.menu.release() }
        SettingsWindow.shared.onChange = { [weak self] in self?.applySettings() }
        applySettings()

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
        startTriggerWhenTrusted()

        if !Prefs.onboarded {
            // First launch: Settings lists each permission with a Fix button (SPEC §1).
            Prefs.onboarded = true
            SettingsWindow.shared.show()
        }
        Updater.check(quiet: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = JobCenter.shared.jobs.count
        guard running > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "\(running) job\(running == 1 ? "" : "s") running. Quit anyway?"
        alert.informativeText = "Unfinished output will be deleted."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        JobCenter.shared.cancelAll()
        // Give cancelled jobs a moment to remove partial files.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func applySettings() {
        trigger.holdThreshold = Double(Prefs.holdMilliseconds) / 1000
        if Prefs.hotkeyEnabled { hotkey.register() } else { hotkey.unregister() }
    }

    /// The event tap needs Accessibility, which the user grants in System Settings; retry until it's there.
    private func startTriggerWhenTrusted() {
        guard !(AXIsProcessTrusted() && trigger.start()) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startTriggerWhenTrusted() }
    }

    /// `location` is top-left-origin screen coordinates (CGEvent space).
    private func open(at location: CGPoint, holding: Bool) {
        let files = FinderTarget.resolve(at: location)
        guard !files.isEmpty else {
            log.info("nothing to act on")
            return
        }
        menu.show(Rings.root(for: files), at: NSEvent.mouseLocation, holding: holding)
    }

    private func hotkeyPressed() {
        if menu.isOpen { return menu.close() }
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let location = CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
        // Over Finder: like the middle button. Elsewhere: the Finder selection, if Finder is in front.
        if FinderTarget.item(at: location) != nil || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            open(at: location, holding: false)
        } else {
            NSSound.beep()
        }
    }

    private func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if !AXIsProcessTrusted() {
            items.append(item("Grant Accessibility Access…") { Permissions.openPane("Privacy_Accessibility") })
        }
        items.append(item("Settings…", key: ",") { SettingsWindow.shared.show() })
        items.append(item("Check for Updates…") { Updater.check(quiet: false) })
        items.append(.separator())
        items.append(NSMenuItem(title: "Quit Flick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return items
    }

    private func item(_ title: String, key: String = "", action: @escaping () -> Void) -> NSMenuItem {
        let mi = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
        return mi
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

let args = CommandLine.arguments

if let i = args.firstIndex(of: "--debug-ax") {
    // Pairs of numbers after the flag: X Y [X Y …]
    let numbers = args[(i + 1)...].compactMap(Double.init)
    for k in stride(from: 0, to: numbers.count - 1, by: 2) { AXDebug.dump(x: numbers[k], y: numbers[k + 1]) }
    exit(0)
}

if let i = args.firstIndex(of: "--debug-markup") {
    MainActor.assumeIsolated { MarkupPanel.snapshot(URL(fileURLWithPath: args[i + 2]), to: URL(fileURLWithPath: args[i + 1])) }
    exit(0)
}

if let i = args.firstIndex(of: "--debug-crop") {
    let a = Array(args[(i + 1)...])
    CropPanel.snapshot(URL(fileURLWithPath: a[1]), width: Int(a[2])!, height: Int(a[3])!, to: URL(fileURLWithPath: a[0]))
    exit(0)
}

if let i = args.firstIndex(of: "--debug-ring") {
    Prefs.registerDefaults()
    CustomActionStore.shared.reload()
    let rest = args[(i + 1)...].map { URL(fileURLWithPath: $0) }
    MainActor.assumeIsolated { RadialMenu.snapshot(Array(rest.dropFirst()), to: rest[0]) }
    exit(0)
}

if let i = args.firstIndex(of: "--run") {
    Prefs.registerDefaults()
    exit(ActionRegistry.runFromCommandLine(Array(args[(i + 1)...])))
}

if args.contains("--self-test") {
    HoldState.selfTest()
    SlicePosition.selfTest()
    Output.selfTest()
    CropActions.selfTest()
    MediaInfo.selfTest()
    CustomAction.selfTest()
    MediaActions.selfTest()
    DocumentActions.selfTest()
    CropPanel.selfTest()
    MarkupPanel.selfTest()
    Updater.selfTest()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)  // menu-bar only, no Dock icon
app.run()
