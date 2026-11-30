import Foundation

nonisolated enum LumaFrameTarget: String, CaseIterable, Identifiable {
    case head = "Head", left = "Left hand", right = "Right hand"
    var id: Self { self }
}

nonisolated enum LumaPosePhase: String, CaseIterable, Identifiable {
    case before = "Before pose", during = "During pose", after = "After pose"
    var id: Self { self }

    func authoredFraction(for action: LumaNotchPreviewAction) -> Double {
        guard let kind = action.kind else {
            switch self { case .before: return 0.52; case .during: return 0.73; case .after: return 0.93 }
        }
        let peak = kind.holdTime, duration = kind.duration
        switch self {
        case .before: return min(0.36, peak * 0.33) / duration
        case .during: return peak / duration
        case .after: return 1 - min(0.40, (duration - peak) * 0.38) / duration
        }
    }

    func previewFraction(for action: LumaNotchPreviewAction, values: LumaNotchTuning.Values) -> Double {
        let fraction = authoredFraction(for: action)
        guard let kind = action.kind else { return fraction }
        let timing = values.timing(for: kind)
        let time = self == .during ? timing.peak : timing.playbackTime(forAuthored: fraction * timing.original)
        return time / timing.duration
    }

    /// The shoulders of the performance blend through the selected expression.
    /// Both ends meet the live idle face, including when the preview repeats.
    func strength(at fraction: Double, action: LumaNotchPreviewAction) -> Float {
        guard self != .during else { return 0 }
        let crest = authoredFraction(for: action)
        let peak = Self.during.authoredFraction(for: action)
        let start = self == .before ? 0 : max(peak, 1 - 2.4 * (1 - crest))
        let end = self == .before ? min(peak, 2.4 * crest) : 1
        let t = min(1, max(0, fraction < crest ? (fraction - start) / (crest - start) : (end - fraction) / (end - crest)))
        return Float(t * t * (3 - 2 * t))
    }
}

nonisolated enum LumaNotchLayer: String, CaseIterable, Identifiable {
    case automatic = "Automatic", behind = "Behind notch", front = "In front of notch"
    var id: Self { self }

    // First component opens the silhouette mask, second releases the palm
    // from its normal grip occlusion when the user sets a layer.
    var visibility: SIMD2<Float> {
        switch self { case .automatic: [1, 0]; case .behind: [0, 1]; case .front: [1, 1] }
    }
}

nonisolated struct LumaPoseKeyframe: Codable, Equatable, Sendable {
    let frame: Int
    var transform: LumaHandTransform
}

nonisolated extension LumaNotchPreviewAction {
    // Store normalized time so retiming an expression preserves every key.
    static let timelineTicks = 60_000
    var authoredDuration: Double { kind?.duration ?? 2 }
    var minimumPlaybackDuration: Double { kind.map { min($0.duration, LumaExpressionTiming.defaultDuration) } ?? 0.25 }
    var keyframeAction: Self { kind == .kiss ? .kiss : self }
    func trackKey(_ target: LumaFrameTarget) -> String { keyframeAction.rawValue + "/" + target.rawValue }
}

