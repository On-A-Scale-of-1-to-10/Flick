import AppKit
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let trigger = MiddleClickTrigger()
    private let menu = RadialMenu()
    private let log = Logger(subsystem: "io.github.on-a-scale-of-1-to-10.flick", category: "menu")
    private var accessibilityItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Flick")

        let statusMenu = NSMenu()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        statusMenu.addItem(withTitle: "Flick \(version)", action: nil, keyEquivalent: "")
        accessibilityItem = statusMenu.addItem(withTitle: "Grant Accessibility Access…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        accessibilityItem.target = self
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "Quit Flick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = statusMenu

        trigger.onTrigger = { [weak self] _ in
            guard let self else { return }
            self.menu.show(items: placeholderItems(), hubTitle: "Flick", at: NSEvent.mouseLocation)
        }
        trigger.onRelease = { [weak self] _ in self?.menu.release() }

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
        startTriggerWhenTrusted()
    }

    /// The event tap needs Accessibility, which the user grants in System Settings; retry until it's there.
    private func startTriggerWhenTrusted() {
        let started = AXIsProcessTrusted() && trigger.start()
        accessibilityItem.isHidden = started
        if !started {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startTriggerWhenTrusted() }
        }
    }

    // shortcut: fixed slices that only log, until target resolution and real actions exist.
    private func placeholderItems() -> [RadialItem] {
        [(SlicePosition.top, "PDF", "doc.richtext"), (.right, "Share", "square.and.arrow.up"),
         (.left, "Crop", "crop"), (.bottom, "More…", "ellipsis.circle")].map { position, title, symbol in
            RadialItem(position: position, title: title, symbol: symbol) { [log] in log.info("ran \(title, privacy: .public)") }
        }
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--debug-ax") {
    let a = CommandLine.arguments
    // Pairs of numbers after the flag: X Y [X Y …]
    let numbers = a[(i + 1)...].compactMap(Double.init)
    for k in stride(from: 0, to: numbers.count - 1, by: 2) { AXDebug.dump(x: numbers[k], y: numbers[k + 1]) }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--run") {
    Prefs.registerDefaults()
    exit(ActionRegistry.runFromCommandLine(Array(CommandLine.arguments[(i + 1)...])))
}

if CommandLine.arguments.contains("--self-test") {
    HoldState.selfTest()
    SlicePosition.selfTest()
    Output.selfTest()
    CropActions.selfTest()
    MediaInfo.selfTest()
    CustomAction.selfTest()
    MediaActions.selfTest()
    DocumentActions.selfTest()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
app.run()
