import simd

nonisolated struct LumaStickerEffectAdjustment: Codable, Equatable, Sendable {
    static let identity = Self()

    var x = 0.0
    var y = 0.0
    var z = 0.0
    var pitch = 0.0
    var yaw = 0.0
    var roll = 0.0
    var scale = 1.0
    var opacity = 1.0
    var speed = 1.0
    var intensity = 1.0
    var phase = 0.0
    var isVisible = true

    /// Stage points (+X right, +Y up, +Z toward the viewer).
    var translation: SIMD3<Float> { SIMD3(Float(x), Float(y), Float(z)) }
    /// Rotation about the X, Y and Z axes, in degrees.
    var rotationDegrees: SIMD3<Float> { SIMD3(Float(pitch), Float(yaw), Float(roll)) }

    enum Field: CaseIterable, Identifiable {
        case x, y, z, pitch, yaw, roll, scale, opacity, speed, intensity, phase

        var id: Self { self }

        var key: WritableKeyPath<LumaStickerEffectAdjustment, Double> {
            switch self {
            case .x: \.x
            case .y: \.y
            case .z: \.z
            case .pitch: \.pitch
            case .yaw: \.yaw
            case .roll: \.roll
            case .scale: \.scale
            case .opacity: \.opacity
            case .speed: \.speed
            case .intensity: \.intensity
            case .phase: \.phase
            }
        }

        var title: String {
            switch self {
            case .x: "X · horizontal"
            case .y: "Y · vertical"
            case .z: "Z · toward viewer"
            case .pitch: "Pitch · X rotation"
            case .yaw: "Yaw · Y rotation"
            case .roll: "Roll · Z rotation"
            case .scale: "Scale"
            case .opacity: "Opacity"
            case .speed: "Speed"
            case .intensity: "Intensity"
            case .phase: "Phase offset · cycles"
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .x, .y, .z: -250...250
            case .pitch, .yaw, .roll: -180...180
            case .scale: 0.05...4
            case .opacity: 0...1
            case .speed: 0...4
            case .intensity: 0...3
            case .phase: -1...1
            }
        }

        var step: Double {
            switch self {
            case .x, .y, .z: 0.5
            case .pitch, .yaw, .roll: 0.5
            default: 0.01
            }
        }

        var unit: String {
            switch self {
            case .x, .y, .z: "pt"
            case .pitch, .yaw, .roll: "°"
            case .scale, .speed, .intensity: "×"
            case .opacity, .phase: ""
            }
        }
    }

    func clamped() -> Self {
        var clean = self
        for field in Field.allCases {
            let value = self[keyPath: field.key]
            clean[keyPath: field.key] = value.isFinite
                ? min(field.range.upperBound, max(field.range.lowerBound, value))
                : Self.identity[keyPath: field.key]
        }
        return clean
    }
}
