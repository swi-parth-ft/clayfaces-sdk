import Foundation

/// Samples the whole performance on one clock, including the transition across the loop.
nonisolated struct LumaNotchMotion {
    let seconds: Double
    let strength: Float

    var variation: UInt8 = 0

    private static let cycle = 12.8

    // Separate crests let a smile reach the cheeks and open the jaw progressively.
    // The curves wrap from their last key to their first with continuous velocity.
    private static let smile = Curve([
        (0, 0.32), (0.80, 0.18), (1.48, 0.85), (3.50, 0.26), (4.38, 0.42),
        (5.12, 0.95), (6.92, 0.48), (7.76, 0.24), (8.75, 0.66), (10.40, 0.20), (11.55, 0.62)
    ])
    private static let jaw = Curve([
        (0, 0.04), (1.02, 0.015), (1.72, 0.21), (3.18, 0.012),
        (4.48, 0.045), (5.45, 0.36), (6.06, 0.19), (6.46, 0.23), (7.61, 0.025),
        (8.98, 0.15), (10.35, 0.018), (11.72, 0.13)
    ])
    private static let brows = Curve([
        (0, 0.16), (0.92, 0.50), (1.60, 0.07), (3.09, 0.21), (3.76, 0.61),
        (4.46, 0.11), (5.34, 0.22), (6.04, 0.06), (7.33, 0.41),
        (8.65, 0.12), (9.56, 0.36), (10.72, 0.10), (11.76, 0.29)
    ])
    private static let inclination = Curve([
        (0, 0.12), (1.02, -0.39), (2.21, 0.50), (3.95, 0.95), (4.88, 0.16),
        (5.85, -0.60), (7.25, -0.16), (8.14, -0.74), (9.96, 0.40), (11.20, -0.22)
    ])

    private static let blinkChannels = ["Blink left", "Blink right", "eyeBlinkLeft", "eyeBlinkRight",
                                        "eyeWideLeft", "eyeWideRight", "eyeSquintLeft", "eyeSquintRight"]
    private static let gazeChannels = ["eyeLookInLeft", "eyeLookInRight", "eyeLookOutLeft", "eyeLookOutRight",
                                       "eyeLookUpLeft", "eyeLookUpRight", "eyeLookDownLeft", "eyeLookDownRight"]
    private static let blinks: [(start: Double, close: Double, open: Double, offset: Double)] = [
        (0.97, 0.064, 0.115, 0.007),
        (3.58, 0.073, 0.129, -0.009),
        (6.92, 0.058, 0.105, 0.006),
        (7.24, 0.062, 0.096, -0.005),
        (10.37, 0.067, 0.123, 0.008)
    ]

    private var elapsed: Double { seconds.isFinite ? max(0, seconds) : 0 }
    private var time: Double {
        let pace = 1 + Double(variation & 31) / 400
        return (elapsed * pace).truncatingRemainder(dividingBy: Self.cycle)
    }
    private var mirror: Float { variation & 128 == 0 ? 1 : -1 }
    private var amount: Float { strength.isFinite ? min(1, max(0, strength)) : 0 }

    func weights(over expression: [String: Float], animatePreset: Bool = false) -> [String: Float] {
        guard amount > 0 else { return expression }
        let t = time
        let smile = Self.smile.value(at: t)
        let relaxed = Self.smile.value(at: t - 0.11)
        var result = expression
        if animatePreset {
            // Vary the chosen affect while keeping a deliberate wink or gaze.
            let emphasis = 1 - amount * 0.55 * (1 - smile)
            for (key, value) in expression where !Self.blinkChannels.contains(key) && !Self.gazeChannels.contains(key) {
                result[key] = value * emphasis
            }
        }

        let hasMouthPose = expression.keys.contains { key in
            key.hasPrefix("mouth") || key.hasPrefix("jaw") || key.hasPrefix("cheek")
                || ["Smile left", "Smile right", "Jaw open", "Pucker", "Tongue out"].contains(key)
        }
        let isSmilePreset = animatePreset && expression["Smile left"] != nil
        if !hasMouthPose || isSmilePreset {
            // A small difference in lip-corner timing reads clearly at notch size.
            let trailing = Self.smile.value(at: t - 0.032)
            if !hasMouthPose {
                result["Smile left"] = amount * (mirror > 0 ? smile : trailing)
                result["Smile right"] = amount * (mirror > 0 ? trailing : smile)
            }
            if expression["Jaw open"] == nil {
                result["Jaw open"] = amount * Self.jaw.value(at: t)
            }
            let cheeks = amount * 0.48 * relaxed * relaxed
            result["cheekSquintLeft"] = cheeks
            result["cheekSquintRight"] = cheeks
        }
        if !expression.keys.contains(where: { $0.localizedCaseInsensitiveContains("brow") }) {
            let lift = Self.brows.value(at: t)
            let trailing = Self.brows.value(at: t - 0.075)
            result["Inner brows up"] = amount * lift * 0.53
            result["Left brow up"] = amount * (mirror > 0 ? 0.66 * lift : 0.37 * trailing)
            result["Right brow up"] = amount * (mirror > 0 ? 0.37 * trailing : 0.66 * lift)
        }
        if !Self.blinkChannels.contains(where: { expression[$0] != nil }) {
            let left = blink(at: time, rightEye: false) * amount
            let right = blink(at: time, rightEye: true) * amount
            if left > 0 { result["Blink left"] = left }
            if right > 0 { result["Blink right"] = right }
        }
        if !Self.gazeChannels.contains(where: { expression[$0] != nil }) {
            let gaze = mirror * amount * (
                0.21 * gesture(at: time, start: 1.43, reach: 1.55, release: 2.04, end: 2.22) -
                0.18 * gesture(at: time, start: 5.27, reach: 5.42, release: 5.94, end: 6.12) +
                0.12 * gesture(at: time, start: 8.69, reach: 8.83, release: 9.12, end: 9.28)
            )
            if gaze > 0 {
                result["eyeLookInLeft"] = gaze
                result["eyeLookOutRight"] = gaze
            } else if gaze < 0 {
                result["eyeLookOutLeft"] = -gaze
                result["eyeLookInRight"] = -gaze
            }
        }
        return result
    }

    // The eyes start and return first. The head moves more slowly and settles
    // slightly later, leaving stretches of direct eye contact between glances.
    private var rightTurn: Float {
        gesture(at: time, start: 1.54, reach: 1.92, release: 2.11, end: 2.47)
    }

    private var leftTurn: Float {
        gesture(at: time, start: 5.39, reach: 5.77, release: 6.01, end: 6.38)
    }

    var yaw: Float {
        mirror * amount * (0.077 * rightTurn - 0.064 * leftTurn + 0.042 * Self.inclination.value(at: time))
    }

    var pitch: Float {
        let nod = gesture(at: time, start: 8.81, reach: 9.08, release: 9.16, end: 9.56)
        let smileNod = 0.048 * (Self.smile.value(at: time - 0.18) - 0.40)
        return amount * (smileNod + 0.016 * rightTurn - 0.019 * leftTurn - 0.030 * nod)
    }

    var roll: Float {
        mirror * amount * (0.060 * Self.inclination.value(at: time - 0.10) - 0.014 * rightTurn + 0.018 * leftTurn)
    }

    var breath: Float {
        let phase = elapsed.truncatingRemainder(dividingBy: 3.8) / 3.8
        return amount * Float(0.5 - 0.5 * cos(2 * .pi * phase))
    }

    private func blink(at time: Double, rightEye: Bool) -> Float {
        for blink in Self.blinks {
            let start = blink.start + (rightEye ? blink.offset : 0)
            let closed = start + blink.close
            let release = closed + 0.018
            let end = release + blink.open
            if start < time && time < end {
                return gesture(at: time, start: start, reach: closed, release: release, end: end)
            }
        }
        return 0
    }

    private func gesture(at time: Double, start: Double, reach: Double, release: Double, end: Double) -> Float {
        ease((time - start) / (reach - start)) * (1 - ease((time - release) / (end - release)))
    }

    private func ease(_ progress: Double) -> Float {
        let t = Float(min(1, max(0, progress)))
        return t * t * (3 - 2 * t)
    }

    /// Periodic cubic Hermite interpolation. Same-direction segments share a
    /// tangent; each local maximum or minimum has a horizontal tangent.
    private struct Curve {
        private struct Key {
            let time: Double
            let value: Float
            let slope: Float
        }
        private let keys: [Key]

        init(_ points: [(Double, Float)]) {
            let count = points.count
            keys = points.indices.map { i in
                let (t, v) = points[i]
                let (previousTime, previous) = points[(i + count - 1) % count]
                let (nextTime, next) = points[(i + 1) % count]
                let before = (v - previous) / Float(t - previousTime + (i == 0 ? cycle : 0))
                let after = (next - v) / Float(nextTime - t + (i == count - 1 ? cycle : 0))
                let slope: Float = before * after > 0 ? 2 * before * after / (before + after) : 0
                return Key(time: t, value: v, slope: slope)
            }
        }

        func value(at seconds: Double) -> Float {
            let t = seconds - floor(seconds / cycle) * cycle
            let i = keys.lastIndex { $0.time <= t } ?? keys.count - 1
            let a = keys[i], b = keys[(i + 1) % keys.count]
            let duration = b.time - a.time + (b.time <= a.time ? cycle : 0)
            let u = Float((t - a.time) / duration)
            let eased = u * u * (3 - 2 * u)
            let tangent = u * (1 - u) * ((1 - u) * a.slope - u * b.slope)
            return a.value + (b.value - a.value) * eased + Float(duration) * tangent
        }
    }
}
