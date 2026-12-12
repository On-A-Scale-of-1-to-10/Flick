import AppKit
import SwiftUI

struct RadialItem: Identifiable {
    let position: SlicePosition
    let title: String
    let symbol: String
    let run: () -> Void
    var id: Int { position.rawValue }
}

final class RadialModel: ObservableObject {
    @Published var items: [RadialItem] = []
    @Published var hovered: SlicePosition?
    @Published var hubTitle = ""
    @Published var shown = false

    var hoveredItem: RadialItem? { items.first { $0.position == hovered } }
}

/// The ring at the cursor (SPEC §3). Hold → flick → release runs a slice; releasing in the hub keeps it open
/// for click / arrow / number + Return, and Escape or a click elsewhere closes it.
final class RadialMenu {
    static let diameter: CGFloat = 280
    static let hubRadius: CGFloat = 45
    static let backgroundOpacity: CGFloat = 0.85

    private let model = RadialModel()
    private let panel = KeyPanel()
    private var center = NSPoint.zero
    private var lastMouse = NSPoint.zero
    private var poll: Timer?
    private var outsideClick: Any?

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
    func show(items: [RadialItem], hubTitle: String, at point: NSPoint) {
        let r = Self.diameter / 2
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(origin: point, size: .zero).insetBy(dx: -r, dy: -r)
        // Shift inward near screen edges so the whole ring stays visible.
        center = NSPoint(x: min(max(point.x, bounds.minX + r), bounds.maxX - r),
                         y: min(max(point.y, bounds.minY + r), bounds.maxY - r))

        model.items = items
        model.hubTitle = hubTitle
        model.hovered = nil
        model.shown = false
        lastMouse = NSEvent.mouseLocation

        panel.setFrame(NSRect(x: center.x - r, y: center.y - r, width: Self.diameter, height: Self.diameter), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        withAnimation(.easeOut(duration: 0.12)) { model.shown = true }

        poll?.invalidate()
        poll = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.trackMouse() }
        RunLoop.main.add(poll!, forMode: .common)
    }

    /// The middle button came up after a hold.
    func release() {
        guard panel.isVisible else { return }
        trackMouse()
        if let item = model.hoveredItem {
            run(item)
        } else if outsideClick == nil {
            // Released in the hub: stay open until a click, a key or a click elsewhere.
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    func close() {
        poll?.invalidate()
        poll = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        model.hovered = nil
        panel.orderOut(nil)
    }

    private func run(_ item: RadialItem) {
        close()
        item.run()
    }

    /// Mouse picks the slice only when it moves, so arrow-key choices aren't overwritten every frame.
    private func trackMouse() {
        let mouse = NSEvent.mouseLocation
        guard mouse != lastMouse else { return }
        lastMouse = mouse
        let position = SlicePosition.at(dx: mouse.x - center.x, dy: mouse.y - center.y, hubRadius: Self.hubRadius)
        let hovered = model.items.contains { $0.position == position } ? position : nil
        if hovered != model.hovered { model.hovered = hovered }
    }

    private func click() {
        if let item = model.hoveredItem { run(item) } else { close() }
    }

    private func key(_ event: NSEvent) {
        let byArrow: [UInt16: SlicePosition] = [126: .top, 124: .right, 125: .bottom, 123: .left]
        switch event.keyCode {
        case 53: close()  // Escape
        case 36, 76: if let item = model.hoveredItem { run(item) }  // Return, Enter
        case let code where byArrow[code] != nil:
            if model.items.contains(where: { $0.position == byArrow[code] }) { model.hovered = byArrow[code] }
        default:
            // 1–8 pick slices in clockwise order from the top.
            let ordered = model.items.sorted { $0.position.rawValue < $1.position.rawValue }
            if let n = Int(event.charactersIgnoringModifiers ?? ""), (1...ordered.count).contains(n) {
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
                VStack(spacing: 3) {
                    Image(systemName: item.symbol).font(.system(size: 20, weight: .medium))
                    Text(item.title).font(.caption).lineLimit(1)
                }
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(width: 72)
                .offset(x: sin(item.position.angle) * itemRadius, y: -cos(item.position.angle) * itemRadius)
            }
            Circle()
                .fill(.quaternary)
                .frame(width: RadialMenu.hubRadius * 2, height: RadialMenu.hubRadius * 2)
            Text(model.hoveredItem?.title ?? model.hubTitle)
                .font(.callout.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: RadialMenu.hubRadius * 2 - 12)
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
