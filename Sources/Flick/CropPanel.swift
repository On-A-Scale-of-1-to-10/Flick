import AppKit

/// The crop window (SPEC §5): the box starts where automatic crop would put it; drag to move, drag the corner to
/// resize, drag outside it to draw a new one (ratio locked). Return saves, Escape cancels. The one Flick window that takes focus.
final class CropPanel: NSObject, NSWindowDelegate {
    static let shared = CropPanel()
    private var panel: NSPanel?

    func open(_ file: URL, width: Int, height: Int) {
        panel?.close()
        guard let img = try? ImageActions.load(file), let full = try? ImageActions.oriented(img, maxSide: 2400) else {
            Notifier.post(title: "Couldn't open \(file.lastPathComponent)", body: "Flick can't read this image")
            return
        }
        let imageSize = CGSize(width: full.width, height: full.height)
        let aspect = Double(width) / Double(height)
        let start = CropActions.cropRect(image: imageSize, aspect: aspect, focus: CropActions.focusPoint(full))

        let view = CropView(image: full, aspect: aspect, rect: start)
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let scale = min(min(screen.width * 0.6, 900) / imageSize.width, min(screen.height * 0.6, 700) / imageSize.height, 1)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)

        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        p.title = "Crop \(file.lastPathComponent) to \(width)×\(height) — Return to save, Esc to cancel"
        p.contentView = view
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.hidesOnDeactivate = false  // otherwise clicking another app hides it with the crop still pending
        p.delegate = self
        p.center()
        view.onDone = { [weak self, weak p] save in
            p?.close()
            self?.panel = nil
            guard save else { return }
            // The box is in the 2400-px preview's pixels; scale it to the original's oriented pixels.
            let k = Double(max(img.width, img.height)) / Double(max(full.width, full.height))
            let r = view.rect
            let rect = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral
            let action = Action(id: "image.crop.adjusted", title: "Crop \(width)×\(height)", symbol: "crop", queue: .parallel,
                                perform: { try CropActions.crop($0, width: width, height: height, rect: rect) })
            JobCenter.shared.submit(action, files: [file])
        }
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)
    }

    /// `Flick --debug-crop out.png image W H`: renders the window's contents offscreen.
    static func snapshot(_ file: URL, width: Int, height: Int, to out: URL) {
        guard let img = try? ImageActions.load(file), let full = try? ImageActions.oriented(img, maxSide: 2400) else { return }
        let size = CGSize(width: full.width, height: full.height)
        let aspect = Double(width) / Double(height)
        let view = CropView(image: full, aspect: aspect, rect: CropActions.cropRect(image: size, aspect: aspect, focus: CropActions.focusPoint(full)))
        let k = min(900 / size.width, 700 / size.height, 1)
        view.frame = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out)
        print(out.path)
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
    }

    /// "1080x1350", "1080 × 1350" or a ratio like "4:5" (long side 1920). Nil if cancelled or unreadable.
    static func askSize() -> (Int, Int)? {
        guard let text = Prompt.text(title: "Crop to what size?", detail: "Width × height in pixels (1080x1350) or a ratio (4:5)", initial: "1080x1350")
        else { return nil }
        return parseSize(text)
    }

    static func parseSize(_ text: String) -> (Int, Int)? {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "×", with: "x")
        if let parts = Optional(t.split(separator: "x")), parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0, w <= 16384, h <= 16384 {
            return (w, h)
        }
        let r = t.split(separator: ":")
        guard r.count == 2, let a = Double(r[0]), let b = Double(r[1]), a > 0, b > 0 else { return nil }
        let even = { (x: Double) in Int((x / 2).rounded()) * 2 }
        return a >= b ? (1920, even(1920 * b / a)) : (even(1920 * a / b), 1920)
    }

    static func selfTest() {
        precondition(parseSize("1080x1350")! == (1080, 1350))
        precondition(parseSize("1600 × 900")! == (1600, 900))
        precondition(parseSize("4:5")! == (1536, 1920))
        precondition(parseSize("16:9")! == (1920, 1080))
        precondition(parseSize("banana") == nil && parseSize("0x10") == nil)
        print("Crop size parser self-test passed")
    }
}

private final class CropView: NSView {
    let image: CGImage
    let aspect: Double
    /// The crop box in image pixels, top-left origin.
    var rect: CGRect
    var onDone: ((Bool) -> Void)?
    private var dragStart: (point: CGPoint, rect: CGRect, resizing: Bool)?

    init(image: CGImage, aspect: Double, rect: CGRect) {
        self.image = image
        self.aspect = aspect
        self.rect = rect
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var scale: CGFloat { bounds.width / CGFloat(image.width) }
    private var viewRect: CGRect {
        CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)  // CGImage draws bottom-up
        ctx.draw(image, in: bounds)
        ctx.restoreGState()

        let box = viewRect
        NSColor.black.withAlphaComponent(0.5).setFill()
        let shade = NSBezierPath(rect: bounds)
        shade.append(NSBezierPath(rect: box).reversed)
        shade.fill()
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        border.stroke()
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(x: box.maxX - 10, y: box.maxY - 10, width: 10, height: 10)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let box = viewRect
        let onHandle = abs(p.x - box.maxX) < 16 && abs(p.y - box.maxY) < 16
        if onHandle || box.contains(p) {
            dragStart = (p, rect, onHandle)
        } else {
            // Outside the box: start a new one here and grow it from its corner.
            let origin = CGPoint(x: p.x / scale, y: p.y / scale)
            dragStart = (p, CGRect(origin: origin, size: CGSize(width: 40, height: 40 / CGFloat(aspect))), true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = (p.x - start.point.x) / scale, dy = (p.y - start.point.y) / scale
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var r = start.rect
        if start.resizing {
            var width = max(40, min(r.width + max(dx, dy * CGFloat(aspect)), w - r.minX))
            if r.minY + 40 / CGFloat(aspect) > h { r.origin.y = h - 40 / CGFloat(aspect) }
            var height = width / CGFloat(aspect)
            if r.minY + height > h {
                height = h - r.minY
                width = height * CGFloat(aspect)
            }
            r.size = CGSize(width: width, height: height)
        } else {
            r.origin = CGPoint(x: min(max(r.minX + dx, 0), w - r.width), y: min(max(r.minY + dy, 0), h - r.height))
        }
        rect = r
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onDone?(true)
        case 53: onDone?(false)
        default: super.keyDown(with: event)
        }
    }
}
