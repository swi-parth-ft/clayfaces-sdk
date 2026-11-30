import Foundation
import Observation

@MainActor
@Observable
final class LumaNotchTuning {
    nonisolated struct Values: Equatable, Sendable {
        static let defaults = Values()
        var overrides: [String: [String: Double]] = [:]
        var phaseLayers: [String: [String: String]] = [:]
        var phaseExpressions: [String: [String: String]] = [:]
        var durations: [String: Double] = [:]
        var tracks: [String: [LumaPoseKeyframe]] = [:]
        // Cache conservative bounds when editing, never scan tracks on a playback frame.
        var keyframeExtent = SIMD4<Double>(0, 0, 0, 1)
        mutating func updateFrameExtent() {
            keyframeExtent = SIMD4(0, 0, 0, 1)
            for track in tracks.values {
                for key in track {
                    let t = key.transform
                    keyframeExtent = SIMD4(max(keyframeExtent.x, abs(t.x)), max(keyframeExtent.y, abs(t.y)),
                                           max(keyframeExtent.z, max(0, t.z)), max(keyframeExtent.w, t.scale))
                }
            }
        }
        var handPoses: [String: LumaHandTransform] = [:]

        subscript(_ pose: LumaNotchPreviewAction, _ side: LumaHandSide) -> LumaHandTransform {
            get { handPoses[pose.rawValue + "." + side.rawValue] ?? .init() }
            set { handPoses[pose.rawValue + "." + side.rawValue] = newValue == .init() ? nil : newValue }
        }

        var headScale = 1.0
        var headX = 0.0
        var headY = 0.0
        var headZ = 0.0
        var headPitch = 0.0
        var headYaw = 0.0
        var headRoll = 0.0
        var handsScale = 1.0
        var leftHandScale = 1.0
        var rightHandScale = 1.0
        var gripSpread = 1.0
        var fingerCurl = 1.0
        var gripTilt = 0.0
        var waveSwing = 1.0
        var gestureSpeed = 1.0
        var windowWidth = 380.0
        var windowHeight = 243.0
        var revealSpeed = 1.0
    }

    nonisolated enum Field: String, CaseIterable, Identifiable {
        case headScale, headX, headY, headZ, headPitch, headYaw, headRoll
        case handsScale, leftHandScale, rightHandScale
        case gripSpread, fingerCurl, gripTilt
        case waveSwing
        case gestureSpeed, windowWidth, windowHeight, revealSpeed

        enum Unit {
            case multiplier, points, degrees, fraction
        }

        var id: Self { self }

        var keyPath: WritableKeyPath<Values, Double> {
            switch self {
            case .headScale: \.headScale
            case .headX: \.headX
            case .headY: \.headY
            case .headZ: \.headZ
            case .headPitch: \.headPitch
            case .headYaw: \.headYaw
            case .headRoll: \.headRoll
            case .handsScale: \.handsScale
            case .leftHandScale: \.leftHandScale
            case .rightHandScale: \.rightHandScale
            case .gripSpread: \.gripSpread
            case .fingerCurl: \.fingerCurl
            case .gripTilt: \.gripTilt
            case .waveSwing: \.waveSwing
            case .gestureSpeed: \.gestureSpeed
            case .windowWidth: \.windowWidth
            case .windowHeight: \.windowHeight
            case .revealSpeed: \.revealSpeed
            }
        }

        var unit: Unit {
            switch self {
            case .headScale, .handsScale, .leftHandScale, .rightHandScale, .gripSpread,
                 .waveSwing, .gestureSpeed, .revealSpeed: .multiplier
            case .headPitch, .headYaw, .headRoll, .gripTilt: .degrees
            case .fingerCurl: .fraction
            default: .points
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .headScale, .handsScale, .leftHandScale, .rightHandScale: 0.5...2
            case .gripSpread: 0.5...1.5
            case .headPitch, .headYaw, .headRoll, .gripTilt: -45...45
            case .fingerCurl: 0...1
            case .waveSwing: 0...2
            case .gestureSpeed, .revealSpeed: 0.25...3
            case .windowWidth: 180...800
            case .windowHeight: 100...500
            default: -150...150
            }
        }

        var step: Double {
            switch self {
            case .windowWidth, .windowHeight: 1
            case .gestureSpeed, .revealSpeed: 0.05
            default:
                switch unit {
                case .points: 0.5
                case .degrees: 0.25
                case .fraction, .multiplier: 0.01
                }
            }
        }

        func clamped(_ value: Double) -> Double {
            min(max(value, range.lowerBound), range.upperBound)
        }
    }

