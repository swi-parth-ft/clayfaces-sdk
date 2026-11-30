import Foundation

/// One continuous release / lift / wave / lower / regrip timeline.
nonisolated public struct AvatarWavePose: Sendable {
    public static let duration = 3.3
    public let lift: Double
    public let gripVisibility: Double
    public let palmVisibility: Double
    public let gripRetraction: Double
    public let angle: Double

    public func frameIndex(count: Int) -> Int {
        guard count > 1 else { return 0 }
        return min(count - 1, Int(lift * Double(count - 1)))
    }

    /// Weights for sequential 3D corrective shapes. The closed grip is the
    /// mesh basis; shapes 1...count sample the finger joints opening. Only
    /// adjacent shapes contribute, preserving volume instead of collapsing
    /// every vertex along one long fist-to-palm interpolation.
    public func correctiveWeights(count: Int) -> [Float] {
        guard count > 0 else { return [] }
        let position = min(Double(count), max(0, lift * Double(count)))
        let lower = Int(position)
        let fraction = Float(position - Double(lower))
        var weights = [Float](repeating: 0, count: count)
        if lower > 0 { weights[lower - 1] = 1 - fraction }
        if lower < count { weights[lower] = fraction }
        return weights
    }

    public init(elapsed: Double) {
        let t = min(Self.duration, max(0, elapsed))
        func ease(_ start: Double, _ end: Double) -> Double {
            let x = min(1, max(0, (t - start) / (end - start)))
            return x * x * x * (x * (x * 6 - 15) + 10)
        }
        let release = ease(0.05, 0.42)
        let regrip = ease(2.78, Self.duration)
        gripVisibility = 1 - release + regrip
        palmVisibility = 1 - gripVisibility
        gripRetraction = release * (1 - regrip)
        lift = ease(0.10, 0.72) * (1 - ease(2.60, 3.12))
        let waveProgress = min(1, max(0, (t - 0.72) / 1.88))
        let envelope = pow(sin(.pi * waveProgress), 2)
        angle = sin(waveProgress * .pi * 6) * 0.16 * envelope
    }
}
