import Foundation
import simd

/// The face, wrist path and fingers sample a single performance at the same instant.
nonisolated struct LumaNotchGesture {
    enum Kind: Equatable {
        case wave, kiss, laugh, angry, curious
        case sticker(String)

        init?(effect: PresentationEffect) {
            switch effect {
            case .wave: self = .wave
            case .kiss, .heartAccent: self = .kiss
            case .laugh: self = .laugh
            case .angry: self = .angry
            case .curious: self = .curious
            default: return nil
            }
        }

        var stickerID: String {
            switch self {
            case .wave: "person_waving"
            case .kiss: "chefs_kiss"
            case .laugh: "face_with_tears_of_joy"
            case .angry: "pouting_face"
            case .curious: "thinking_face"
            case .sticker(let id): id
            }
        }

        var effectStickerID: String { self == .kiss ? "face_blowing_a_kiss" : stickerID }

        var hasFlyingParticles: Bool { self == .kiss || stickerID == "face_with_party_horn" }

        var holdTime: Double {
            switch self {
            case .kiss, .sticker: 1.04
            case .wave: 2.60
            case .laugh: 1.62
            case .angry: 1.64
            case .curious: 2.33
            }
        }

        var duration: Double {
            switch self {
            case .wave: AvatarWavePose.duration
            case .kiss: AvatarPerformance.kiss.duration
            case .laugh: AvatarPerformance.laugh.duration
            case .angry: AvatarPerformance.angry.duration
            case .curious: 3.8
            case .sticker: 2.4
            }
        }
    }

    struct Playback {
        let kind: Kind
        var start: ContinuousClock.Instant
        var speed: Double = 1
        var offset: Double = 0
        var timing: LumaExpressionTiming

        func elapsed(at now: ContinuousClock.Instant) -> Double {
            offset + LumaNotchGesture.seconds(from: start, to: now) * speed
        }

        mutating func update(speed: Double, timing: LumaExpressionTiming, at now: ContinuousClock.Instant, looping: Bool) {
            let elapsed = max(0, elapsed(at: now))
            let local = looping ? elapsed.truncatingRemainder(dividingBy: self.timing.duration) : elapsed
            if let fraction = self.timing.holdFraction(at: local) {
                offset = timing.peak + fraction * timing.extra
            } else {
                offset = timing.playbackTime(forAuthored: self.timing.authoredTime(at: local))
            }
            start = now
            self.speed = speed
            self.timing = timing
        }

        func sample(at now: ContinuousClock.Instant, strength: Float, looping: Bool = false,
                    heldTime: Double? = nil) -> LumaNotchGesture? {
            let t = elapsed(at: now)
            let time = heldTime ?? (looping ? t.truncatingRemainder(dividingBy: timing.duration) : t)
            guard time >= 0, time < timing.duration, strength > 0 else { return nil }
            return LumaNotchGesture(kind: kind, time: time, timing: timing, strength: strength)
        }
    }

    let kind: Kind
    let elapsed: Float
    let playbackTime: Double
    let timing: LumaExpressionTiming
    let release: Float
    let swing: Float
    let blow: Float
    let chestLift: Float
    private let stickerStrength: Float
    private let kissHeadTurn: Float
    private let accent: Float
    private let winkTracks: (lid: Float, jaw: Float, tongue: Float)?

    var tuningPose: LumaNotchPreviewAction {
        switch kind {
        case .kiss: .kiss
        case .wave: .wave
        case .laugh: .laugh
        case .angry: .angry
        case .curious: .curious
        case .sticker(let id): .sticker(id)
        }
    }
    var tuningStrength: Float { release }

    // Room above the crown for the reference artwork, and beside it for wide gestures.
    // Both offsets ease away as the avatar returns to the ordinary notch framing.
    var framing: SIMD2<Float> {
        let peak: SIMD2<Float>
        switch kind.stickerID {
        case "happy_person_raising_one_hand", "person_with_lightbulb": peak = [0.22, 0.12]
        case "halo": peak = [0.12, 0.07]
        case "exploding_head": peak = [0.08, 0.085]
        case "dizzy_birds", "head_in_clouds": peak = [0.07, 0.04]
        case "person_meditating": peak = [0.24, -0.08]
        case "person_shrugging", "talk_to_the_hand": peak = [0.10, 0]
        default: return .zero
        }
        return peak * release
    }

    func rotating(_ ambient: simd_quatf) -> simd_quatf {
        guard stickerStrength > 0, let pose = LumaStickerFaceCatalog.pose(for: kind.stickerID) else { return ambient }
        let target: simd_quatf
        switch kind {
        case .kiss:
            let kissRelease = LumaStickerFaceCatalog.pose(for: "face_blowing_a_kiss")?.rotation ?? pose.rotation
            target = simd_slerp(pose.rotation, kissRelease, kissHeadTurn)
        case .laugh:
            target = simd_quatf(angle: 0.07 * accent, axis: [1, 0, 0]) * pose.rotation
        case .angry:
            target = simd_quatf(angle: -0.085 * accent, axis: [1, 0, 0]) * pose.rotation
        case .curious:
            target = simd_quatf(angle: -0.13 * accent, axis: [0, 1, 0]) * pose.rotation
        case .wave, .sticker:
            target = pose.rotation
        }
        return simd_slerp(ambient, target, stickerStrength)
    }

    static func seconds(from start: ContinuousClock.Instant, to now: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: now).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }

    init(kind: Kind, time: Double, timing: LumaExpressionTiming, strength: Float) {
        self.timing = timing
        playbackTime = time
        let elapsed = timing.authoredTime(at: time)
        self.kind = kind
        self.elapsed = Float(elapsed)
        func ramp(_ from: Double, _ to: Double) -> Float {
            let t = min(1, max(0, (elapsed - from) / (to - from)))
            return Float(t * t * t * (t * (6 * t - 15) + 10))
        }
        func span(_ start: Double, _ arrived: Double, _ leave: Double, _ end: Double) -> Float {
            ramp(start, arrived) * (1 - ramp(leave, end))
        }

        // Keep the wrist and laugh pulses moving through a longer hold. Fade
        // both ends so an arbitrary hold length can join the original motion.
        let inHold = time - timing.peak
        func fade(_ seconds: Double) -> Double {
            let t = max(0, min(1, seconds / 0.22))
            return t * t * (3 - 2 * t)
        }
        let sustain = fade(inHold) * fade(timing.extra - inHold)
        kissHeadTurn = kind == .kiss ? ramp(1.12, 1.78) : 0
        switch kind {
        case .sticker("winking_face"), .sticker("winking_face_with_stuck_out_tongue"):
            // The lid closes quickly as the smile develops. The jaw makes room
            // for the tongue and stays open until the tongue clears the lip again.
            winkTracks = (span(0.18, 0.54, 1.04, 1.71) * strength,
                          span(0, 0.83, 1.04, 2.35) * strength,
                          span(0.29, 1.04, 1.04, 1.96) * strength)
        default:
            winkTracks = nil
        }
        switch kind {
        case .wave:
            let wave = AvatarWavePose(elapsed: elapsed)
            release = Float(wave.lift) * strength
            swing = Float(wave.angle / 0.16 + sustain * sin(inHold * (.pi * 6 / 1.88))) * strength
            blow = 0
            stickerStrength = release
            accent = 0
            chestLift = 0
        case .kiss:
            release = span(0.06, 0.85, 2.04, 3.08) * strength
            swing = 0
            blow = ramp(1.12, 1.93)
            // The lips and eyelids start relaxing during the forward turn.
            // Face and head settle together as the last hearts leave the hand.
            stickerStrength = span(0.20, 0.80, 1.44, 2.37) * strength
            accent = 0
            chestLift = 0
        case .laugh, .angry, .curious, .sticker:
            let envelope: Float
            let gestureAccent: Float
            let breath: Float
            switch kind {
            case .laugh:
                envelope = span(0, 0.48, 1.62, kind.duration)
                // The jaw partly closes between exhales. The shoulders respond a beat later.
                let pulse = Float(sustain * pow(sin(inHold * .pi / 0.49), 2))
                gestureAccent = 0.75 * pulse + span(0.62, 0.75, 0.78, 0.99) + 0.75 * span(1.10, 1.23, 1.26, 1.49)
                breath = 0.40 * pulse + span(0.36, 0.60, 0.61, 0.86)
                    + 0.75 * span(0.87, 1.10, 1.11, 1.33)
                    + 0.52 * span(1.37, 1.60, 1.62, 1.94)
            case .angry:
                envelope = span(0, 0.62, 1.64, kind.duration)
                // A small recoil precedes the set jaw; a shorter one follows the stare.
                gestureAccent = span(0.15, 0.38, 0.40, 0.75) + 0.35 * span(1.24, 1.38, 1.40, 1.63)
                breath = 0
            case .curious:
                envelope = span(0, 0.92, 2.33, kind.duration)
                // The head tilts into the side glance, then settles on the raised brow.
                gestureAccent = span(0.24, 0.61, 0.67, 0.99)
                breath = 0
            default:
                // Pass through the reference frame while the face and hands
                // are settling, then return continuously to the live pose.
                envelope = span(0, 1.04, 1.04, kind.duration)
                gestureAccent = 0
                breath = 0
            }
            release = envelope * strength
            swing = 0
            blow = 0
            stickerStrength = release
            accent = gestureAccent
            chestLift = 0.92 * breath * release
        }
    }

    func applying(to ambient: [String: Float]) -> [String: Float] {
        guard stickerStrength > 0, let pose = LumaStickerFaceCatalog.pose(for: kind.stickerID) else { return ambient }
        // Unspecified muscles are neutral in the reference pose. Fade any opposing
        // idle muscles out with the same timing as the authored weights fade in.
        var weights = ambient.mapValues { $0 * (1 - stickerStrength) }
        for (channel, weight) in pose.weights {
            if let winkTracks {
                let amount: Float?
                switch channel {
                case "Blink left", "Blink right": amount = weight > 0.95 ? winkTracks.lid : nil
                case "Jaw open": amount = winkTracks.jaw
                case "Tongue out": amount = winkTracks.tongue
                default: amount = nil
                }
                if let amount {
                    weights[channel] = ambient[channel, default: 0] * (1 - amount) + weight * amount
                    continue
                }
            }
            let adjustment: Float
            switch (kind, channel) {
            case (.laugh, "Jaw open"): adjustment = 1 - 0.38 * accent
            case (.angry, "mouthPressLeft"), (.angry, "mouthPressRight"): adjustment = 1 - 0.35 * accent
            default: adjustment = 1
            }
            weights[channel, default: 0] += weight * adjustment * (1 - blow) * stickerStrength
        }
        if blow > 0, let kissRelease = LumaStickerFaceCatalog.pose(for: "face_blowing_a_kiss") {
            for (channel, weight) in kissRelease.weights {
                weights[channel, default: 0] += weight * blow * stickerStrength
            }
        }
        return weights
    }
}