    static let shared = LumaNotchTuning()
    private static let storageKey = "luma.notch.headAndHands.tuning"
    @ObservationIgnored private let storage: UserDefaults
    private(set) var values: Values
    var previewFraction = LumaNotchPreviewAction.grip.heldFraction

    init(storage: UserDefaults = ClayfacesStageDefaults.storage) {
        self.storage = storage
        var restored = Values.defaults
        let saved = storage.dictionary(forKey: Self.storageKey) ?? [:]
        for field in Field.allCases {
            if let value = saved[field.rawValue] as? Double, value.isFinite {
                restored[keyPath: field.keyPath] = field.clamped(value)
            }
        }
        if let data = saved["handPoses"] as? Data,
           let poses = try? JSONDecoder().decode([String: LumaHandTransform].self, from: data) {
            for pose in LumaNotchPreviewAction.allCases {
                for side in LumaHandSide.allCases {
                    guard var transform = poses[pose.rawValue + "." + side.rawValue] else { continue }
                    for axis in LumaHandTransform.Axis.allCases {
                        let v = transform[keyPath: axis.key]
                        transform[keyPath: axis.key] = v.isFinite ? min(axis.range.upperBound, max(axis.range.lowerBound, v)) : LumaHandTransform()[keyPath: axis.key]
                    }
                    restored[pose, side] = transform
                }
            }
        } else {
            func old(_ key: String) -> Double { (saved[key] as? Double).flatMap { $0.isFinite ? $0 : nil } ?? 0 }
            for side in LumaHandSide.allCases {
                restored[.grip, side] = .init(x: old(side.rawValue + "GripX"), y: old(side.rawValue + "GripY"))
            }
            for pose in [LumaNotchPreviewAction.wave, .kiss, .blow] {
                restored[pose, .left] = .init(x: old(pose.rawValue + "X"), y: old(pose.rawValue + "Y"), roll: old(pose.rawValue + "Tilt"))
            }
        }
        let overrides = saved["poseOverrides"] as? [String: [String: Double]] ?? [:]
        for (id, fields) in overrides {
            let valid = fields.compactMapValues { $0.isFinite ? $0 : nil }
            for (name, value) in valid {
                if let field = Field(rawValue: name) { restored.overrides[id, default: [:]][name] = field.clamped(value) }
            }
        }
        restored.phaseLayers = saved["phaseLayers"] as? [String: [String: String]] ?? [:]
        restored.phaseExpressions = saved["phaseExpressions"] as? [String: [String: String]] ?? [:]
        restored.durations = (saved["poseDurations"] as? [String: Double] ?? [:]).compactMapValues {
            $0.isFinite ? min(30, max(0.25, $0)) : nil
        }
        if let data = saved["poseKeyframes"] as? Data,
           let tracks = try? JSONDecoder().decode([String: [LumaPoseKeyframe]].self, from: data) {
            for action in LumaNotchPreviewAction.allCases where action != .grip {
                for key in LumaFrameTarget.allCases.flatMap({ [action.trackKey($0), action.trackKey($0) + "/hold", action.trackKey($0) + "/phases"] }) {
                    guard let track = tracks[key] else { continue }
                    var unique = [Int: LumaPoseKeyframe]()
                    for item in track where (0...LumaNotchPreviewAction.timelineTicks).contains(item.frame) {
                        var item = item
                        for axis in LumaHandTransform.Axis.allCases {
                            let v = item.transform[keyPath: axis.key]
                            item.transform[keyPath: axis.key] = v.isFinite ? min(axis.range.upperBound, max(axis.range.lowerBound, v)) : LumaHandTransform()[keyPath: axis.key]
                        }
                        unique[item.frame] = item
                    }
                    if !unique.isEmpty { restored.tracks[key] = unique.values.sorted { $0.frame < $1.frame } }
                }
            }
            restored.updateFrameExtent()
        }
        values = restored
    }

    subscript(field: Field) -> Double {
        get { values[keyPath: field.keyPath] }
        set {
            guard newValue.isFinite else { return }
            var next = values
            next[keyPath: field.keyPath] = field.clamped(newValue)
            update(next)
        }
    }

