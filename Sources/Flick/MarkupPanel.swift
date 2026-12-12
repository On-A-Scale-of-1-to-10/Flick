import AppKit
import UniformTypeIdentifiers

/// A mark in preview-image pixels (top-left origin). Line widths and text size are in the same pixels.
struct Mark {
    enum Kind: Int, CaseIterable { case pen, arrow, rectangle, ellipse, text }
    var kind: Kind
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text = ""

    /// Draws into the current NSGraphicsContext, which must be flipped (top-left origin), scaled by `k`.
    func draw(scale k: CGFloat) {
        let pts = points.map { CGPoint(x: $0.x * k, y: $0.y * k) }
        guard let a = pts.first else { return }
        let b = pts.last!
        let w = width * k
        color.set()
        let path = NSBezierPath()
        path.lineWidth = w
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch kind {
        case .pen:
            path.move(to: a)
            pts.dropFirst().forEach { path.line(to: $0) }
            if pts.count == 1 { path.line(to: CGPoint(x: a.x + 0.1, y: a.y)) }  // a dot
            path.stroke()
        case .arrow:
            path.move(to: a)
            path.line(to: b)
            path.stroke()
            let angle = atan2(b.y - a.y, b.x - a.x), head = max(w * 5.5, 16 * k)
            let head1 = CGPoint(x: b.x - head * cos(angle - .pi / 7), y: b.y - head * sin(angle - .pi / 7))
            let head2 = CGPoint(x: b.x - head * cos(angle + .pi / 7), y: b.y - head * sin(angle + .pi / 7))
            let tip = NSBezierPath()
            tip.move(to: b); tip.line(to: head1); tip.line(to: head2); tip.close()
            tip.lineWidth = w
            tip.lineJoinStyle = .round
            tip.fill(); tip.stroke()
        case .rectangle, .ellipse:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            let shape = kind == .rectangle ? NSBezierPath(rect: r) : NSBezierPath(ovalIn: r)
            shape.lineWidth = w
            shape.lineJoinStyle = .round
            shape.stroke()
        case .text:
            let font = NSFont.systemFont(ofSize: w * Mark.textScale, weight: .semibold)
            // A dark outline keeps light text readable on any photo.
            let outline = color.brightnessComponentSafe > 0.6 ? NSColor.black.withAlphaComponent(0.6) : NSColor.white.withAlphaComponent(0.6)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .strokeColor: outline, .strokeWidth: -3]
            NSAttributedString(string: text, attributes: attrs).draw(at: a)
        }
    }

    static let textScale: CGFloat = 10
}

private extension NSColor {
    var brightnessComponentSafe: CGFloat { usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
}

/// The Markup window: pen, arrow, rectangle, ellipse and text over one image. Return saves `<name>_markup`, Esc cancels.
final class MarkupPanel: NSObject, NSWindowDelegate {
    static let shared = MarkupPanel()
    private var panel: NSPanel?

    static let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]

    func open(_ file: URL) {
        panel?.close()
        guard let img = try? ImageActions.load(file), let preview = try? ImageActions.oriented(img, maxSide: 2400) else {
            Notifier.post(title: "Couldn't open \(file.lastPathComponent)", body: "Flick can't read this image")
            return
        }
        let canvas = MarkupView(image: preview)
        let k = min(1000 / CGFloat(preview.width), 700 / CGFloat(preview.height), 1)
        canvas.frame = CGRect(x: 0, y: 0, width: CGFloat(preview.width) * k, height: CGFloat(preview.height) * k)

        let tools = NSSegmentedControl(images: [
            "scribble", "arrow.up.right", "rectangle", "circle", "textformat",
        ].map { NSImage(systemSymbolName: $0, accessibilityDescription: nil)! }, trackingMode: .selectOne, target: nil, action: nil)
        for (i, name) in ["Pen (P)", "Arrow (A)", "Rectangle (R)", "Ellipse (O)", "Text (T)"].enumerated() { tools.setToolTip(name, forSegment: i) }
        tools.selectedSegment = Mark.Kind.arrow.rawValue
        let colors = NSSegmentedControl(images: Self.colors.map(Self.swatch), trackingMode: .selectOne, target: nil, action: nil)
        colors.selectedSegment = 0
        let undo = NSButton(title: "Undo", target: nil, action: nil)
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        let save = NSButton(title: "Save", target: nil, action: nil)
        save.keyEquivalent = "\r"
        save.bezelColor = .controlAccentColor

        canvas.tool = { Mark.Kind(rawValue: tools.selectedSegment) ?? .arrow }
        canvas.color = { Self.colors[max(colors.selectedSegment, 0)] }
        canvas.selectTool = { tools.selectedSegment = $0.rawValue }
        undo.actionHandler { canvas.undo() }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [tools, colors, undo, spacer, cancel, save])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        let stack = NSStackView(views: [bar, canvas])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        canvas.widthAnchor.constraint(equalToConstant: canvas.frame.width).isActive = true
        canvas.heightAnchor.constraint(equalToConstant: canvas.frame.height).isActive = true

