import Foundation
import Metal
import simd

nonisolated struct StudioBasicSkin: Sendable {
    private struct PigmentSources: Decodable {
        let pigmentSources: Data?
    }

    static let bundled: Self? = {
        guard let url = Bundle.module.url(forResource: "LumaBasicSkin", withExtension: "lumacolors"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let sources = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh").flatMap {
            try? PropertyListDecoder().decode(PigmentSources.self, from: Data(contentsOf: $0, options: .mappedIfSafe))
        }
        return Self(data, pigmentSources: sources?.pigmentSources)
    }()

    let vertexCount: Int
    private let data: Data
    private let vertices: [Int]
    private let toneCount: Int
    private let shadeCount: Int
    private let dataStart: Int
    private let referenceSamples: [Int]

    init?(_ data: Data, pigmentSources: Data? = nil) {
        let headerSize = 24
        guard data.count >= headerSize, data.starts(with: "LUMASKIN".utf8) else { return nil }
        let fields: (Int, Int, Int, Int) = data.withUnsafeBytes { bytes in
            func value(_ offset: Int) -> Int {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            return (value(8), value(12), value(16), value(20))
        }
        let (vertexCount, sampleCount, tones, shades) = fields
        guard vertexCount > 0, vertexCount < 1_000_000,
              sampleCount > 0, sampleCount <= vertexCount,
              (1...100).contains(tones), (2...100).contains(shades) else { return nil }
        let dataStart = headerSize + sampleCount * 4
        guard data.count == dataStart + tones * shades * sampleCount * 3 * 2 else { return nil }
        let ids = data.withUnsafeBytes { bytes in
            (0..<sampleCount).map { i in
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: headerSize + i * 4, as: UInt32.self)))
            }
        }
        guard ids.allSatisfy({ $0 < vertexCount }) else { return nil }
        self.data = data
        self.vertexCount = vertexCount
        vertices = ids
        toneCount = tones
        shadeCount = shades
        self.dataStart = dataStart
        referenceSamples = Self.referenceSamples(pigmentSources, vertices: ids, vertexCount: vertexCount)
    }

    private static func referenceSamples(_ data: Data?, vertices: [Int], vertexCount: Int) -> [Int] {
        guard let data, data.count.isMultiple(of: 4), data.count / 4 <= vertexCount else { return [] }
        return data.withUnsafeBytes { bytes in
            var samples = [Int](repeating: -1, count: vertexCount + 1)
            let length = data.count / 4
            for (i, vertex) in vertices.enumerated() where vertex < length {
                let source = sourceID(in: bytes, vertex: vertex)
                guard source > 0 && source < samples.count else { continue }
                // Some seams have separate render vertices for the same source.
                samples[source] = samples[source] == -1 ? i : -2
            }
            return samples
        }
    }

    private static func sourceID(in bytes: UnsafeRawBufferPointer, vertex: Int) -> Int {
        let value = bytes.loadUnaligned(fromByteOffset: vertex * 4, as: UInt32.self)
        return Int(UInt32(littleEndian: value))
    }

    private struct ShadeSamples {
        let start, end: Int
        let blend: Float

        func color(_ sample: Int, in bytes: UnsafeRawBufferPointer) -> SIMD3<Float> {
            let offset = sample * 6
            let low = Self.rgb(at: start + offset, in: bytes)
            return blend == 0 ? low : low + blend * (Self.rgb(at: end + offset, in: bytes) - low)
        }

        private static func rgb(at offset: Int, in bytes: UnsafeRawBufferPointer) -> SIMD3<Float> {
            func component(_ channel: Int) -> Float {
                let sample = bytes.loadUnaligned(fromByteOffset: offset + channel * 2, as: UInt16.self)
                let bits = UInt16(littleEndian: sample)
                #if arch(x86_64)
                // The atlas stores finite, nonnegative half-float pigment values.
                let exponent = Int((bits >> 10) & 31)
                let fraction = Float(bits & 1023) / 1024
                return exponent == 0 ? fraction / 16384 : ldexpf(1 + fraction, Int32(exponent - 15))
                #else
                return Float(Float16(bitPattern: bits))
                #endif
            }
            return SIMD3(component(0), component(1), component(2))
        }
    }

    private func samples(skin: Int, shade: Double) -> ShadeSamples? {
        guard (0..<toneCount).contains(skin), shade.isFinite else { return nil }
        let position = (min(1, max(-1, shade)) + 1) * 0.5 * Double(shadeCount - 1)
        let lower = Int(position)
        let upper = min(lower + 1, shadeCount - 1)
        let rowLength = vertices.count * 6
        return ShadeSamples(
            start: dataStart + (skin * shadeCount + lower) * rowLength,
            end: dataStart + (skin * shadeCount + upper) * rowLength,
            blend: Float(position - Double(lower))
        )
    }

    func surface(base: StudioSurface, skin: Int, shade: Double, renderer: StudioGPU) throws -> StudioSurface {
        guard let samples = samples(skin: skin, shade: shade) else { throw StudioRenderError.ended }
        if skin == 12 && shade == 0 { return base }
        let fair = Self.fairFaceDetail(skin)
        return try base.recolored(vertexCount: vertexCount, renderer: renderer,
                                  keepFaceDetail: fair || skin == 12, lightFaceDetail: fair) { pixels in
            data.withUnsafeBytes { bytes in
                for (i, vertex) in vertices.enumerated() {
                    pixels[vertex] = SIMD4(samples.color(i, in: bytes), pixels[vertex].w)
                }
            }
        }
    }

    /// The native assembler retains the complete original face as a prefix.
    /// Transfer the measured per-vertex pigment, keeping the fitted face lighting.
    func applyingToCanonicalHead(_ base: StudioSurface, skin: Int, shade: Double, shapeLighting: [SIMD3<Float>] = [],
                                 renderer: StudioGPU) throws -> StudioSurface? {
        guard base.vertexCount >= vertexCount, let gold = samples(skin: 12, shade: 0),
              let fairReference = samples(skin: 7, shade: 1.0 / 3),
              let selected = samples(skin: skin, shade: shade) else { return nil }
        let fair = Self.fairFaceDetail(skin)
        return try base.recolored(vertexCount: base.vertexCount, renderer: renderer,
                                  keepFaceDetail: fair || skin == 12, lightFaceDetail: fair) { pixels in
            data.withUnsafeBytes { bytes in
                for (sample, vertex) in vertices.enumerated() {
                    let reference = gold.color(sample, in: bytes)
                    let target = selected.color(sample, in: bytes)
                    let source = pixels[vertex]
                    let rgb = simd_max(.zero, SIMD3(source.x, source.y, source.z))
                    let gain = (target + 0.0001) / (reference + 0.0001)
                    var result = rgb * gain
                    if vertex < shapeLighting.count {
                        let contrast = fairReference.color(sample, in: bytes) - reference
                        for channel in 0..<3 where abs(contrast[channel]) > 0.008 {
                            let t = (target[channel] - reference[channel]) / contrast[channel]
                            result[channel] += shapeLighting[vertex][channel] * min(1.6, max(-1, t))
                        }
                    }
                    pixels[vertex] = SIMD4(simd_max(.zero, result), source.w)
                }
            }
        }
    }

    func preview(base: StudioSurface, fromSkin: Int, fromShade: Double,
                 toSkin: Int, toShade: Double, renderer: StudioGPU) throws -> StudioSurface? {
        guard !referenceSamples.isEmpty, let sources = base.pigmentSources,
              let from = samples(skin: fromSkin, shade: fromShade),
              let to = samples(skin: toSkin, shade: toShade) else { return nil }
        if fromSkin == toSkin && fromShade == toShade { return base }
        var affected = 0
        let fair = Self.fairFaceDetail(toSkin)
        let result = try base.recolored(vertexCount: base.vertexCount, renderer: renderer,
                                        keepFaceDetail: fair || toSkin == 12, lightFaceDetail: fair) { pixels in
            sources.withUnsafeBytes { sourceBytes in
                data.withUnsafeBytes { pigments in
                    for i in 0..<(sources.count / 4) {
                        let source = Self.sourceID(in: sourceBytes, vertex: i)
                        guard source < referenceSamples.count, referenceSamples[source] >= 0 else { continue }
                        let sample = referenceSamples[source]
                        let old = pixels[i]
                        guard old.w >= 0.999 else { continue }
                        let reference = from.color(sample, in: pigments)
                        guard let color = Self.transfer(SIMD3(old.x, old.y, old.z), from: reference,
                                                        to: to.color(sample, in: pigments)) else { continue }
                        pixels[i] = SIMD4(color, old.w)
                        affected += 1
                    }
                }
            }
        }
        return affected >= 32 ? result : nil
    }

    private static func fairFaceDetail(_ skin: Int) -> Bool {
        (6...8).contains(skin)
    }

    private static func transfer(_ current: SIMD3<Float>, from reference: SIMD3<Float>,
                                 to target: SIMD3<Float>) -> SIMD3<Float>? {
        let luminance = SIMD3<Float>(0.213, 0.715, 0.072)
        let level = simd_dot(luminance, reference)
        guard level > 0.004 else { return nil }
        let localShade = simd_dot(luminance, current) / level
        guard localShade.isFinite, localShade > 0.20, localShade < 1.8 else { return nil }
        let expected = localShade * reference
        let deviation = simd_reduce_max(simd_abs(current - expected)) / max(0.02, simd_reduce_max(expected))
        // Colored decals and severe cast shadows fall outside the measured pigment.
        let match = 1 - smoothstep(0.045, 0.22, deviation)
        let visibility = smoothstep(0.20, 0.58, localShade)
        let amount = match * visibility * min(1, localShade)
        guard amount > 0.01 else { return nil }
        return simd_max(.zero, current + amount * (target - reference))
    }

    private static func smoothstep(_ lower: Float, _ upper: Float, _ value: Float) -> Float {
        let t = min(1, max(0, (value - lower) / (upper - lower)))
        return t * t * (3 - 2 * t)
    }
}
