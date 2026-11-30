import Foundation

nonisolated public enum AvatarPerformance: String, CaseIterable, Sendable {
    case blink, smile, wave, laugh, kiss, surprise, angry, curious

    public var duration: Double {
        switch self {
        case .blink: 0.4
        case .smile: 1.2
        case .wave: AvatarWavePose.duration
        case .laugh: 2.4
        case .kiss: 3.2
        case .surprise: 1.0
        case .angry: 2.8
        case .curious: 7.65
        }
    }
}
