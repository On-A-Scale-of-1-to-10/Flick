import AppKit
import os

/// `open -n build/Flick.app --args --debug-ax X Y`: logs the Accessibility tree around a screen point (top-left
/// origin), so target resolution can be checked against each Finder view. Runs inside Flick because Flick holds
/// the Accessibility grant.
enum AXDebug {
    static func dump(x: Double, y: Double) {
        let log = Logger(subsystem: "io.github.on-a-scale-of-1-to-10.flick", category: "axdebug")
        var element: AXUIElement?
        let r = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(x), Float(y), &element)
        log.info("hit-test (\(x), \(y)) -> \(r.rawValue)")
        if CommandLine.arguments.contains("--resolve") {
            let item = FinderTarget.item(at: CGPoint(x: x, y: y))
            log.info("item: \(item?.1.path ?? "none", privacy: .public)")
            log.info("resolved: \(FinderTarget.resolve(at: CGPoint(x: x, y: y)).map(\.lastPathComponent).joined(separator: ","), privacy: .public)")
            return
        }
        var pid: pid_t = 0
        if let element { AXUIElementGetPid(element, &pid) }
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder" else {
            log.info("not Finder at that point; nothing dumped")
            return
        }
        var current = element
        var depth = 0
        while let el = current, depth < 8 {
            var names: CFArray?
            AXUIElementCopyAttributeNames(el, &names)
            let attrs = (names as? [String]) ?? []
            let interesting = ["AXRole", "AXSubrole", "AXTitle", "AXFilename", "AXURL", "AXSelected", "AXValue", "AXDescription"]
            let parts = interesting.filter(attrs.contains).map { "\($0)=\(AX.attr(el, $0).map { String(describing: $0) } ?? "nil")" }
            log.info("[\(depth)] \(parts.joined(separator: " "), privacy: .public) | attrs: \(attrs.joined(separator: ","), privacy: .public)")
            current = AX.attr(el, "AXParent").map { $0 as! AXUIElement }
            depth += 1
        }
        func descend(_ el: AXUIElement, _ depth: Int) {
            guard depth < 4 else { return }
            for child in (AX.attr(el, "AXChildren") as? [AXUIElement]) ?? [] {
                let keys = ["AXRole", "AXFilename", "AXURL", "AXValue", "AXTitle", "AXDescription", "AXIdentifier"]
                let parts = keys.compactMap { k in AX.attr(child, k).map { "\(k)=\($0)" } }
                log.info("child\(depth): \(parts.joined(separator: " "), privacy: .public)")
                descend(child, depth + 1)
            }
        }
        if let element { descend(element, 0) }
        if let el = element, let doc = AX.attr(el, "AXWindow").flatMap({ AX.attr($0 as! AXUIElement, "AXDocument") }) {
            log.info("window AXDocument=\(String(describing: doc), privacy: .public)")
        }
        if let el = element, let window = AX.attr(el, "AXWindow") {
            for name in ["AXSelectedChildren", "AXSelectedRows"] {
                log.info("window has \(name, privacy: .public)? \(AX.attr(window as! AXUIElement, name) != nil)")
            }
        }
    }
}

enum AX {
    static func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
