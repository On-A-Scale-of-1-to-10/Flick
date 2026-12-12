import AppKit
import SwiftUI

struct RadialItem: Identifiable {
    enum Kind {
        case run(() -> Void)
        case open(Ring)
    }

    let position: SlicePosition
    let title: String
    let symbol: String
    var preview = ""
    var isCustom = false
    let kind: Kind
    var id: Int { position.rawValue }

    var opensRing: Bool { if case .open = kind { return true } else { return false } }
}

/// One ring of slices; submenus are rings inside items.
struct Ring {
    var title: String
    var items: [RadialItem]
}

final class RadialModel: ObservableObject {
    @Published var stack: [Ring] = []
    @Published var hovered: SlicePosition?
    @Published var shown = false

    var items: [RadialItem] { stack.last?.items ?? [] }
    var canGoBack: Bool { stack.count > 1 }
    var hoveredItem: RadialItem? { items.first { $0.position == hovered } }
    var hubTitle: String { stack.last?.title ?? "" }
}

/// The ring at the cursor (SPEC §3). Hold → flick → release runs a slice; releasing in the hub (or on a submenu)
/// keeps it open for click / arrow / number + Return. Submenus swap in place and the hub becomes a back button.
/// Escape or a click elsewhere closes it.
final class RadialMenu {
    static let diameter: CGFloat = 280
    static let hubRadius: CGFloat = 45
    static let backgroundOpacity: CGFloat = 0.85
    /// While holding, resting on a submenu slice this long opens it, so a flick can continue into it.
    static let dwell: TimeInterval = 0.35

    private let model = RadialModel()
    private let panel = KeyPanel()
    private var center = NSPoint.zero
    private var lastMouse = NSPoint.zero
    private var poll: Timer?
    private var outsideClick: Any?
    private var holding = false
    private var hoverStart = Date()

    var isOpen: Bool { panel.isVisible }

    init() {
        let size = NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter)
        let ring = NSView(frame: size)
        ring.wantsLayer = true
        ring.layer?.cornerRadius = Self.diameter / 2
        ring.layer?.masksToBounds = true

        let effect = NSVisualEffectView(frame: size)
        effect.material = .popover
        effect.state = .active  // stay frosted even though Flick is never the active app
        effect.alphaValue = Self.backgroundOpacity  // only the glass fades; icons and labels sit above it at full strength
        effect.autoresizingMask = [.width, .height]
        ring.addSubview(effect)

        let host = NSHostingView(rootView: RadialView(model: model, onClick: { [weak self] in self?.click() }))
        host.frame = size
        host.autoresizingMask = [.width, .height]
        ring.addSubview(host)
        panel.contentView = ring
        panel.onKey = { [weak self] in self?.key($0) }
    }

    /// `point` is in Cocoa screen coordinates (bottom-left origin), e.g. `NSEvent.mouseLocation`.
    /// `holding` is true when opened by a press that's still down, false for the hotkey.
    func show(_ ring: Ring, at point: NSPoint, holding: Bool) {
        close()
        let r = Self.diameter / 2
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(origin: point, size: .zero).insetBy(dx: -r, dy: -r)
        // Shift inward near screen edges so the whole ring stays visible.
        center = NSPoint(x: min(max(point.x, bounds.minX + r), bounds.maxX - r),
                         y: min(max(point.y, bounds.minY + r), bounds.maxY - r))

        model.stack = [ring]
        model.hovered = nil
        model.shown = false
        lastMouse = NSEvent.mouseLocation
        self.holding = holding

        panel.setFrame(NSRect(x: center.x - r, y: center.y - r, width: Self.diameter, height: Self.diameter), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        withAnimation(.easeOut(duration: 0.12)) { model.shown = true }
        if !holding { stayOpen() }

        poll = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(poll!, forMode: .common)
    }

    /// The middle button came up after a hold.
    func release() {
        guard panel.isVisible, holding else { return }
        holding = false
        trackMouse()
        if let item = model.hoveredItem {
            activate(item)
        } else {
            stayOpen()  // released in the hub
        }
    }

    func close() {
        poll?.invalidate()
        poll = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        holding = false
        model.hovered = nil
        model.stack = []
        panel.orderOut(nil)
    }

    private func stayOpen() {
        guard outsideClick == nil else { return }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.close()
        }
    }

    private func activate(_ item: RadialItem) {
        switch item.kind {
        case .run(let run):
            close()
            run()
        case .open(let ring):
            push(ring)
            if !holding { stayOpen() }
        }
    }

    private func push(_ ring: Ring) {
        withAnimation(.easeOut(duration: 0.12)) {
            model.stack.append(ring)
            model.hovered = nil  // the pointer has to move again before a slice in the new ring is picked
        }
    }

    private func back() {
        guard model.canGoBack else { return close() }
        withAnimation(.easeOut(duration: 0.12)) {
            model.stack.removeLast()
            model.hovered = nil
        }
    }

    private func tick() {
        trackMouse()
        if holding, let item = model.hoveredItem, item.opensRing, Date().timeIntervalSince(hoverStart) >= Self.dwell {
            activate(item)
        }
    }

    /// Mouse picks the slice only when it moves, so arrow-key choices aren't overwritten every frame.
    private func trackMouse() {
        let mouse = NSEvent.mouseLocation
        guard mouse != lastMouse else { return }
        lastMouse = mouse
        let position = SlicePosition.at(dx: mouse.x - center.x, dy: mouse.y - center.y, hubRadius: Self.hubRadius)
        let hovered = model.items.contains { $0.position == position } ? position : nil
        if hovered != model.hovered {
            model.hovered = hovered
            hoverStart = Date()
        }
    }

    private func click() {
        if let item = model.hoveredItem { activate(item) } else { back() }
    }

    private func key(_ event: NSEvent) {
        let byArrow: [UInt16: SlicePosition] = [126: .top, 124: .right, 125: .bottom, 123: .left]
        switch event.keyCode {
        case 53: close()  // Escape
        case 51: back()  // Delete
        case 36, 76: if let item = model.hoveredItem { activate(item) }  // Return, Enter
        case let code where byArrow[code] != nil:
            if model.items.contains(where: { $0.position == byArrow[code] }) { model.hovered = byArrow[code] }
        default:
            // 1–8 pick slices in clockwise order from the top.
            let ordered = model.items.sorted { $0.position.rawValue < $1.position.rawValue }
            if let n = Int(event.charactersIgnoringModifiers ?? ""), (1...max(1, ordered.count)).contains(n), n <= ordered.count {
                model.hovered = ordered[n - 1].position
            }
        }
    }
}

