/// Middle-button hold logic (SPEC §2), kept free of CGEvent so it can be self-checked.
enum HoldInput: Equatable {
    case down(overFinder: Bool)
    case drag
    case up
    case timerFired
}

enum HoldEffect: Equatable {
    case pass         // let the event through untouched
    case swallow      // drop the event
    case startTimer   // drop the down and start the hold timer
    case replayClick  // short click: drop the up, re-post the original down + up
    case trigger      // hold threshold reached: open the menu
    case release      // button released after a trigger: drop the up, run the slice
}

enum HoldState: Equatable {
    case idle, pending, held

    mutating func handle(_ input: HoldInput) -> HoldEffect {
        switch (self, input) {
        case (.idle, .down(overFinder: true)): self = .pending; return .startTimer
        case (.idle, _): return .pass
        case (.pending, .timerFired): self = .held; return .trigger
        case (.pending, .up): self = .idle; return .replayClick
        case (.held, .up): self = .idle; return .release
        case (.held, .timerFired): return .pass
        default: return .swallow  // extra downs and drags while we own the gesture
        }
    }

    /// Run with `Flick --self-test`. precondition, not assert, so it also runs in release builds.
    static func selfTest() {
        func run(_ inputs: [HoldInput]) -> [HoldEffect] {
            var s = HoldState.idle
            return inputs.map { s.handle($0) }
        }
        precondition(run([.down(overFinder: false), .up]) == [.pass, .pass], "outside Finder passes through")
        precondition(run([.down(overFinder: true), .up, .timerFired]) == [.startTimer, .replayClick, .pass], "short click replays; late timer ignored")
        precondition(run([.down(overFinder: true), .drag, .timerFired, .drag, .up]) == [.startTimer, .swallow, .trigger, .swallow, .release], "hold triggers then releases")
        precondition(run([.down(overFinder: true), .timerFired, .up, .down(overFinder: false)]) == [.startTimer, .trigger, .release, .pass], "returns to idle")
        print("HoldState self-test passed")
    }
}
