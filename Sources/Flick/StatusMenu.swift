import AppKit

/// The menu-bar item (SPEC §4): a progress ring while jobs run; the menu lists jobs with % and time left,
/// and clicking a job cancels it.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private var jobItems: [(NSMenuItem, Job)] = []
    private var refresh: Timer?
    var extraItems: () -> [NSMenuItem] = { [] }

    override init() {
        super.init()
        menu.delegate = self
        item.menu = menu
        update()
    }

    /// Redraws the icon; called whenever jobs change.
    func update() {
        let jobs = JobCenter.shared
        item.button?.image = jobs.isBusy ? Self.ring(progress: jobs.overallProgress)
            : NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Flick")
        item.button?.toolTip = jobs.isBusy ? "\(jobs.jobs.count) job\(jobs.jobs.count == 1 ? "" : "s") running" : "Flick"
        for (menuItem, job) in jobItems { menuItem.title = title(for: job) }
    }

    static func ring(progress: Double) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let track = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            track.lineWidth = 2.2
            NSColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: rect.width / 2 - 2.5, startAngle: 90, endAngle: 90 - 360 * max(progress, 0.04), clockwise: true)
            arc.lineWidth = 2.2
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
            return true
        }
        image.isTemplate = true  // adapts to light/dark menu bars
        image.accessibilityDescription = "Flick, \(Int(progress * 100))% done"
        return image
    }

    private func title(for job: Job) -> String {
        "✕  \(job.title) — \(job.action.title) · \(job.status)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        jobItems = []
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        menu.addItem(withTitle: "Flick \(version)", action: nil, keyEquivalent: "")
        if JobCenter.shared.isBusy {
            menu.addItem(.separator())
            for job in JobCenter.shared.jobs {
                let mi = NSMenuItem(title: title(for: job), action: #selector(cancel(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = job
                mi.toolTip = "Cancel"
                menu.addItem(mi)
                jobItems.append((mi, job))
            }
            let all = NSMenuItem(title: "Cancel All", action: #selector(cancelAll), keyEquivalent: "")
            all.target = self
            menu.addItem(all)
        }
        menu.addItem(.separator())
        extraItems().forEach(menu.addItem)
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Keep % and time left moving while the menu is open.
        refresh = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.update() }
        RunLoop.main.add(refresh!, forMode: .eventTracking)
    }

    func menuDidClose(_ menu: NSMenu) {
        refresh?.invalidate()
        refresh = nil
    }

    @objc private func cancel(_ sender: NSMenuItem) {
        (sender.representedObject as? Job)?.cancel()
    }

    @objc private func cancelAll() {
        JobCenter.shared.cancelAll()
    }
}
