import Foundation
import simd

/// Reuses palette samples and the compiled accessory material boundaries while Blender finishes the exact lighting.
nonisolated enum StudioAccessoryPigments {
    private struct Channel {
        let color, shade: String
        let neutral: Int

        init(_ color: String, _ shade: String, neutral: Int = 2) {
            self.color = color
            self.shade = shade
            self.neutral = neutral
        }
    }

    private static let frame = Channel("Eyewear/Frame color", "Eyewear/Frame shade", neutral: 3)
    private static let lens = Channel("Eyewear/Lens color", "Eyewear/Lens shade")
    private static let facialBase = Channel("Facial hair/Base color", "Facial hair/Base shade", neutral: 4)
    private static let facialHighlight = Channel("Facial hair/Highlight color", "Facial hair/Highlight shade", neutral: 4)
    private static let eyewearMode = "Eyewear/Color mode"
    private static let facialHairMode = "Facial hair/Color mode"
    private static let highlightStyle = "Facial hair/Highlight style"
    private static let pieces: [String: Channel] = [
        "Eyewear/Style": frame,
        "Eyewear/Patch": Channel("Eyewear/Patch color", "Eyewear/Patch shade"),
        "Headwear/Facewear": Channel("Headwear/Facewear color", "Headwear/Facewear shade"),
        "Brow piercings/Style": Channel("Brow piercings/Finish", "Brow piercings/Shade"),
        "Nose piercings/Style": Channel("Nose piercings/Finish", "Nose piercings/Shade"),
        "Mouth piercings/Style": Channel("Mouth piercings/Finish", "Mouth piercings/Shade"),
        "Tongue piercings/Style": Channel("Tongue piercings/Finish", "Tongue piercings/Shade"),
        "Earrings/Left style": Channel("Earrings/Left finish", "Earrings/Left shade"),
        "Earrings/Right style": Channel("Earrings/Right finish", "Earrings/Right shade"),
        "Audio accessories/Left style": Channel("Audio accessories/Left color", "Audio accessories/Left shade"),
        "Audio accessories/Right style": Channel("Audio accessories/Right color", "Audio accessories/Right shade"),
        "Facial hair/Style": facialBase,
    ]

    static let fields = Set((Array(pieces.values) + [lens, facialHighlight]).flatMap { [$0.color, $0.shade] })
        .union([eyewearMode, facialHairMode, highlightStyle])

    private struct Library: Decodable {
        let regions: [String: StudioPackedBlock]
        let swatches: [String: [Data]]
    }

    private static let library: Library? = Bundle.module.url(forResource: "LumaAccessoryPigments", withExtension: "lumapack")
        .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        .flatMap { try? PropertyListDecoder().decode(Library.self, from: $0) }

    private struct Changes {
        let neutral, selected: SIMD4<Float>
        var difference: SIMD3<Float> { StudioAccessoryPigments.rgb(selected - neutral) }
        var isNeutral: Bool { neutral == selected }
    }

    static func lensVertices(for value: Int, beginningAt first: UInt32, count: Int) -> Data? {
        let key = "Eyewear/Style-\(value)"
        guard let region = library?.regions[key], let codes = try? region.unpack(), codes.count == count * 3 else {
            return nil
        }
        let vertices = (0..<count).compactMap { codes[$0 * 3] == 2 ? first + UInt32($0) : nil }
        return vertices.isEmpty ? nil : vertices.withUnsafeBytes { Data($0) }
    }

    static func applying(_ pigments: [String: Double], to colors: Data, style: String, value: Int,
                         styles: [String: Double]) -> Data {
        guard !pigments.isEmpty, colors.count.isMultiple(of: 16),
              let library, let channel = pieces[linkedStyle(style, styles: styles)],
              let data = library.regions["\(style)-\(value)"], let codes = try? data.unpack(),
              codes.count == colors.count / 16 * 3,
              let primary = changes(channel, pigments, library: library) else { return colors }
        let lensChange = style == "Eyewear/Style" && pigments[eyewearMode] == 3
            ? changes(lens, pigments, library: library) : nil
        let highlight = style == "Facial hair/Style" && pigments[facialHairMode] == 3
            ? changes(facialHighlight, pigments, library: library) : nil
        let regionComponent = pigments[highlightStyle] == 3 ? 2 : 1
        let frameTransparency = style == "Eyewear/Style"
            ? sample("Eyewear/Frame alpha", setting: setting(frame, pigments), library: library)?.w ?? 0 : 0
        let lensSheen = lensChange == nil ? nil
            : sample("Eyewear/Lens reflection", setting: setting(lens, pigments), library: library)
        guard !primary.isNeutral || lensChange?.isNeutral == false || highlight?.isNeutral == false else {
            return colors
        }

        var output = colors
        output.withUnsafeMutableBytes { target in
            codes.withUnsafeBytes { regions in
                for vertex in 0..<(target.count / 16) {
                    let code = regions[vertex * 3]
                    guard code != 0 else { continue }
                    let offset = vertex * 16
                    let old = target.loadUnaligned(fromByteOffset: offset, as: SIMD4<Float>.self)
                    guard old.w > 0 else { continue }
                    let new: SIMD4<Float>
                    if code == 2 {
                        guard let lensChange, !lensChange.isNeutral else { continue }
                        let darkness = min(0.999, max(0, lensChange.selected.w))
                        let opacity = max(old.w, darkness)
                        let share = darkness / max(opacity, 0.001)
                        let reflection = lensSheen.map(rgb) ?? rgb(old)
                        let glare = rgb(old) * 0.7 + reflection * 0.3
                        new = SIMD4(glare + (rgb(lensChange.selected) - glare) * share, opacity)
                    } else {
                        guard !primary.isNeutral || highlight?.isNeutral == false else { continue }
                        let mask = highlight == nil ? 0 : Float(regions[vertex * 3 + regionComponent]) / 255
                        let alternate = highlight?.difference ?? primary.difference
                        let difference = primary.difference + (alternate - primary.difference) * mask
                        let luma = SIMD3<Float>(0.213, 0.715, 0.072)
                        let reference = max(0.018, simd_dot(rgb(primary.neutral), luma))
                        let light = min(1.25, max(0, simd_dot(rgb(old), luma) / reference))
                        let result = simd_max(.zero, rgb(old) + light * difference)
                        new = SIMD4(result, old.w * (1 - 0.35 * frameTransparency))
                    }
                    target.storeBytes(of: new, toByteOffset: offset, as: SIMD4<Float>.self)
                }
            }
        }
        return output
    }

    private static func linkedStyle(_ style: String, styles: [String: Double]) -> String {
        for group in ["Earrings", "Audio accessories"] where style == "\(group)/Right style" {
            if styles["\(group)/Match ears", default: 1] != 0 { return "\(group)/Left style" }
        }
        return style
    }

    private static func setting(_ channel: Channel, _ pigments: [String: Double]) -> (Int, Double) {
        let ordinal = pigments[channel.color].flatMap(Int.init(exactly:)) ?? channel.neutral
        let shade = pigments[channel.shade] ?? 0
        return (ordinal, shade.isFinite ? min(1, max(-1, shade)) : 0)
    }

    private static func changes(_ channel: Channel, _ pigments: [String: Double], library: Library) -> Changes? {
        guard let neutral = sample(channel.color, setting: (channel.neutral, 0), library: library),
              let selected = sample(channel.color, setting: setting(channel, pigments), library: library) else { return nil }
        return Changes(neutral: neutral, selected: selected)
    }

    private static func sample(_ field: String, setting: (Int, Double), library: Library) -> SIMD4<Float>? {
        let (ordinal, shade) = setting
        guard let rows = library.swatches[field], rows.indices.contains(ordinal - 2) else { return nil }
        let row = rows[ordinal - 2]
        guard row.count >= 16, row.count.isMultiple(of: 16) else { return nil }
        let count = row.count / 16
        let position = Float((shade + 1) / 2 * Double(count - 1))
        let low = Int(position)
        let high = min(count - 1, low + 1)
        return row.withUnsafeBytes { bytes in
            let a = bytes.loadUnaligned(fromByteOffset: low * 16, as: SIMD4<Float>.self)
            let b = bytes.loadUnaligned(fromByteOffset: high * 16, as: SIMD4<Float>.self)
            return a + (b - a) * (position - Float(low))
        }
    }

    private static func rgb(_ color: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3(color.x, color.y, color.z)
    }
}
