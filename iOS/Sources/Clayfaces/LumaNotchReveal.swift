import Foundation

/// The fingertips establish contact before the lower edge can move. The body is
/// uncovered by the edge, so the same clock also works in reverse on dismissal.
nonisolated struct LumaNotchReveal {
    static let gripStart = 0.09
    static let initialDrop: CGFloat = 10
    let progress: Double

    private func eased(_ start: Double, _ end: Double) -> CGFloat {
        let t = min(1, max(0, (progress - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    var pull: CGFloat { eased(0.34, 0.80) }
    var openingBeforeGrip: CGFloat { eased(0, Self.gripStart) }
    var handVisibility: CGFloat { eased(Self.gripStart, 0.21) }
    var curl: Double { eased(0.14, 0.325) }
    var expression: Float { Float(eased(0.49, 0.84)) }

    func width(collapsed: CGFloat, expanded: CGFloat) -> CGFloat {
        let shoulder = min(18, max(0, expanded - collapsed))
        return collapsed + shoulder * eased(0, 0.16) + (expanded - collapsed - shoulder) * pull
    }

    func edge(collapsed: CGFloat, expanded: CGFloat) -> CGFloat {
        let crack = min(Self.initialDrop, max(0, expanded - collapsed))
        return collapsed + crack * eased(0.015, 0.19) + (expanded - collapsed - crack) * pull
    }
}
