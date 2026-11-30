import Foundation
import simd

nonisolated struct LumaStageStickerEffect {
    let sticker: String
    let weight: Float
    let headHeight: CGFloat
    let appearance: [String: Double]
    let kissFlight: LumaKissFlight?
    let hornEmission: LumaHornEmission?
    let elements: [LumaStickerEffectMotion.Element]
    private let elapsed, duration, propTime: Float
    let animates: Bool
    private let whole: LumaStickerEffectAdjustment
    private let overrides: [String: LumaStickerEffectAdjustment]

    static func make(sticker: String, weight: Float, headHeight: CGFloat, appearance: [String: Double] = [:],
                     elapsed: Float = 0, duration: Float = 2.4, animates: Bool = true,
                     kissFlight: LumaKissFlight? = nil, hornEmission: LumaHornEmission? = nil, propTime: Float? = nil, whole: LumaStickerEffectAdjustment = .identity,
                     overrides: [String: LumaStickerEffectAdjustment] = [:]) -> Self? {
        let elements = LumaStickerEffectMotion.elements(for: sticker)
        guard !elements.isEmpty, weight.isFinite, weight > 0, headHeight.isFinite, headHeight > 0,
              whole.isVisible, whole.opacity > 0 else { return nil }
        return Self(sticker: sticker, weight: min(1, weight), headHeight: headHeight, appearance: appearance,
                    kissFlight: kissFlight, hornEmission: hornEmission, elements: elements, elapsed: elapsed, duration: max(0.001, duration), propTime: propTime ?? elapsed, animates: animates,
                    whole: whole, overrides: overrides)
    }

    func groupMatrix(around pivot: SIMD3<Float>) -> simd_float4x4 {
        LumaStickerElementPose.transform(pivot: pivot, translation: whole.translation,
            radians: whole.rotationDegrees * (.pi / 180), scale: SIMD3(repeating: Float(whole.scale)))
    }

    func pose(for element: LumaStickerEffectMotion.Element, at time: Float? = nil) -> LumaStickerElementPose {
        let elapsed = time ?? (element.group == "horn" ? propTime : self.elapsed)
        let local = overrides[element.id] ?? .identity
        let speed = Float(whole.speed * local.speed)
        let phase = Float(whole.phase + local.phase)
        let shifted: Float
        if let index = element.kissHeartIndex {
            let birth = LumaKissFlight.hearts[index].birth
            shifted = elapsed < birth ? 0 : birth + (elapsed - birth) * speed + phase * duration
        } else if element.confettiIndex != nil, let emission = hornEmission {
            shifted = LumaHornEmission.time + (elapsed - emission.birthTime) * speed + Float(local.phase) * duration
        } else {
            shifted = elapsed * speed + phase * duration
        }
        // Negative offsets wrap back into the previous gesture cycle. A sped-up
        // one-shot holds its destination while periodic motion continues.
        let seconds = shifted < 0 ? shifted - floor(shifted / duration) * duration : shifted
        let sample = animates ? LumaStickerEffectMotion.sample(element, at: seconds, progress: seconds / duration) : .init()
        let intensity = Float(whole.intensity * local.intensity)
        let inFlight = element.notchConfetti != nil || (element.confettiIndex != nil && hornEmission != nil)
        return LumaStickerElementPose(sample: sample, local: local, intensity: intensity,
                                      envelope: (inFlight ? 1 : weight) * Float(whole.opacity))
    }
}

nonisolated struct LumaStickerElementPose {
    let sample: LumaStickerEffectMotion.Sample
    let local: LumaStickerEffectAdjustment
    let intensity, envelope: Float

    var opacity: Float {
        guard local.isVisible else { return 0 }
        return min(1, max(0, 1 + intensity * (sample.opacity - 1))) * envelope * Float(local.opacity)
    }

    func depth(from original: Float) -> Float {
        original + ((sample.depth ?? original) - original) * intensity
    }

    func matrix(around pivot: SIMD3<Float>, unit: Float) -> simd_float4x4 {
        let scale = simd_max(SIMD3(repeating: 0.015), 1 + (sample.scale - 1) * intensity) * Float(local.scale)
        let animated = Self.rotation(sample.rotation * intensity)
        let adjusted = Self.rotation(local.rotationDegrees * (.pi / 180))
        return Self.transform(pivot: pivot, translation: local.translation + sample.translation * (unit * intensity),
                              rotation: adjusted * animated, scale: scale)
    }

    static func transform(pivot: SIMD3<Float>, translation: SIMD3<Float>, radians: SIMD3<Float>,
                          scale: SIMD3<Float>) -> simd_float4x4 {
        transform(pivot: pivot, translation: translation, rotation: rotation(radians), scale: scale)
    }

    private static func rotation(_ angles: SIMD3<Float>) -> simd_quatf {
        simd_quatf(angle: angles.z, axis: [0,0,1]) * simd_quatf(angle: angles.y, axis: [0,1,0])
            * simd_quatf(angle: angles.x, axis: [1,0,0])
    }

    private static func transform(pivot: SIMD3<Float>, translation: SIMD3<Float>, rotation: simd_quatf,
                                  scale: SIMD3<Float>) -> simd_float4x4 {
        var m = simd_float4x4(rotation)
        m[0] *= scale.x
        m[1] *= scale.y
        m[2] *= scale.z
        m[3] = SIMD4(pivot + translation, 1) - m * SIMD4(pivot, 0)
        return m
    }
}
