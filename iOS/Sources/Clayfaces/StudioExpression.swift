import SwiftUI
import simd

/// Authored Blender controls and their interoperable ARKit/UsdSkel names.
nonisolated enum StudioExpression {
    static let presets: [(String, [String: Float])] = [
        ("Neutral", [:]), ("Smile", ["Smile left":0.9, "Smile right":0.9]),
        ("Wink", LumaStickerFaceCatalog.pose(for: "winking_face")?.weights ?? [:]),
        ("Wink with tongue", LumaStickerFaceCatalog.pose(for: "winking_face_with_stuck_out_tongue")?.weights ?? [:]),
        ("Blink", ["Blink left":1, "Blink right":1]), ("Kiss", ["Pucker":1]),
        ("Surprise", ["Jaw open":0.8, "Inner brows up":0.75, "eyeWideLeft":0.4, "eyeWideRight":0.4]),
        ("Tongue out", ["Jaw open":0.9, "Tongue out":1]),
        ("Grin", ["Jaw open":0.48, "Smile left":0.95, "Smile right":0.95]),
        ("Frown", ["mouthFrownLeft":0.8, "mouthFrownRight":0.8, "Inner brows up":0.4]),
        ("Puff cheeks", ["cheekPuff":1]), ("Look left", ["eyeLookOutLeft":0.9, "eyeLookInRight":0.9])
    ]
    static let phasePresets = presets + [
        ("Sad", LumaStickerFaceCatalog.pose(for: "crying_face")?.weights ??
            ["Inner brows up": 0.9, "mouthFrownLeft": 0.55, "mouthFrownRight": 0.6, "mouthShrugLower": 0.45]),
        ("Angry", LumaStickerFaceCatalog.pose(for: "pouting_face")?.weights ?? ["Left brow down": 0.8, "Right brow down": 0.8]),
        ("Curious", LumaStickerFaceCatalog.pose(for: "thinking_face")?.weights ?? ["Left brow up": 0.7])
    ]

    static func phaseWeights(over base: [String: Float], choices: [String: String]?, action: LumaNotchPreviewAction,
                             authoredFraction: Double, motion: LumaNotchMotion) -> [String: Float] {
        guard let choices else { return base }
        for phase in [LumaPosePhase.before, .after] {
            guard let name = choices[phase.rawValue] else { continue }
            let amount = phase.strength(at: authoredFraction, action: action)
            guard amount > 0, let preset = phasePresets.first(where: { $0.0 == name }) else { continue }
            // An explicitly neutral mouth still lets the gaze and blinks move.
            let target = name == "Neutral" ? motion.weights(over: ["Jaw open": 0]) : motion.weights(over: preset.1, animatePreset: true)
            var weights = base.mapValues { $0 * (1 - amount) }
            for (channel, value) in target { weights[channel, default: 0] += amount * value }
            return weights
        }
        return base
    }

    static func weights(for name: String) -> [String: Float] {
        presets.first { $0.0 == name }?.1 ?? [:]
    }
    static func label(_ key: String) -> String {
        let raw = key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }
}

struct StudioFacialControls: View {
    let channels: [String]
    @Binding var weights: [String: Float]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                ForEach(channels.sorted(by: { StudioExpression.label($0) < StudioExpression.label($1) }), id: \.self) { key in
                    HStack {
                        Text(StudioExpression.label(key)).frame(width: 145, alignment: .leading)
                        Slider(value: Binding(get: { weights[key,default: 0] }, set: { weights[key] = $0 }), in: 0...1)
                            .accessibilityLabel(StudioExpression.label(key))
                    }
                }
            }.padding()
        }
        #if os(macOS)
        .frame(width: 360, height: 400)
        #endif
    }
}

enum StudioTrackball {
    static let forward = simd_quatf(angle: 0, axis: SIMD3(0,1,0))
    static func vector(_ p: CGPoint, size: CGSize) -> SIMD3<Float> {
        let radius = max(1, min(size.width, size.height) * 0.47)
        let x = Float((p.x-size.width/2)/radius), y = Float((size.height/2-p.y)/radius)
        let r = x*x+y*y
        return simd_normalize(SIMD3(x, y, r <= 0.5 ? sqrt(1-r) : 0.5/sqrt(r)))
    }
}

struct StudioExpressionPreview: View {
    let gpu: StudioGPU
    let surface: StudioSurface
    let orientation: simd_quatf
    let zoom: Double
    let target: [String: Float]
    let manual: Bool
    var onFirstFrame: (@MainActor @Sendable () -> Void)?
    @State private var shown: [String: Float] = [:]
    var body: some View {
        StudioMeshView(gpu: gpu, surface: surface, orientation: orientation, zoom: zoom, weights: manual ? target : shown, onFirstFrame: onFirstFrame)
            .task(id: target) {
                let from = shown
                if manual || from == target { shown = target; return }
                let start = ContinuousClock.now
                let keys = Set(from.keys).union(target.keys)
                while !Task.isCancelled {
                    let elapsed = start.duration(to: .now).components
                    let t = min(1, Float(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / 0.19)
                    let mix = t*t*(3-2*t)
                    shown = Dictionary(uniqueKeysWithValues: keys.map {
                        ($0, from[$0,default:0] * (1-mix) + target[$0,default:0] * mix)
                    })
                    if t >= 1 { shown = target; return }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
    }
}