/// Borderless panel that takes keys without activating Flick, so Finder keeps focus.
final class KeyPanel: NSPanel {
    var onKey: ((NSEvent) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { onKey?(event) }
}

private struct RadialView: View {
    @ObservedObject var model: RadialModel
    let onClick: () -> Void

    private let itemRadius = (RadialMenu.diameter / 2 + RadialMenu.hubRadius) / 2

    var body: some View {
        ZStack {
            if let hovered = model.hovered {
                Wedge(angle: hovered.angle, inner: RadialMenu.hubRadius + 3, outerInset: 4)
                    .fill(Color.accentColor)
            }
            ForEach(model.items) { item in
                let selected = item.position == model.hovered
                VStack(spacing: 2) {
                    Image(systemName: item.symbol).font(.system(size: 20, weight: .medium))
                    Text(item.title + (item.opensRing ? " ›" : "")).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                    if item.isCustom {
                        Text("custom").font(.system(size: 8, weight: .semibold)).textCase(.uppercase).opacity(0.7)
                    }
                }
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(width: 72)
                .offset(x: sin(item.position.angle) * itemRadius, y: -cos(item.position.angle) * itemRadius)
            }
            Circle()
                .fill(.quaternary)
                .frame(width: RadialMenu.hubRadius * 2, height: RadialMenu.hubRadius * 2)
            VStack(spacing: 2) {
                if let item = model.hoveredItem {
                    Text(item.title).font(.caption.weight(.semibold)).lineLimit(2)
                    if !item.preview.isEmpty { Text(item.preview).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(3) }
                } else {
                    if model.canGoBack { Image(systemName: "chevron.backward").font(.caption.weight(.bold)) }
                    Text(model.hubTitle).font(.callout.weight(.semibold)).lineLimit(2)
                }
            }
            .multilineTextAlignment(.center)
            .frame(width: RadialMenu.hubRadius * 2 - 10)
        }
        .frame(width: RadialMenu.diameter, height: RadialMenu.diameter)
        .contentShape(Circle())
        .onTapGesture(perform: onClick)
        .scaleEffect(model.shown ? 1 : 0.85)
        .opacity(model.shown ? 1 : 0)
    }
}

/// One slice of the ring. `angle` is clockwise from straight up, like `SlicePosition.angle`.
private struct Wedge: Shape {
    let angle: Double
    let inner: CGFloat
    let outerInset: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let start = Angle(radians: angle - .pi / 2 - .pi / 8)
        let end = Angle(radians: angle - .pi / 2 + .pi / 8)
        var p = Path()
        p.addArc(center: c, radius: rect.width / 2 - outerInset, startAngle: start, endAngle: end, clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        p.closeSubpath()
        return p
    }
}

extension RadialMenu {
    /// `Flick --debug-ring out.png <file>…`: renders the ring for those files, and each submenu, to PNGs offscreen.
    @MainActor static func snapshot(_ files: [URL], to url: URL) {
        func render(_ ring: Ring, hovered: SlicePosition?, _ out: URL) {
            let model = RadialModel()
            model.stack = [ring]
            model.hovered = hovered
            model.shown = true
            let view = RadialView(model: model, onClick: {}).background(Circle().fill(Color(white: 0.93)))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let cg = renderer.cgImage, let data = try? ImageActions.encode(cg, as: .png) else { return }
            try? data.write(to: out)
            print(out.path)
        }
        func walk(_ ring: Ring, _ out: URL) {
            for item in ring.items {
                guard case .open(let sub) = item.kind else { continue }
                let name = item.title.filter { $0.isLetter || $0.isNumber }
                let subURL = out.deletingPathExtension().appendingPathExtension("\(name).png")
                render(sub, hovered: nil, subURL)
                walk(sub, subURL)
            }
        }
        let root = Rings.root(for: files)
        render(root, hovered: root.items.first?.position, url)
        walk(root, url)
    }
}
