import Foundation

/// One normalized clock drives the silhouette, contact points, and reveal.
public struct NotchPullPose: Sendable {
    public static let duration = 2.2
    public let opening: Double
    public let slit: Double
    public let hands: Double
    public let grip: Double
    public let pull: Double
    public let face: Double
    public let card: Double

    /// Width settles during the initial opening, before the downward pull.
    public func width(collapsed: Double, expanded: Double) -> Double {
        collapsed + (expanded - collapsed) * opening
    }

    public func height(collapsed: Double, expanded: Double) -> Double {
        collapsed + 12 * slit + (expanded - collapsed - 12) * pull
    }

    public init(progress: Double) {
        func ease(_ start: Double, _ end: Double) -> Double {
            let t = min(1, max(0, (progress - start) / (end - start)))
            return t * t * (3 - 2 * t)
        }
        opening = ease(0, 0.16)
        // Overlap the tails of each motion: width leads, the slit starts
        // gently before width settles, and keeps moving until the pull takes
        // over. There is no stationary interval between these phases.
        slit = ease(0.12, 0.44)
        hands = ease(0.12, 0.28)
        grip = ease(0.26, 0.35)
        pull = ease(0.36, 0.78)
        face = ease(0.52, 0.80)
        card = ease(0.80, 1)
    }
}
