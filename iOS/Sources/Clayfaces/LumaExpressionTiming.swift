import Foundation

/// Vary the hold at the expressive beat while keeping entry and recovery at 1×.
nonisolated struct LumaExpressionTiming: Equatable {
    static let defaultDuration = 3.4
    let original: Double
    private let authoredPeak: Double
    private let holdStart: Double
    let duration: Double

    init(original: Double, peak: Double, duration: Double, holdStart: Double? = nil) {
        self.original = original
        self.authoredPeak = peak
        self.holdStart = holdStart ?? peak
        self.duration = max(original - (peak - self.holdStart), duration)
    }

    var extra: Double { max(0, duration - original) }
    private var removed: Double { max(0, original - duration) }
    var peak: Double { authoredPeak - removed }

    func authoredTime(at time: Double) -> Double {
        if removed > 0 {
            if time <= holdStart { return time }
            if time >= peak { return time + removed }
            return holdStart + (time - holdStart) * (authoredPeak - holdStart) / (peak - holdStart)
        }
        return min(time, peak) + max(0, time - (peak + extra))
    }

    func playbackTime(forAuthored time: Double) -> Double {
        if removed > 0 {
            if time <= holdStart { return time }
            if time >= authoredPeak { return time - removed }
            return holdStart + (time - holdStart) * (peak - holdStart) / (authoredPeak - holdStart)
        }
        return time <= peak ? time : time + extra
    }

    func holdFraction(at time: Double) -> Double? {
        guard extra > 0, time > peak, time < peak + extra else { return nil }
        return (time - peak) / extra
    }
}
