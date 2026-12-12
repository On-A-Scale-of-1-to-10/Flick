import Foundation

/// Eight fixed slice positions, clockwise from the top (SPEC §3: top primary, right share, bottom More…, left crop).
enum SlicePosition: Int, CaseIterable {
    case top, topRight, right, bottomRight, bottom, bottomLeft, left, topLeft

    /// Angle of the slice's center, in radians, clockwise from straight up.
    var angle: Double { Double(rawValue) * .pi / 4 }

    /// Which slice a pointer offset from the ring center points at. `dy` grows upward.
    /// Inside the hub there's no slice; past the ring edge still counts, so a long flick works.
    static func at(dx: Double, dy: Double, hubRadius: Double) -> SlicePosition? {
        guard (dx * dx + dy * dy).squareRoot() > hubRadius else { return nil }
        let clockwiseFromUp = atan2(dx, dy)  // -π…π, 0 = up, positive = right
        let index = Int((clockwiseFromUp / (.pi / 4)).rounded())
        return SlicePosition(rawValue: (index + 8) % 8)
    }

    static func selfTest() {
        precondition(at(dx: 0, dy: 10, hubRadius: 40) == nil, "inside hub")
        precondition(at(dx: 0, dy: 100, hubRadius: 40) == .top)
        precondition(at(dx: 100, dy: 0, hubRadius: 40) == .right)
        precondition(at(dx: 0, dy: -100, hubRadius: 40) == .bottom)
        precondition(at(dx: -100, dy: 0, hubRadius: 40) == .left)
        precondition(at(dx: 70, dy: 70, hubRadius: 40) == .topRight)
        precondition(at(dx: -70, dy: 70, hubRadius: 40) == .topLeft)
        precondition(at(dx: -1, dy: -500, hubRadius: 40) == .bottom, "far flick still counts")
        print("SlicePosition self-test passed")
    }
}