        let p = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        p.title = "Markup — \(file.lastPathComponent)"
        p.contentView = stack
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.hidesOnDeactivate = false  // otherwise clicking another app hides it with the edits still pending
        p.delegate = self

        let finish = { [weak self, weak p] (doSave: Bool) in
            p?.close()
            self?.panel = nil
            guard doSave, !canvas.marks.isEmpty else { return }
            let marks = canvas.marks, previewWidth = preview.width
            let action = Action(id: "image.markup", title: "Markup", symbol: "pencil.tip.crop.circle", queue: .parallel,
                                perform: { try MarkupPanel.save($0, marks: marks, previewWidth: previewWidth) })
            JobCenter.shared.submit(action, files: [file])
        }
        save.actionHandler { finish(true) }
        cancel.actionHandler { finish(false) }
        canvas.onDone = finish

        panel = p
        p.center()
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(canvas)
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
    }

    private static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: CGSize(width: 14, height: 14), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            NSColor.separatorColor.setStroke()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).stroke()
            return true
        }
    }

    /// Draws the marks onto the full-resolution image and writes `<name>_markup.(jpg|png)` next to it.
    static func save(_ ctx: JobContext, marks: [Mark], previewWidth: Int) throws {
        let input = ctx.inputs[0]
        let img = try ImageActions.load(input)
        let full = try ImageActions.oriented(img, maxSide: max(img.width, img.height))
        let out = try render(full, marks: marks, scale: CGFloat(full.width) / CGFloat(previewWidth))
        let png = img.hasAlpha || img.type == .png
        let data = try png ? ImageActions.encode(out, as: .png) : ImageActions.encode(out, as: .jpeg, quality: 0.92)
        try data.write(to: ctx.output(for: input, suffix: "_markup", ext: png ? "png" : "jpg"))
    }

    static func render(_ image: CGImage, marks: [Mark], scale k: CGFloat) throws -> CGImage {
        let w = image.width, h = image.height
        guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FlickError("out of memory") }
        cg.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        marks.forEach { $0.draw(scale: k) }
        NSGraphicsContext.restoreGraphicsState()
        guard let out = cg.makeImage() else { throw FlickError("out of memory") }
        return out
    }

    static func selfTest() {
        // A red arrow on a white 200×100 image must leave red pixels along its line and keep the size.
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let marks = [Mark(kind: .arrow, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 40)], color: .systemRed, width: 3)]
        let out = try! render(ctx.makeImage()!, marks: marks, scale: 2)  // preview was half size
        precondition(out.width == 200 && out.height == 100)
        let rep = NSBitmapImageRep(cgImage: out)
        let mid = rep.colorAt(x: 100, y: 50)!.usingColorSpace(.sRGB)!  // (50, 25) in preview → (100, 50), top-left origin
        precondition(mid.redComponent > 0.8 && mid.greenComponent < 0.5, "arrow not drawn where expected")
        let corner = rep.colorAt(x: 190, y: 90)!.usingColorSpace(.sRGB)!
        precondition(corner.greenComponent > 0.9, "background changed")
        print("Markup self-test passed")
    }
}

