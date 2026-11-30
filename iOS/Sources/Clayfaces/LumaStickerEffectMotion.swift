import Foundation
import simd

/// Motion for the static props in the sticker catalog. Source prop indices
/// follow the unfiltered order in the authored configuration.
nonisolated enum LumaStickerEffectMotion {
    enum Kind: String, Sendable {
        case overlay, prop, surface
    }

    enum Mask: String, Sendable {
        case all, bird, birdTrail
    }

    struct Element: Identifiable, Sendable {
        let id, title: String
        let kind: Kind
        let sourceIndex: Int
        let partIndex: Int?
        /// Normalized source image rectangle (top-left X, Y, width, height).
        /// The cropped sprite retains its authored offset and uses its midpoint as pivot.
        let region: SIMD4<Float>?
        let mask: Mask
        /// An explicit pivot in normalized head-height units for a mesh part.
        let pivot: SIMD3<Float>?
        let group: String?
        fileprivate let profile: Profile
        // Wingtip landmarks within each cropped bird, measured in its original artwork.
        var kissHeartIndex: Int? {
            if case let .flyingHeart(index) = profile { return index }
            return nil
        }

        var confettiIndex: Int? {
            if case let .confetti(index) = profile { return index }
            return nil
        }

        var notchConfetti: LumaNotchConfetti? {
            if case let .notchConfetti(index) = profile { return .init(index: index) }
            return nil
        }

        var wingTip: SIMD2<Float>? {
            switch id {
            case "bird-front-left": SIMD2(0.12, 0.57)
            case "bird-front-middle": SIMD2(0.75, 0.80)
            case "bird-front-right": SIMD2(0.85, 0.13)
            case "bird-back-left": SIMD2(0.59, 0.12)
            case "bird-back-right": SIMD2(0.11, 0.31)
            default: nil
            }
        }
    }

    struct Sample: Equatable, Sendable {
        /// Positive X is right, Y is up and Z is toward the viewer. Units are
        /// half of the authored sticker canvas for overlays, head height for meshes.
        var translation = SIMD3<Float>.zero
        var rotation = SIMD3<Float>.zero   // Euler radians
        var scale = SIMD3<Float>(repeating: 1)
        var opacity: Float = 1            // Gain relative to the gesture envelope.
        var flightProgress: Float?
        var unroll: Float = 0
        var wingBeat: Float = 0
        var depth: Float?                 // Optional native overlay depth, in [-30, 30].
    }

    fileprivate enum Profile: Sendable {
        case bird(Float), trail(Bool), halo
        case stationary, cryingTear, sweat, wateryEyes
        case flyingHeart(Int), eyeHeart(Float), floatingHeart(Int), star(Float)
        case steam(Float), symbols, cloud(Int), bulb, laptop
        case dreamLetter(Int), dreamShadow
        case hornBase, hornPaper, confetti(Int), notchConfetti(Int), tissue
        case burstCloud, shockwave, shard(Int), fracture
    }

    static let stickerIDs = catalog.keys.sorted()

    static func elements(for sticker: String) -> [Element] {
        catalog[sticker] ?? []
    }

    /// Seconds advance cycles during the hold. Progress is the elapsed one-shot
    /// phase and stays at 1 after an effect's entrance has finished.
    static func sample(_ element: Element, at seconds: Float, progress: Float) -> Sample {
        let t = seconds.isFinite ? min(86_400, max(0, seconds)) : 0
        let p = progress.isFinite ? progress.clamped : 0
        var sample = Sample()

        switch element.profile {
        case .bird(let phase):
            let turn = phase - t * 2.95
            let front = cos(turn)
            let relativeFront = front - cos(phase)
            let flap = sin(t * 19 + phase) - sin(phase)
            sample.translation = SIMD3(0.89 * (sin(turn) - sin(phase)),
                                       0.138 * relativeFront + 0.018 * flap, 0)
            sample.rotation.z = 0.14 * (sin(turn) - sin(phase)) + 0.090 * flap
            let perspective = (0.95 + 0.11 * front) / (0.95 + 0.11 * cos(phase))
            sample.scale = SIMD3(perspective, perspective * (1 + 0.040 * flap), 1)
            // Front sprites face left and rear sprites face right. Turn the bill
            // into the direction of flight as the bird rounds each side.
            let turnWeight = ease((0.45 - front) / 0.9) - ease((0.45 - cos(phase)) / 0.9)
            sample.rotation.y = .pi * turnWeight
            sample.wingBeat = sin(t * 19 + phase) - sin(phase)
            sample.depth = 30 * front
        case .trail(let front):
            let wave = sin(t * 2.95 + (front ? 0 : .pi))
            sample.rotation.z = 0.045 * wave
            sample.scale = SIMD3(1 + 0.035 * wave, 1 - 0.065 * wave, 1)
            sample.opacity = 0.67 + 0.21 * wave
        case .halo:
            let lift = ease(p / 0.32)
            let bob = sin(t * 3.7)
            sample.translation = SIMD3(0.027 * sin(t * 2.45), 0.055 * bob - 0.22 * (1 - lift), 0)
            sample.rotation.z = 0.13 * sin(t * 2.45)
            sample.scale = SIMD3(1 + 0.024 * bob, 0.91 + 0.09 * lift + 0.055 * bob, 1)
        case .cryingTear:
            let drop = repeatCycle(t, period: 1.16)
            sample.translation = SIMD3(-0.057 * drop, 0.11 - 0.42 * drop * drop, 0)
            sample.rotation.z = -0.19 * drop
            sample.scale = SIMD3(0.83 + 0.13 * drop, 0.68 + 0.39 * drop, 1)
            sample.opacity = window(drop, onset: 0.12, fade: 0.20)
        case .stationary:
            break
        case .sweat:
            let drop = repeatCycle(t + 0.12, period: 1.55)
            sample.translation = SIMD3(0.072 * drop, 0.042 - 0.22 * drop * drop, 0)
            sample.rotation.z = -0.29 * drop
            sample.scale = SIMD3(0.79 + 0.19 * drop, 0.71 + 0.34 * drop, 1)
            sample.opacity = window(drop, onset: 0.16, fade: 0.23)
        case .wateryEyes:
            sample.opacity = ease(p / 0.28) * (0.83 + 0.17 * cos(t * 6.2))
        case .flyingHeart(let index):
            let heart = LumaKissFlight.hearts[index]
            let age = (t - heart.birth) / heart.lifespan
            guard (0..<1).contains(age) else { sample.opacity = 0; return sample }
            sample.flightProgress = age
            sample.opacity = ease(age / 0.09) * (1 - ease((age - 0.70) / 0.30))
            sample.scale = SIMD3(repeating: (0.38 + 0.62 * ease(age / 0.16)) * (1 + 0.43 * age))
            sample.rotation.z = heart.twist * (0.18 + 0.82 * sin(age * 3.5))
        case .eyeHeart(let side):
            let pulse = beat(t * 1.45 + (side > 0 ? 0.07 : 0))
            sample.scale = SIMD3(repeating: 0.83 + 0.18 * ease(p / 0.22) + 0.20 * pulse)
            sample.rotation.z = side * 0.10 * pulse
            sample.translation.y = 0.015 * pulse
        case .floatingHeart(let index):
            let variation = Float(index)
            let pulse = beat(t * 1.38 + variation * 0.18)
            let wave = sin(t * 3.8 + variation * 1.9)
            let entrance = ease((p - variation * 0.055) / 0.26)
            sample.translation = SIMD3(0.041 * wave, 0.053 * wave - 0.18 * (1 - entrance), 0)
            sample.rotation.z = 0.22 * wave
            sample.scale = SIMD3(repeating: 0.65 + 0.31 * entrance + 0.16 * pulse)
            sample.opacity = entrance
        case .star(let side):
            let phase: Float = side > 0 ? 1.1 : 0
            let twinkle = pow(0.5 + 0.5 * sin(t * 7.8 + phase), 3)
            sample.rotation.z = side * 0.20 * sin(t * 4.2 + phase)
            sample.scale = SIMD3(repeating: 0.83 + 0.18 * ease(p / 0.25) + 0.19 * twinkle)
            sample.opacity = 0.72 + 0.28 * twinkle
        case .steam(let side):
            let puff = repeatCycle(t + (side > 0 ? 0.04 : 0.20), period: 0.66)
            sample.translation = SIMD3(side * (0.18 * puff - 0.038),
                                       -0.21 * puff + 0.035 * sin(puff * .pi), 0)
            sample.rotation.z = side * 0.20 * puff
            sample.scale = SIMD3(repeating: 0.60 + 0.81 * puff)
            sample.opacity = window(puff, onset: 0.15, fade: 0.38)
        case .symbols:
            let settle = exp(-6.9 * p)
            sample.translation = SIMD3(0.040 * sin(t * 21) * (0.24 + 0.76 * settle),
                                       -0.11 * (1 - ease(p / 0.22)) + 0.012 * sin(t * 11), 0)
            sample.rotation.z = 0.13 * sin(t * 17) * (0.35 + 0.65 * settle)
            sample.scale = SIMD3(repeating: 0.91 + 0.09 * ease(p / 0.2) + 0.055 * sin(t * 12))
        case .cloud(let index):
            let phase = Float(index) * 1.63
            sample.translation = SIMD3(0.11 * sin(t * 1.8 + phase), 0.063 * cos(t * 1.32 + phase), 0)
            sample.rotation.z = 0.075 * sin(t * 1.8 + phase)
            sample.scale = SIMD3(repeating: 0.95 + 0.055 * sin(t * 2.8 + phase))
        case .bulb:
            let lift = ease(p / 0.27)
            let light = beat(t * 1.14)
            sample.translation = SIMD3(0.036 * sin(t * 2.7), 0.051 * sin(t * 3.3) - 0.2 * (1 - lift), 0)
            sample.rotation.z = 0.19 * sin(t * 3.3)
            sample.scale = SIMD3(repeating: 0.64 + 0.36 * lift + 0.15 * light)
            sample.opacity = lift * (0.82 + 0.18 * light)
        case .laptop:
            let raise = ease(p / 0.42)
            sample.translation.y = -0.29 * (1 - raise) + 0.025 * sin(t * 4.5)
            sample.rotation.z = -0.09 * (1 - raise) + 0.025 * sin(t * 4.5 + 0.35)
            sample.scale = SIMD3(0.95 + 0.05 * raise, 0.88 + 0.12 * raise, 1)
        case .dreamLetter(let index):
            let drift = repeatCycle(t + Float(index) * 0.37 + 0.20, period: 1.6)
            sample.translation = SIMD3(0.12 * drift - 0.045, 0.28 * drift - 0.10, 0)
            sample.rotation.z = -0.15 + 0.32 * drift
            sample.scale = SIMD3(repeating: 0.58 + 0.59 * drift)
            sample.opacity = window(drift, onset: 0.23, fade: 0.26)
        case .dreamShadow:
            let breath = sin(t * 3.927 + 0.39)
            sample.translation = SIMD3(0.024 * breath, 0.057 * breath, 0)
            sample.scale = SIMD3(repeating: 0.94 + 0.08 * breath)
            sample.opacity = 0.54 + 0.16 * breath
        case .hornBase, .hornPaper:
            let lift = ease(p / 0.25)
            let tremor = exp(-4 * p) * sin(t * 32)
            sample.translation = SIMD3(0, -0.041 * (1 - lift), 0.016 * tremor)
            sample.rotation.z = -0.10 * (1 - lift) + 0.019 * tremor
            if case .hornPaper = element.profile {
                sample.unroll = ease((t - 0.40) / 0.46) * (1 - ease((t - 1.46) / 0.58))
                let hinge = element.pivot ?? .zero
                let angle = sample.rotation.z
                let carried = SIMD3(cos(angle) * hinge.x - sin(angle) * hinge.y,
                                    sin(angle) * hinge.x + cos(angle) * hinge.y, hinge.z)
                sample.translation += carried - hinge
            }
        case .confetti(let index), .notchConfetti(let index):
            let age: Float
            if let piece = element.notchConfetti {
                age = (t - piece.birth) / piece.lifespan
            } else {
                age = (t - LumaHornEmission.time - Float(index % 3) * 0.018) / (1.05 + 0.035 * Float(index))
            }
            guard (0..<1).contains(age) else { sample.opacity = 0; return sample }
            sample.flightProgress = age
            sample.opacity = ease(age / 0.045) * (1 - ease((age - 0.78) / 0.22))
            let sign: Float = index.isMultiple(of: 2) ? 1 : -1
            sample.rotation = SIMD3(sin(age * 13 + Float(index)) * 0.55, sign * age * 7, sign * age * 4.1)
            sample.scale = SIMD3(repeating: 0.45 + 0.55 * ease(age / 0.12))
        case .tissue:
            let raise = ease(p / 0.37)
            let flutter = sin(t * 17)
            sample.translation = SIMD3(0.015 * flutter * raise, -0.17 * (1 - raise) + 0.023 * flutter * raise,
                                       -0.05 * (1 - raise))
            sample.rotation = SIMD3(-0.22 * (1 - raise) + 0.05 * flutter * raise, 0.055 * sin(t * 13), 0.044 * flutter)
            sample.scale.y = 0.83 + 0.17 * raise + 0.040 * flutter * raise
        case .burstCloud:
            let burst = ease((p - 0.08) / 0.56)
            sample.translation.y = -0.24 + 0.39 * burst
            sample.rotation.z = 0.063 * sin(t * 4)
            sample.scale = SIMD3(repeating: 0.50 + 0.68 * burst)
            sample.opacity = ease((p - 0.06) / 0.27) * (1 - 0.43 * ease((p - 0.65) / 0.35))
        case .shockwave:
            let impulse = ease((p - 0.06) / 0.65)
            sample.scale = SIMD3(repeating: 0.45 + 1.08 * impulse)
            sample.opacity = window(((p - 0.04) / 0.95).clamped, onset: 0.16, fade: 0.54)
        case .shard(let index):
            let direction = shardDirections[index]
            let launch = ((p - 0.075 - Float(index % 3) * 0.025) / 0.87).clamped
            let burst = ease(launch)
            sample.translation = direction * (-0.63 + 0.91 * burst)
            sample.translation.y += 0.23 * launch - 0.38 * launch * launch
            sample.rotation = SIMD3(1.34, 1.66, -1.15) * direction * burst
            sample.scale = SIMD3(repeating: 0.49 + 0.51 * ease(launch / 0.39))
            sample.opacity = ease(launch / 0.13) * (1 - 0.39 * ease((launch - 0.69) / 0.31))
        case .fracture:
            sample.opacity = ease((p - 0.035) / 0.43)
        }
        return sample
    }

    private static func overlay(_ id: String, _ title: String, index: Int,
                                _ profile: Profile, _ rect: SIMD4<Float>? = nil,
                                mask: Mask = .all, group: String? = nil) -> Element {
        Element(id: id, title: title, kind: .overlay, sourceIndex: index, partIndex: nil,
                region: rect.map { $0 / 400 }, mask: mask, pivot: nil, group: group, profile: profile)
    }

    private static func prop(_ id: String, _ title: String, index: Int, part: Int,
                             _ profile: Profile, pivot: SIMD3<Float>? = nil, group: String? = nil) -> Element {
        Element(id: id, title: title, kind: .prop, sourceIndex: index, partIndex: part, region: nil,
                mask: .all, pivot: pivot, group: group, profile: profile)
    }

    private static func surface(_ id: String, _ title: String, _ profile: Profile) -> Element {
        Element(id: id, title: title, kind: .surface, sourceIndex: 0, partIndex: nil, region: nil,
                mask: .all, pivot: nil, group: nil, profile: profile)
    }

    private static let confettiRects: [SIMD4<Float>] = [
        SIMD4(140,7,38,37), SIMD4(313,15,42,41), SIMD4(220,37,45,40),
        SIMD4(347,104,34,36), SIMD4(19,255,41,40), SIMD4(333,317,33,32),
        SIMD4(27,333,42,41), SIMD4(253,339,34,34), SIMD4(103,350,42,40)
    ]

    private static let notchConfetti = (0..<LumaNotchConfetti.count).map { index in
        overlay("notch-confetti-\(index + 1)", "Notch Confetti \(index + 1)", index: 1,
                .notchConfetti(index), confettiRects[index % confettiRects.count])
    }

    // Directions follow the photographed shard positions and depth around the skull.
    private static let shardDirections: [SIMD3<Float>] = [
        SIMD3(0.55,0.77,-0.34), SIMD3(0.49,0.35,0.25), SIMD3(0.33,0.77,-0.44),
        SIMD3(-0.56,0.38,-0.29), SIMD3(-0.39,0.24,0.27), SIMD3(-0.40,0.77,-0.44),
        SIMD3(-0.36,0.39,-0.42), SIMD3(0.38,0.43,0.46), SIMD3(-0.53,0.72,-0.02)
    ]

    private static let catalog: [String: [Element]] = [
        "crying_face": [
            overlay("tear", "Tear", index: 0, .cryingTear, SIMD4(116,215,41,62)),
            surface("watery-eyes", "Watery Eyes", .wateryEyes)
        ],
        "dizzy_birds": [
            overlay("bird-front-left", "Left Front Bird", index: 0, .bird(-0.99), SIMD4(0,125,86,51), mask: .bird),
            overlay("bird-front-middle", "Center Front Bird", index: 0, .bird(-0.21), SIMD4(118,63,77,52), mask: .bird),
            overlay("bird-front-right", "Right Front Bird", index: 0, .bird(0.52), SIMD4(246,44,68,74), mask: .bird),
            overlay("bird-back-left", "Left Rear Bird", index: 1, .bird(3.59), SIMD4(81,149,68,66), mask: .bird),
            overlay("bird-back-right", "Right Rear Bird", index: 1, .bird(2.27), SIMD4(291,131,75,51), mask: .bird),
            overlay("trail-front", "Front Orbit Trail", index: 0, .trail(true), mask: .birdTrail),
            overlay("trail-back", "Rear Orbit Trail", index: 1, .trail(false), mask: .birdTrail)
        ],
        "exploding_head": [
            overlay("cloud", "Burst Cloud", index: 0, .burstCloud),
            overlay("shockwave", "Shockwave", index: 1, .shockwave),
            surface("fracture", "Head Fracture", .fracture)
        ] + (0..<9).map { prop(numbered("shard", $0), "Shard \($0 + 1)", index: 2, part: $0, .shard($0)) },
        "face_blowing_a_kiss": LumaKissFlight.hearts.indices.map { i in
            // Native heart artwork has a 300-square transparent canvas.
            let rect = SIMD4<Float>(166, 158, 64, 72) * (400.0 / 300.0)
            return overlay(i == 0 ? "heart" : numbered("heart", i), "Flying Heart \(i + 1)",
                           index: 0, .flyingHeart(i), rect)
        },
        "face_with_party_horn": [
            prop("mouthpiece", "Mouthpiece", index: 0, part: 0, .hornBase, pivot: .zero, group: "horn"),
            prop("spiral", "Paper Spiral", index: 0, part: 1, .hornPaper, pivot: SIMD3(0.24,-0.012,0.060), group: "horn")
        ] + confettiRects.enumerated().map {
            overlay(numbered("confetti", $0.offset), "Confetti \($0.offset + 1)", index: 1, .confetti($0.offset), $0.element)
        } + notchConfetti,
        "face_with_starry_eyes": [
            overlay("star-left", "Left Star", index: 0, .star(-1)),
            overlay("star-right", "Right Star", index: 1, .star(1))
        ],
        "face_with_steam_from_nose": [
            overlay("steam-right", "Right Steam Puff", index: 0, .steam(1)),
            overlay("steam-left", "Left Steam Puff", index: 1, .steam(-1))
        ],
        "face_with_symbols_over_mouth": [
            overlay("symbols", "Mouth Symbols", index: 0, .symbols)
        ],
        "face_with_tears_of_joy": [
            overlay("tear-left", "Left Tear", index: 0, .stationary, SIMD4(73,203,59,64)),
            overlay("tear-right", "Right Tear", index: 0, .stationary, SIMD4(267,203,59,64)),
            surface("watery-eyes", "Watery Eyes", .wateryEyes)
        ],
        "grinning_face_with_sweat": [
            overlay("sweat", "Sweat Drop", index: 0, .sweat)
        ],
        "halo": [
            overlay("halo-front", "Front Halo", index: 0, .halo, group: "halo"),
            overlay("halo-back", "Back Halo", index: 1, .halo, group: "halo")
        ],
        "head_in_clouds": [
            overlay("cloud-lower-back", "Lower Back Cloud", index: 0, .cloud(0)),
            overlay("cloud-lower-front", "Lower Front Cloud", index: 1, .cloud(1)),
            overlay("cloud-upper-back", "Upper Back Cloud", index: 2, .cloud(2)),
            overlay("cloud-upper-front", "Upper Front Cloud", index: 3, .cloud(3))
        ],
        "person_with_lightbulb": [
            overlay("bulb", "Lightbulb", index: 1, .bulb)
        ],
        "person_with_tissue": [
            prop("tissue", "Tissue", index: 0, part: 0, .tissue, pivot: SIMD3(0,0,0.04))
        ],
        "sleeping_face": [
            overlay("z-small", "Small Z", index: 0, .dreamLetter(0), SIMD4(232,210,36,44)),
            overlay("z-middle", "Middle Z", index: 0, .dreamLetter(1), SIMD4(262,176,42,52)),
            overlay("z-large", "Large Z", index: 0, .dreamLetter(2), SIMD4(298,135,50,61)),
            overlay("z-shadow", "Z Shadows", index: 1, .dreamShadow, SIMD4(228,183,72,81))
        ],
        "smiling_face_with_heart-shaped_eyes": [
            overlay("heart-left", "Left Heart", index: 0, .eyeHeart(-1)),
            overlay("heart-right", "Right Heart", index: 1, .eyeHeart(1))
        ],
        "smiling_face_with_smiling_eyes_and_three_hearts": [
            overlay("heart-upper", "Upper Heart", index: 0, .floatingHeart(0)),
            overlay("heart-right", "Right Heart", index: 1, .floatingHeart(1)),
            overlay("heart-left", "Left Heart", index: 2, .floatingHeart(2))
        ],
        "technologist": [
            overlay("laptop", "Laptop", index: 0, .laptop)
        ]
    ]

    private static func numbered(_ prefix: String, _ index: Int) -> String {
        "\(prefix)-0\(index + 1)"
    }

    private static func anchor(_ region: SIMD4<Float>?) -> SIMD2<Float> {
        guard let region else { return .zero }
        return SIMD2(2 * region.x + region.z - 1, 1 - 2 * region.y - region.w)
    }

    private static func repeatCycle(_ time: Float, period: Float) -> Float {
        time.truncatingRemainder(dividingBy: period) / period
    }

    private static func ease(_ value: Float) -> Float {
        let x = value.clamped
        return x * x * (3 - 2 * x)
    }

    private static func window(_ progress: Float, onset: Float, fade: Float) -> Float {
        ease(progress / onset) * ease((1 - progress) / fade)
    }

    private static func beat(_ time: Float) -> Float {
        let cycle = repeatCycle(time, period: 1)
        let peak = max(0, 1 - abs(cycle - 0.17) / 0.13)
        let rebound = max(0, 1 - abs(cycle - 0.39) / 0.13)
        return ease(peak) + 0.44 * ease(rebound)
    }
}

private extension Float {
    nonisolated var clamped: Float { min(1, max(0, self)) }
}
