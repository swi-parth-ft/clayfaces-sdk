import Foundation
import simd

nonisolated enum LumaNotchPreviewAction: Hashable, CaseIterable, Identifiable {
    case reveal, grip, wave, kiss, blow, laugh, angry, curious
    case sticker(String)
    var id: Self { self }
    static let allCases: [Self] = [.reveal, .grip, .wave, .kiss, .blow, .laugh, .angry, .curious]
        + LumaStickerFaceCatalog.ids.map(Self.init(stickerID:)).filter {
            if case .sticker = $0 { return true }
            return false
        }
    init(stickerID: String) {
        switch stickerID {
        case "person_waving": self = .wave
        case "face_with_tears_of_joy": self = .laugh
        case "pouting_face": self = .angry
        case "thinking_face": self = .curious
        default: self = .sticker(stickerID)
        }
    }
    // These keys are also used by saved per-hand tuning.
    var rawValue: String {
        switch self {
        case .reveal: "reveal"
        case .grip: "grip"
        case .wave: "wave"
        case .kiss: "kiss"
        case .blow: "blow"
        case .laugh: "laugh"
        case .angry: "angry"
        case .curious: "curious"
        case .sticker(let id): "sticker/" + id
        }
    }
    static func stickerTitle(_ id: String) -> String {
        switch id {
        case "beKind": "Be Kind"
        case "callMe": "Call Me"
        case "chefs_kiss": "Chef’s Kiss"
        default: id.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
    var title: String {
        switch self {
        case .kiss: "Kiss · lip contact"
        case .blow: "Kiss · release"
        case .sticker(let id): Self.stickerTitle(id)
        default: rawValue.capitalized
        }
    }
    var kind: LumaNotchGesture.Kind? {
        switch self {
        case .reveal, .grip: nil
        case .wave: .wave
        case .kiss, .blow: .kiss
        case .laugh: .laugh
        case .angry: .angry
        case .curious: .curious
        case .sticker("face_blowing_a_kiss"): .kiss
        case .sticker(let id): .sticker(id)
        }
    }
    var heldFraction: Double {
        if let kind { return (self == .blow || self == .sticker("face_blowing_a_kiss") ? 1.97 : 1.04) / kind.duration }
        return self == .reveal ? 0.49 : 1
    }
}

nonisolated enum LumaHandSide: String, CaseIterable, Identifiable {
    case left, right
    var id: Self { self }
    var title: String { self == .left ? "Viewer-left hand" : "Viewer-right hand" }
}

nonisolated struct LumaHandTransform: Codable, Equatable, Sendable {
    var x = 0.0, y = 0.0, z = 0.0
    var pitch = 0.0, yaw = 0.0, roll = 0.0
    var scale = 1.0

    var translation: SIMD3<Float> { SIMD3(Float(x), -Float(y), Float(z)) }
    var rotation: simd_quatf {
        let d = Float.pi / 180
        return simd_quatf(angle: Float(roll)*d, axis: [0,0,1]) * simd_quatf(angle: Float(yaw)*d, axis: [0,1,0])
            * simd_quatf(angle: Float(pitch)*d, axis: [1,0,0])
    }

    enum Axis: String, CaseIterable, Identifiable {
        case x, y, z, pitch, yaw, roll, scale
        var id: Self { self }
        var key: WritableKeyPath<LumaHandTransform, Double> {
            switch self {
            case .x: \.x
            case .y: \.y
            case .z: \.z
            case .pitch: \.pitch
            case .yaw: \.yaw
            case .roll: \.roll
            case .scale: \.scale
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
            case .scale: "Hand scale"
            }
        }
        var range: ClosedRange<Double> {
            switch self {
            case .scale: 0.25...3
            case .pitch, .yaw, .roll: -180...180
            default: -250...250
            }
        }
        var step: Double { self == .scale ? 0.01 : 0.25 }
        var unit: String {
            switch self {
            case .scale: "×"
            case .pitch, .yaw, .roll: "°"
            default: "pt"
            }
        }
    }
}