nonisolated extension LumaNotchTuning.Values {
    // The original track stays in authored time. A second track can be keyed
    // inside the extra hold, with the authored peak at both ends.
    func location(for action: LumaNotchPreviewAction, target: LumaFrameTarget, fraction: Double) -> (key: String, tick: Double) {
        let key = action.trackKey(target)
        let ticks = Double(LumaNotchPreviewAction.timelineTicks)
        guard let kind = action.kind else { return (key, fraction * ticks) }
        let timing = timing(for: kind)
        let time = fraction * timing.duration
        if let hold = timing.holdFraction(at: time) { return (key + "/hold", hold * ticks) }
        return (key, timing.authoredTime(at: time) / timing.original * ticks)
    }

    func transform(for action: LumaNotchPreviewAction, target: LumaFrameTarget, fraction: Double) -> LumaHandTransform {
        let key = action.trackKey(target)
        if let phases = tracks[key + "/phases"] {
            let authored = action.kind.map { kind in
                let timing = timing(for: kind)
                return timing.authoredTime(at: fraction * timing.duration) / timing.original
            } ?? fraction
            return interpolate(phases, at: authored * Double(LumaNotchPreviewAction.timelineTicks), endpoint: .init())
        }
        return originalTransform(for: action, target: target, fraction: fraction)
    }

    func originalTransform(for action: LumaNotchPreviewAction, target: LumaFrameTarget, fraction: Double) -> LumaHandTransform {
        let key = action.trackKey(target)
        let location = location(for: action, target: target, fraction: fraction)
        if location.key == key {
            return interpolate(tracks[key], at: location.tick, endpoint: .init())
        }
        guard let kind = action.kind else { return .init() }
        let peak = kind.holdTime / kind.duration * Double(LumaNotchPreviewAction.timelineTicks)
        let endpoint = interpolate(tracks[key], at: peak, endpoint: .init())
        return interpolate(tracks[location.key], at: location.tick, endpoint: endpoint)
    }

    private func interpolate(_ keys: [LumaPoseKeyframe]?, at frame: Double, endpoint: LumaHandTransform) -> LumaHandTransform {
        guard let keys, !keys.isEmpty else { return endpoint }
        let f = min(Double(LumaNotchPreviewAction.timelineTicks), max(0, frame))
        let upper = keys.firstIndex { Double($0.frame) >= f } ?? keys.count
        if upper < keys.count, Double(keys[upper].frame) == f { return keys[upper].transform }
        let before = upper > 0 ? keys[upper-1] : .init(frame: 0, transform: endpoint)
        let after = upper < keys.count ? keys[upper] : .init(frame: LumaNotchPreviewAction.timelineTicks, transform: endpoint)
        let t = (f - Double(before.frame)) / Double(max(1, after.frame - before.frame))
        let ease = t*t*(3-2*t)
        var value = before.transform
        for axis in LumaHandTransform.Axis.allCases {
            let start = before.transform[keyPath: axis.key]
            value[keyPath: axis.key] = start + (after.transform[keyPath: axis.key] - start) * ease
        }
        return value
    }
}

nonisolated extension LumaNotchTuning.Values {
    func layer(for action: LumaNotchPreviewAction, target: LumaFrameTarget, phase: LumaPosePhase) -> LumaNotchLayer {
        phaseLayers[action.trackKey(target)]?[phase.rawValue].flatMap(LumaNotchLayer.init(rawValue:)) ?? .automatic
    }

    func visibility(for action: LumaNotchPreviewAction, target: LumaFrameTarget, authoredFraction t: Double) -> SIMD2<Float> {
        guard phaseLayers[action.trackKey(target)] != nil else { return LumaNotchLayer.automatic.visibility }
        var previous = LumaNotchLayer.automatic.visibility
        var start = 0.0
        for phase in LumaPosePhase.allCases {
            let end = phase.authoredFraction(for: action)
            let next = layer(for: action, target: target, phase: phase).visibility
            if t <= end {
                // Keep each side of the edge stable through its phase. Move the
                // mask between layers in a short interval between the landmarks.
                let midway = (start + end) * 0.5
                let halfWidth = min((end - start) * 0.35, 0.10 / action.authoredDuration)
                return blend(previous, next, fraction: (t - midway + halfWidth) / (2 * halfWidth))
            }
            previous = next
            start = end
        }
        let recovery = min(0.12 / action.authoredDuration, 1 - start)
        return blend(previous, LumaNotchLayer.automatic.visibility, fraction: (t - (1 - recovery)) / recovery)
    }

    private func blend(_ from: SIMD2<Float>, _ to: SIMD2<Float>, fraction: Double) -> SIMD2<Float> {
        let t = Float(min(1, max(0, fraction)))
        return from + (to - from) * (t * t * (3 - 2 * t))
    }

    func resolved(for action: LumaNotchPreviewAction?) -> Self {
        guard let action, let fields = overrides[action.keyframeAction.rawValue] else { return self }
        var result = self
        for (name, value) in fields {
            if let field = LumaNotchTuning.Field(rawValue: name) { result[keyPath: field.keyPath] = value }
        }
        return result
    }

    func duration(for action: LumaNotchPreviewAction) -> Double {
        max(action.minimumPlaybackDuration, durations[action.keyframeAction.rawValue] ?? LumaExpressionTiming.defaultDuration)
    }

    func timing(for kind: LumaNotchGesture.Kind) -> LumaExpressionTiming {
        // Curious finishes tilting at 0.99s and holds until 2.33s. Its 3.8s source
        // can give up part of that still interval without speeding up either motion.
        .init(original: kind.duration, peak: kind.holdTime, duration: duration(for: kind.previewAction),
              holdStart: kind == .curious ? 0.99 : nil)
    }
}

nonisolated extension LumaNotchGesture.Kind {
    var previewAction: LumaNotchPreviewAction {
        switch self {
        case .kiss: .kiss
        case .wave: .wave
        case .laugh: .laugh
        case .angry: .angry
        case .curious: .curious
        case .sticker(let id): .sticker(id)
        }
    }
}
