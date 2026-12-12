import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let trigger = MiddleClickTrigger()
    private var accessibilityItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(filled: false)

        let menu = NSMenu()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        menu.addItem(withTitle: "Flick \(version)", action: nil, keyEquivalent: "")
        accessibilityItem = menu.addItem(withTitle: "Grant Accessibility Access…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        accessibilityItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Flick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        // Until the radial menu exists, the filled icon shows the trigger firing.
        trigger.onTrigger = { [weak self] _ in self?.setIcon(filled: true) }
        trigger.onRelease = { [weak self] _ in self?.setIcon(filled: false) }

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

    private func setIcon(filled: Bool) {
        statusItem.button?.image = NSImage(systemSymbolName: filled ? "circle.circle.fill" : "circle.circle", accessibilityDescription: "Flick")
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

if CommandLine.arguments.contains("--self-test") {
    HoldState.selfTest()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
app.run()
