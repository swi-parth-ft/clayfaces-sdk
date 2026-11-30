public enum PresentationEffect: String, Codable, CaseIterable, Sendable {
    case gentlePop
    case softBounce
    case heartAccent
    case wave, kiss, laugh, angry, curious, noteOnly

    public var permitsActionOnly: Bool {
        self == .wave || self == .kiss || self == .laugh || self == .angry || self == .curious
    }

}
