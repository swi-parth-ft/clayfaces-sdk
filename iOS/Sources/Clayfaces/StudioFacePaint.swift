import Foundation
import simd

nonisolated enum StudioFacePaint {
    // Follow the compositing order of the authored face materials.
    private static let layers = ["Skin details/Freckles", "Skin details/Cheeks", "Skin details/Beauty spots",
                         "Eyebrows/Shape", "Eyebrows/Color", "Eye makeup/Eyeliner style",
                         "Eye makeup/Eyeshadow style", "Forehead marks/Style", "Mouth/Color"]
    private static let colorControls = [
        "Skin details/Cheeks": "Skin details/Cheek color",
        "Eyebrows/Shape": "Eyebrows/Color",
        "Eye makeup/Eyeliner style": "Eye makeup/Eyeliner color",
        "Eye makeup/Eyeshadow style": "Eye makeup/Eyeshadow color",
        "Forehead marks/Style": "Forehead marks/Color",
        "Mouth/Color": "Mouth/Color"
    ]
    private static let shades = ["Skin details/Cheek shade", "Eyebrows/Shade", "Eye makeup/Eyeliner shade",
                                 "Eye makeup/Eyeshadow shade", "Forehead marks/Shade", "Mouth/Shade"]
    static let fields = Set(layers).union(colorControls.values).union(shades)

    private struct Pigment: Decodable {
        let style, shade: String
        let initial, defaultStyle: Int
        let defaultShade: Double
        let factors: [String: [Float]]
        let masks: [String: StudioPackedBlock]

        func coefficient(_ swatch: Int, at level: Double) -> SIMD3<Float>? {
            guard let ramp = factors[String(swatch)], ramp.count == 9, level.isFinite else { return nil }
            let t = Float(max(-1, min(1, level)) + 1)
            let segment = min(1, Int(t))
            let offset = segment * 3
            let a = SIMD3(ramp[offset], ramp[offset + 1], ramp[offset + 2])
            let b = SIMD3(ramp[offset + 3], ramp[offset + 4], ramp[offset + 5])
            return a + (b - a) * (t - Float(segment))
        }
    }
    private static let pigments: [String: Pigment]? = {
        guard let file = Bundle.module.url(forResource: "LumaCosmetics", withExtension: "lumapack"),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode([String: Pigment].self, from: data)
    }()

    private static let library: [String: StudioPackedBlock]? = {
        guard let file = Bundle.module.url(forResource: "LumaFacePaint", withExtension: "lumapack"),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode([String: StudioPackedBlock].self, from: data)
    }()

    static func applying(_ choices: [String: Double], to mesh: StudioSurface, device: StudioGPU) throws -> StudioSurface? {
        guard !choices.isEmpty else { return mesh }
        guard let library else { return nil }
        var patches: [(data: Data, tint: SIMD3<Float>?)] = []
        for key in layers where key != "Eyebrows/Color" {
            if let raw = choices[key] {
                guard let value = Int(exactly: raw), let block = library["\(key)-\(value)"] else { return nil }
                let data = try block.unpack()
                guard data.count.isMultiple(of: 20) else { throw StudioRenderError.ended }
                patches.append((data, nil))
            }
            guard let colorKey = colorControls[key], let pigment = pigments?[colorKey] else { continue }
            let baseIsSwatch = pigment.style.isEmpty
            guard choices[pigment.shade] != nil || (!baseIsSwatch && choices[colorKey] != nil) else { continue }
            let swatch = choices[colorKey].flatMap(Int.init(exactly:)) ?? pigment.initial
            let style = choices[pigment.style].flatMap(Int.init(exactly:)) ?? pigment.defaultStyle
            guard let mask = pigment.masks[String(style)],
                  let target = pigment.coefficient(swatch, at: choices[pigment.shade] ?? pigment.defaultShade),
                  let base = pigment.coefficient(baseIsSwatch ? swatch : pigment.initial, at: pigment.defaultShade) else { return nil }
            let data = try mask.unpack()
            guard data.count.isMultiple(of: 16) else { throw StudioRenderError.ended }
            patches.append((data, target - base))
        }
        guard patches.contains(where: { !$0.data.isEmpty }) else { return mesh }
        return try mesh.recolored(vertexCount: mesh.vertexCount, renderer: device, keepFaceDetail: false) { colors in
            for (data, tint) in patches {
                let size = tint == nil ? 20 : 16
                data.withUnsafeBytes { bytes in
                    for start in stride(from: 0, to: data.count, by: size) {
                        let index = Int(bytes.loadUnaligned(fromByteOffset: start, as: UInt32.self))
                        guard index < colors.count else { continue }
                        if let tint {
                            let delta = SIMD3<Float>(bytes.loadUnaligned(fromByteOffset: start + 4, as: Float.self),
                                                     bytes.loadUnaligned(fromByteOffset: start + 8, as: Float.self),
                                                     bytes.loadUnaligned(fromByteOffset: start + 12, as: Float.self))
                            let pixel = colors[index]
                            colors[index] = SIMD4(simd_max(.zero, SIMD3(pixel.x, pixel.y, pixel.z) + tint * delta), pixel.w)
                            continue
                        }
                        let gain = bytes.loadUnaligned(fromByteOffset: start + 4, as: Float.self)
                        let old = colors[index]
                        let bias = SIMD3<Float>(
                            bytes.loadUnaligned(fromByteOffset: start + 8, as: Float.self),
                            bytes.loadUnaligned(fromByteOffset: start + 12, as: Float.self),
                            bytes.loadUnaligned(fromByteOffset: start + 16, as: Float.self))
                        colors[index] = SIMD4(simd_max(.zero, gain * SIMD3(old.x, old.y, old.z) + bias), old.w)
                    }
                }
            }
        }
    }
}
