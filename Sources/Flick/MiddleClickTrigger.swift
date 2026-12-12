import AppKit
import os

/// Global event tap: a middle-button long-press over Finder or the Desktop fires `onTrigger`;
/// a short middle-click there is re-posted unchanged, and everywhere else the button is untouched (SPEC §2).
final class MiddleClickTrigger {
    var holdThreshold: TimeInterval = 0.25
    var onTrigger: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Void)?

    private static let middleButton: Int64 = 2
    private static let replayMarker: Int64 = 0x464C_4943_4B  // tags our re-posted clicks so the tap ignores them
    private let log = Logger(subsystem: "io.github.on-a-scale-of-1-to-10.flick", category: "trigger")
    private let systemWide = AXUIElementCreateSystemWide()

    private var tap: CFMachPort?
    private var state = HoldState.idle
    private var heldDown: CGEvent?
    private var timer: DispatchWorkItem?

    init() {
        AXUIElementSetMessagingTimeout(systemWide, 0.2)  // a hung Finder must not stall every middle click
    }

    /// Returns false when the tap can't be created, which means Accessibility isn't granted yet.
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = [CGEventType.otherMouseDown, .otherMouseUp, .otherMouseDragged]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                Unmanaged<MiddleClickTrigger>.fromOpaque(info!).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        log.info("middle-click tap started")
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard event.getIntegerValueField(.mouseEventButtonNumber) == Self.middleButton,
              event.getIntegerValueField(.eventSourceUserData) != Self.replayMarker
        else { return Unmanaged.passUnretained(event) }

        let input: HoldInput
        switch type {
        case .otherMouseDown: input = .down(overFinder: state == .idle && isFinder(at: event.location))
        case .otherMouseDragged: input = .drag
        case .otherMouseUp: input = .up
        default: return Unmanaged.passUnretained(event)
        }

        switch state.handle(input) {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .startTimer:
            heldDown = event.copy()
            let work = DispatchWorkItem { [weak self] in self?.timerFired() }
            timer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + holdThreshold, execute: work)
        case .replayClick:
            timer?.cancel()
            replay(heldDown, event)
            heldDown = nil
        case .release:
            heldDown = nil
            onRelease?(event.location)
        case .swallow, .trigger:
            break
        }
        return nil
    }

    private func timerFired() {
        guard state.handle(.timerFired) == .trigger, let down = heldDown else { return }
        log.info("long-press at \(down.location.x), \(down.location.y)")
        onTrigger?(down.location)
    }

    private func replay(_ down: CGEvent?, _ up: CGEvent) {
        for original in [down, up] {
            guard let copy = original?.copy() else { continue }
            copy.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
            copy.post(tap: .cghidEventTap)
        }
    }

    /// Finder owns both its windows and the Desktop, so one pid check covers both.
    private func isFinder(at point: CGPoint) -> Bool {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success,
              let element else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
    }
}