private final class MarkupView: NSView, NSTextFieldDelegate {
    let image: CGImage
    var marks: [Mark] = []
    var tool: () -> Mark.Kind = { .arrow }
    var color: () -> NSColor = { .systemRed }
    var selectTool: (Mark.Kind) -> Void = { _ in }
    var onDone: ((Bool) -> Void)?
    private var current: Mark?
    private var field: NSTextField?

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// View points per preview pixel.
    private var scale: CGFloat { bounds.width / CGFloat(image.width) }
    /// Line width in preview pixels: about 0.4% of the longer side.
    private var lineWidth: CGFloat { max(2, CGFloat(max(image.width, image.height)) / 250) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)  // CGImage draws bottom-up
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
        (marks + [current].compactMap { $0 }).forEach { $0.draw(scale: scale) }
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.width) / scale, y: min(max(p.y, 0), bounds.height) / scale)
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        let p = point(event)
        if tool() == .text {
            beginText(at: p)
        } else {
            current = Mark(kind: tool(), points: [p], color: color(), width: lineWidth)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var m = current else { return }
        if m.kind == .pen { m.points.append(point(event)) } else { m.points = [m.points[0], point(event)] }
        current = m
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let m = current, m.kind == .pen || m.points.count == 2 { marks.append(m) }
        current = nil
        needsDisplay = true
    }

    func undo() {
        if field != nil { cancelText(); return }
        _ = marks.popLast()
        needsDisplay = true
    }

    // MARK: Text

    private func beginText(at p: CGPoint) {
        let size = lineWidth * Mark.textScale * scale
        let f = NSTextField(frame: CGRect(x: p.x * scale, y: p.y * scale, width: max(160, bounds.width - p.x * scale), height: size * 1.4))
        f.font = .systemFont(ofSize: size, weight: .semibold)
        f.textColor = color()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.placeholderString = "Type, then Return"
        f.delegate = self
        f.target = self
        f.action = #selector(textReturned)
        addSubview(f)
        field = f
        window?.makeFirstResponder(f)
    }

    @objc private func textReturned() {
        commitText()
        window?.makeFirstResponder(self)
    }

    private func commitText() {
        guard let f = field else { return }
        field = nil
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        if !text.isEmpty {
            marks.append(Mark(kind: .text, points: [CGPoint(x: f.frame.minX / scale, y: f.frame.minY / scale)],
                              color: f.textColor ?? color(), width: lineWidth, text: text))
        }
        needsDisplay = true
    }

    private func cancelText() {
        field?.removeFromSuperview()
        field = nil
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) { cancelText(); return true }
        return false
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "z" { undo(); return }
        switch event.keyCode {
        case 36, 76: onDone?(true)
        case 53: onDone?(false)
        default:
            let tools: [String: Mark.Kind] = ["p": .pen, "a": .arrow, "r": .rectangle, "o": .ellipse, "t": .text]
            if let t = tools[event.charactersIgnoringModifiers?.lowercased() ?? ""] { selectTool(t) } else { super.keyDown(with: event) }
        }
    }

    /// For `--debug-markup`: shows some sample marks.
    func addSamples() {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        marks = [
            Mark(kind: .arrow, points: [CGPoint(x: w * 0.1, y: h * 0.1), CGPoint(x: w * 0.4, y: h * 0.35)], color: .systemRed, width: lineWidth),
            Mark(kind: .rectangle, points: [CGPoint(x: w * 0.55, y: h * 0.15), CGPoint(x: w * 0.9, y: h * 0.4)], color: .systemYellow, width: lineWidth),
            Mark(kind: .ellipse, points: [CGPoint(x: w * 0.2, y: h * 0.6), CGPoint(x: w * 0.5, y: h * 0.85)], color: .systemGreen, width: lineWidth),
            Mark(kind: .pen, points: (0...20).map { CGPoint(x: w * (0.55 + 0.015 * Double($0)), y: h * (0.7 + 0.05 * sin(Double($0) / 2))) }, color: .systemBlue, width: lineWidth),
            Mark(kind: .text, points: [CGPoint(x: w * 0.1, y: h * 0.45)], color: .white, width: lineWidth, text: "Look here"),
        ]
    }
}

extension MarkupPanel {
    /// `Flick --debug-markup out.png image`: renders the toolbar-less canvas with sample marks, and saves through the real path.
    static func snapshot(_ file: URL, to out: URL) {
        guard let img = try? ImageActions.load(file), let preview = try? ImageActions.oriented(img, maxSide: 2400) else { return }
        let view = MarkupView(image: preview)
        view.addSamples()
        let k = min(1000 / CGFloat(preview.width), 700 / CGFloat(preview.height), 1)
        view.frame = CGRect(x: 0, y: 0, width: CGFloat(preview.width) * k, height: CGFloat(preview.height) * k)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out)
        print(out.path)
        let action = Action(id: "image.markup", title: "Markup", symbol: "pencil.tip.crop.circle", queue: .parallel,
                            perform: { try MarkupPanel.save($0, marks: view.marks, previewWidth: preview.width) })
        let result = JobCenter.shared.runNow(action, files: [file])
        print(result.outputs.map(\.path).joined(separator: "\n"), result.error.map { "error: \($0)" } ?? "")
    }
}

private extension NSButton {
    private static var handlers: [ObjectIdentifier: () -> Void] = [:]
    func actionHandler(_ handler: @escaping () -> Void) {
        NSButton.handlers[ObjectIdentifier(self)] = handler
        target = self
        action = #selector(runHandler)
    }
    @objc private func runHandler() { NSButton.handlers[ObjectIdentifier(self)]?() }
}
