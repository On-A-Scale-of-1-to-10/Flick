import AppKit

/// Works out which files a trigger acts on, the way right-click does (SPEC §2), using Finder's Accessibility tree.
enum FinderTarget {
    /// Roles that hold many items: never search below these, or we'd pick up some other file.
    private static let containers: Set<String> = ["AXOutline", "AXList", "AXScrollArea", "AXBrowser", "AXSplitGroup", "AXWindow", "AXApplication", "AXTable"]

    /// `point` uses top-left-origin screen coordinates, like CGEvent.location.
    static func resolve(at point: CGPoint) -> [URL] {
        if let (item, url) = item(at: point) {
            if isSelected(item), let selection = selection(containing: item), selection.contains(url) {
                return selection
            }
            select(item)
            return [url]
        }
        return finderSelection()
    }

    /// The item element under the point and its file, if the point is on a file.
    static func item(at point: CGPoint) -> (AXUIElement, URL)? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        for _ in 0..<5 {
            if containers.contains(role(element)) { return nil }
            if let url = fileURL(in: element, depth: 3) { return (element, url) }
            guard let parent = AX.attr(element, "AXParent") else { return nil }
            element = parent as! AXUIElement
        }
        return nil
    }

    private static func role(_ element: AXUIElement) -> String {
        AX.attr(element, "AXRole") as? String ?? ""
    }

    /// The first file URL on this element or its descendants.
    private static func fileURL(in element: AXUIElement, depth: Int) -> URL? {
        if let value = AX.attr(element, "AXURL"), CFGetTypeID(value) == CFURLGetTypeID() {
            // Finder hands out file-reference URLs (file:///.file/id=…); turn them into paths.
            let url = (value as! NSURL).filePathURL ?? (value as! URL)
            if url.isFileURL { return url }
        }
        guard depth > 0 else { return nil }
        for child in (AX.attr(element, "AXChildren") as? [AXUIElement]) ?? [] {
            if let url = fileURL(in: child, depth: depth - 1) { return url }
        }
        return nil
    }

    private static func isSelected(_ item: AXUIElement) -> Bool {
        (AX.attr(item, "AXSelected") as? Bool) == true
    }

    /// The selected items of the view that holds `item`, in view order.
    private static func selection(containing item: AXUIElement) -> [URL]? {
        var element = item
        for _ in 0..<6 {
            guard let parent = AX.attr(element, "AXParent") else { return nil }
            element = parent as! AXUIElement
            for name in ["AXSelectedRows", "AXSelectedChildren"] {
                if let selected = AX.attr(element, name) as? [AXUIElement], !selected.isEmpty {
                    return selected.compactMap { fileURL(in: $0, depth: 3) }
                }
            }
        }
        return nil
    }

    /// Makes `item` the only selected item, so Finder shows what Flick is about to act on.
    private static func select(_ item: AXUIElement) {
        var child = item
        for _ in 0..<6 {
            guard let parent = AX.attr(child, "AXParent") else { return }
            let view = parent as! AXUIElement
            for name in ["AXSelectedRows", "AXSelectedChildren"] where AX.attr(view, name) != nil {
                AXUIElementSetAttributeValue(view, name as CFString, [child] as CFArray)
                return
            }
            child = view
        }
    }

    /// Fallback when the point isn't on an identifiable file: Finder's own selection over Apple Events.
    static func finderSelection() -> [URL] {
        let script = NSAppleScript(source: """
            tell application "Finder"
                set out to {}
                repeat with f in (get selection as alias list)
                    set end of out to POSIX path of f
                end repeat
                return out
            end tell
            """)
        var error: NSDictionary?
        guard let result = script?.executeAndReturnError(&error), result.numberOfItems > 0 else { return [] }
        return (1...result.numberOfItems).compactMap { result.atIndex($0)?.stringValue }.map { URL(fileURLWithPath: $0) }
    }
}
