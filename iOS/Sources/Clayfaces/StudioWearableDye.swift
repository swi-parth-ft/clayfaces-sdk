import Foundation
import simd

/// Evaluates the authored material transfer on baked lighting samples.
nonisolated enum StudioWearableDye {
    struct Setting: Equatable, Sendable {
        let color: Int
        let shade: Double

        static let defaultHair = Setting(color: 4, shade: 0)
        static let defaultHat = Setting(color: 2, shade: 0)
    }

    struct Highlight: Sendable {
        let pigment: Setting
        let technique: Int
    }

    struct Hat: Sendable {
        let main: Setting
        let second: Setting?
        let third: Setting?

        static let neutral = Hat(main: .defaultHat, second: nil, third: nil)

        var slots: [Setting] { [main, second ?? main, third ?? main] }
        var isNeutral: Bool { slots.allSatisfy { $0 == .defaultHat } }
    }

    private struct HairPalette {
        let pigment, shadow, reflection: SIMD3<Float>
        let desaturation: Float

        init(_ color: Int, shade: Double, pigments: Data, finishes: Data) {
            pigment = StudioWearableDye.rgb(StudioWearableDye.sample(pigments, row: color, shade: shade))
            shadow = StudioWearableDye.rgb(StudioWearableDye.sample(finishes, row: color + 15, shade: shade))
            let spec = StudioWearableDye.sample(finishes, row: color + 30, shade: shade)
            reflection = StudioWearableDye.rgb(spec)
            desaturation = spec.w
        }
    }

    private struct HatPalette {
        let pigment, diffuse, sheen: SIMD3<Float>

        init(_ color: Int, shade: Double, data: Data) {
            pigment = StudioWearableDye.rgb(StudioWearableDye.sample(data, row: color, shade: shade))
            diffuse = StudioWearableDye.rgb(StudioWearableDye.sample(data, row: color + 13, shade: shade))
            sheen = StudioWearableDye.rgb(StudioWearableDye.sample(data, row: color + 26, shade: shade))
        }
    }

    static func hair(_ colors: inout Data, coefficients: Data, setting: Setting, colorIndex: Int,
                     accent: Setting?, accentIndex: Int?, technique: Int, masks: Data?,
                     pigments: Data, finishes: Data) -> Bool {
        guard (0..<15).contains(colorIndex), pigments.count == 65 * 45 * 16,
              finishes.count == pigments.count else { return false }
        let prior = HairPalette(2, shade: 0, pigments: pigments, finishes: finishes)
        let chosen = HairPalette(colorIndex, shade: setting.shade, pigments: pigments, finishes: finishes)
        let highlight = accent.flatMap { accent in
            accentIndex.map { HairPalette($0, shade: accent.shade, pigments: pigments, finishes: finishes) }
        }
        if highlight != nil {
            guard let masks, masks.count * 16 == colors.count * 3, (0..<3).contains(technique) else { return false }
        }
        return recolor(&colors, coefficients: coefficients) { index, signal, _ in
            guard signal.x >= -1.01 else { return .zero }
            let base = hairTerms(chosen, ao: chosen.shadow, signal)
            let old = hairTerms(prior, ao: prior.shadow, signal).color
            guard let target = highlight, let masks else { return base.color - old }
            let weight = Float(masks[index * 3 + technique]) / 255
            if weight == 0 { return base.color - old }
            let accent = hairTerms(target, ao: chosen.shadow, signal)
            return HairTerms(diffuse: blend(base.diffuse, accent.diffuse, weight),
                             reflection: blend(base.reflection, accent.reflection, weight),
                             intensity: mix(base.intensity, accent.intensity, weight)).color - old
        }
    }

    static func hat(_ colors: inout Data, coefficients: Data?, regions: Data, settings: [Setting],
                    colorIndices: [Int], palette: Data) -> Bool? {
        guard colorIndices.count == 3, settings.count == 3, colorIndices.allSatisfy((0..<13).contains),
              palette.count >= 65 * 39 * 16, regions.count * 16 == colors.count else { return nil }
        let prior = HatPalette(0, shade: 0, data: palette)
        let chosen = zip(colorIndices, settings).map { HatPalette($0, shade: $1.shade, data: palette) }
        var needsRefinement = false
        let success = recolor(&colors, coefficients: coefficients) { index, terms, pixel in
            let region = Int(regions[index]) - 2
            if terms.w == 2 {
                let woven = blend(blend(chosen[0].pigment, chosen[2].pigment, terms.z), chosen[1].pigment, terms.y)
                return (woven - prior.pigment) * terms.x
            }
            guard (0..<3).contains(region), settings[region] != .defaultHat else { return .zero }
            let dye = chosen[region]
            let pigment = dye.pigment - prior.pigment
            if terms.w == 3 {
                needsRefinement = true
                let brightness = simd_dot(pixel, SIMD3(0.213, 0.715, 0.072))
                let transfer = 0.08 + 0.64 * clamp(brightness)
                return (dye.diffuse - prior.diffuse) * transfer
            }
            let satin = (pigment + dye.diffuse - prior.diffuse) * 0.5
            let sheen = dye.sheen - prior.sheen
            return (terms.z == 1 ? satin : pigment) * terms.x + sheen * terms.y
        }
        return success ? needsRefinement : nil
    }

    static func scalp(_ colors: inout Data, skin: Data, coefficients: Data?, setting: Setting,
                      colorIndex: Int, pigments: Data) -> Bool? {
        guard (0..<15).contains(colorIndex), pigments.count == 65 * 45 * 16,
              skin.count == colors.count, colors.count.isMultiple(of: 16) else { return nil }
        let prior = rgb(sample(pigments, row: 2, shade: 0))
        let chosen = rgb(sample(pigments, row: colorIndex, shade: setting.shade))
        if let coefficients, coefficients.count * 4 == colors.count {
            let pigment = chosen - prior
            let value = max(chosen.x, max(chosen.y, chosen.z)) - max(prior.x, max(prior.y, prior.z))
            let light = pigment * SIMD3(0.756, 1.054, 0.659)
            let coverage = pigment * SIMD3(0.147, -0.147, 0.089) + value * SIMD3(0.016, 0.100, 0.138)
            colors.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                coefficients.withUnsafeBytes { (response: UnsafeRawBufferPointer) in
                    let pixels = buffer.bindMemory(to: SIMD4<Float>.self)
                    let data = response.bindMemory(to: UInt16.self)
                    for i in pixels.indices {
                        let adjustment = light * half(data[i * 2]) + coverage * half(data[i * 2 + 1])
                        pixels[i] = SIMD4(simd_max(.zero, rgb(pixels[i]) + adjustment), pixels[i].w)
                    }
                }
            }
            return false
        }
        let luma = SIMD3<Float>(0.213, 0.715, 0.072)
        colors.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            skin.withUnsafeBytes { (original: UnsafeRawBufferPointer) in
                let colors = buffer.bindMemory(to: SIMD4<Float>.self)
                let skin = original.bindMemory(to: SIMD4<Float>.self)
                for i in colors.indices {
                    let unpainted = simd_dot(rgb(skin[i]), luma)
                    let dyed = simd_dot(rgb(colors[i]), luma)
                    let coverage = clamp((unpainted - dyed - 0.035) / max(0.2, unpainted - 0.04))
                    let adjustment = (chosen - prior) * (0.65 * coverage)
                    colors[i] = SIMD4(simd_max(.zero, rgb(colors[i]) + adjustment), colors[i].w)
                }
            }
        }
        return true
    }

    static func half(_ bits: UInt16) -> Float {
        let bits = UInt16(littleEndian: bits)
        #if arch(x86_64)
        let exponent = Int((bits >> 10) & 31)
        let fraction = Float(bits & 1023) / 1024
        let magnitude = exponent == 0 ? fraction / 16384 : ldexpf(1 + fraction, Int32(exponent - 15))
        return bits & 0x8000 == 0 ? magnitude : -magnitude
        #else
        return Float(Float16(bitPattern: bits))
        #endif
    }

    private static func rgb(_ pixel: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3(pixel.x, pixel.y, pixel.z)
    }

    private static func clamp(_ value: Float) -> Float {
        min(1, max(0, value))
    }

    private static func mix(_ a: Float, _ b: Float, _ fraction: Float) -> Float {
        a + (b - a) * clamp(fraction)
    }

    private static func blend(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ fraction: Float) -> SIMD3<Float> {
        a + (b - a) * clamp(fraction)
    }

    private static func sample(_ palette: Data, row: Int, shade: Double) -> SIMD4<Float> {
        let x = Float((min(1, max(-1, shade)) + 1) * 32)
        let low = Int(x), high = min(64, low + 1)
        return palette.withUnsafeBytes { bytes in
            let start = bytes.loadUnaligned(fromByteOffset: (65 * row + low) * 16, as: SIMD4<Float>.self)
            let end = bytes.loadUnaligned(fromByteOffset: (65 * row + high) * 16, as: SIMD4<Float>.self)
            return start + (end - start) * (x - Float(low))
        }
    }

    private static func shifted(_ color: SIMD3<Float>, hue: Float, saturation: Float, value: Float) -> SIMD3<Float> {
        let maximum = max(color.x, max(color.y, color.z))
        let minimum = min(color.x, min(color.y, color.z))
        let delta = maximum - minimum
        var h: Float = 0
        if delta != 0 {
            if maximum == color.x { h = (color.y - color.z) / delta }
            else if maximum == color.y { h = 2 + (color.z - color.x) / delta }
            else { h = 4 + (color.x - color.y) / delta }
        }
        h = h / 6 + hue
        h -= floor(h)
        let s = maximum == 0 ? 0 : delta * saturation / maximum
        let v = maximum * value
        let sector = h * 6
        let i = Int(sector)
        let f = sector - Float(i)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        switch i {
        case 0: return SIMD3(v, t, p)
        case 1: return SIMD3(q, v, p)
        case 2: return SIMD3(p, v, t)
        case 3: return SIMD3(p, q, v)
        case 4: return SIMD3(t, p, v)
        default: return SIMD3(v, p, q)
        }
    }

    private struct HairTerms {
        let diffuse, reflection: SIMD3<Float>
        let intensity: Float
        var color: SIMD3<Float> { (diffuse + reflection * intensity) * 0.871 }
    }

    private static func hairTerms(_ color: HairPalette, ao: SIMD3<Float>, _ signal: SIMD4<Float>) -> HairTerms {
        let luminance = SIMD3<Float>(0.213, 0.715, 0.072)
        let sunny = clamp(signal.x + 1)
        let pigmentLuma = simd_dot(color.pigment, luminance)
        let saturation = mix(0.95 * color.shadow.y, color.shadow.y + pigmentLuma * 0.1, sunny)
        let shadow = shifted(color.pigment, hue: color.shadow.x, saturation: saturation,
                             value: sunny * color.shadow.z + 0.109)
        let light = blend(shadow, color.pigment, signal.y)
        let aoSaturation = mix(0.95 * ao.y, ao.y + pigmentLuma * 0.1, sunny)
        let crease = shifted(light, hue: 0, saturation: aoSaturation, value: 0.66)
        let diffuse = blend(light, crease, 0.33 * (1 - signal.z))
        let intensity = color.reflection.z * signal.w
        let sheen = shifted(diffuse, hue: color.reflection.x, saturation: color.reflection.y, value: 1)
        let pale = shifted(sheen, hue: 0, saturation: (1 - simd_dot(diffuse, luminance)) * color.desaturation,
                           value: 1)
        let reflection = blend(sheen, pale, max(0, intensity).squareRoot())
        return HairTerms(diffuse: diffuse, reflection: reflection, intensity: intensity)
    }

    private static func recolor(_ colors: inout Data, coefficients: Data?,
                                delta: (Int, SIMD4<Float>, SIMD3<Float>) -> SIMD3<Float>) -> Bool {
        guard colors.count.isMultiple(of: 16) else { return false }
        if let coefficients, coefficients.count * 2 != colors.count { return false }
        colors.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            (coefficients ?? Data()).withUnsafeBytes { (samples: UnsafeRawBufferPointer) in
                let pixels = bytes.bindMemory(to: SIMD4<Float>.self)
                let samples = samples.bindMemory(to: UInt16.self)
                for i in pixels.indices {
                    let j = i * 4
                    let signal = samples.isEmpty ? SIMD4<Float>(0, 0, 0, 3)
                        : SIMD4(half(samples[j]), half(samples[j + 1]), half(samples[j + 2]), half(samples[j + 3]))
                    let color = pixels[i]
                    pixels[i] = SIMD4(simd_max(.zero, rgb(color) + delta(i, signal, rgb(color))), color.w)
                }
            }
        }
        return true
    }
}