    func reset(_ fields: [Field]) {
        var next = values
        for field in fields {
            next[keyPath: field.keyPath] = Values.defaults[keyPath: field.keyPath]
        }
        update(next)
    }

    func set(_ axis: LumaHandTransform.Axis, to value: Double, pose: LumaNotchPreviewAction, side: LumaHandSide) {
        guard value.isFinite else { return }
        var next = values
        next[pose, side][keyPath: axis.key] = min(axis.range.upperBound, max(axis.range.lowerBound, value))
        update(next)
    }

    func reset(pose: LumaNotchPreviewAction, side: LumaHandSide) {
        var next = values
        next[pose, side] = .init()
        update(next)
    }

    func setDuration(_ seconds: Double?, for action: LumaNotchPreviewAction) {
        var next = values
        if let seconds, !seconds.isFinite { return }
        next.durations[action.keyframeAction.rawValue] = seconds.map { min(30, max(action.minimumPlaybackDuration, $0)) }
        update(next)
    }

    func resetDurations() {
        var next = values
        next.durations.removeAll()
        update(next)
    }

    func set(_ field: Field, value: Double?, for action: LumaNotchPreviewAction) {
        if let value, !value.isFinite { return }
        var next = values
        let id = action.keyframeAction.rawValue
        next.overrides[id, default: [:]][field.rawValue] = value.map(field.clamped)
        if next.overrides[id]?.isEmpty == true { next.overrides[id] = nil }
        update(next)
    }

    func setLayer(_ layer: LumaNotchLayer, for action: LumaNotchPreviewAction, phase: LumaPosePhase, target: LumaFrameTarget) {
        var next = values
        let key = action.trackKey(target)
        next.phaseLayers[key, default: [:]][phase.rawValue] = layer == .automatic ? nil : layer.rawValue
        if next.phaseLayers[key]?.isEmpty == true { next.phaseLayers[key] = nil }
        update(next)
    }

    func setExpression(_ name: String?, for action: LumaNotchPreviewAction, phase: LumaPosePhase) {
        guard phase != .during, action != .grip else { return }
        var next = values
        let id = action.keyframeAction.rawValue
        next.phaseExpressions[id, default: [:]][phase.rawValue] = name
        if next.phaseExpressions[id]?.isEmpty == true { next.phaseExpressions[id] = nil }
        update(next)
    }

    func setTransform(_ transform: LumaHandTransform, for action: LumaNotchPreviewAction, phase: LumaPosePhase, target: LumaFrameTarget) {
        let key = action.trackKey(target) + "/phases"
        var next = values
        // Seed the three landmarks from existing motion. The original track can
        // be restored even after a phase has been edited and the app relaunched.
        next.tracks[key] = LumaPosePhase.allCases.map { landmark in
            let tick = Int((landmark.authoredFraction(for: action) * Double(LumaNotchPreviewAction.timelineTicks)).rounded())
            let previous = values.tracks[key]?.first { $0.frame == tick }?.transform
            let fraction = landmark.previewFraction(for: action, values: values)
            let value = landmark == phase ? transform : previous ?? values.originalTransform(for: action, target: target, fraction: fraction)
            return LumaPoseKeyframe(frame: tick, transform: value)
        }
        next.updateFrameExtent()
        update(next)
    }

    func restoreMovement(for action: LumaNotchPreviewAction, target: LumaFrameTarget) {
        var next = values
        next.tracks[action.trackKey(target) + "/phases"] = nil
        next.updateFrameExtent()
        update(next)
    }

    func resetAll() {
        update(.defaults)
    }

    private func update(_ next: Values) {
        guard next != values else { return }
        values = next
        if next == .defaults {
            storage.removeObject(forKey: Self.storageKey)
        } else {
            var saved: [String: Any] = Dictionary(uniqueKeysWithValues: Field.allCases.map { ($0.rawValue, next[keyPath: $0.keyPath]) })
            saved["phaseLayers"] = next.phaseLayers
            saved["phaseExpressions"] = next.phaseExpressions
            saved["poseDurations"] = next.durations
            saved["poseOverrides"] = next.overrides
            if !next.tracks.isEmpty { saved["poseKeyframes"] = try? JSONEncoder().encode(next.tracks) }
            saved["handPoses"] = try? JSONEncoder().encode(next.handPoses)
            storage.set(saved, forKey: Self.storageKey)
        }
    }
}
