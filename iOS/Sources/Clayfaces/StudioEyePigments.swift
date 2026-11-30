import Compression
import Foundation
import Metal
import simd

/// Reuses the same two pigment atlases and independent shade samples as the Blender eye materials.
nonisolated struct StudioEyePigments: Sendable {
    private static let colorMode = "Eyes/Color mode"
    private static let primary = "Eyes/Primary iris"
    private static let primaryShade = "Eyes/Primary shade"
    private static let secondary = "Eyes/Secondary iris"
    private static let secondaryShade = "Eyes/Secondary shade"
    private static let controls = [colorMode, primary, primaryShade, secondary, secondaryShade]

    struct Selection: Equatable, Sendable {
        let samples: SIMD4<Float>

        init(values: [String: Double]) {
            func eye(_ color: String, _ shade: String) -> SIMD2<Float> {
                let value = values[color].flatMap(Int.init(exactly:)).flatMap { (2...15).contains($0) ? $0 : nil } ?? 3
                let rawShade = values[shade] ?? 0
                let level = rawShade.isFinite ? min(1, max(-1, rawShade)) : 0
                return SIMD2(value == 3 && level == 0 ? -1 : Float(value - 2), Float((level + 1) * 2))
            }

            let right = eye(StudioEyePigments.primary, StudioEyePigments.primaryShade)
            let left = values[StudioEyePigments.colorMode] == 3
                ? eye(StudioEyePigments.secondary, StudioEyePigments.secondaryShade) : right
            samples = SIMD4(left.x, left.y, right.x, right.y)
        }

        var isNeutral: Bool { samples.x < 0 && samples.z < 0 }
        var activeSides: UInt32 { (samples.x >= 0 ? 1 : 0) | (samples.z >= 0 ? 2 : 0) }
    }

    struct Textures {
        let pigment, deltas: MTLTexture
    }

    private struct Archive: Decodable {
        let pigment, deltas: Data
    }

    static let bundled: Self? = {
        guard let url = Bundle.module.url(forResource: "LumaIrisPalette", withExtension: "lumairis"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Self(data)
    }()

    private let archive: Archive

    init?(_ data: Data) {
        guard let archive = try? PropertyListDecoder().decode(Archive.self, from: data) else { return nil }
        self.archive = archive
    }

    static func removingControls(from values: [String: Double]) -> [String: Double] {
        var remaining = values
        for id in controls { remaining.removeValue(forKey: id) }
        return remaining
    }

    /// Apply only to an eye texture baked with the neutral iris controls.
    func applying(_ selection: Selection, to surface: StudioSurface, renderer: StudioGPU) -> StudioSurface? {
        guard selection.isNeutral || renderer.hasEyePigments else { return nil }
        return surface.applyingEyePigments(selection, renderer: renderer)
    }

    func textures(device: MTLDevice) -> Textures? {
        guard let pigment = Self.texture(archive.pigment, width: 1024, height: 512, bytesPerPixel: 4,
                                         format: .rgba8Unorm_srgb, device: device),
              let deltas = Self.texture(archive.deltas, width: 1280, height: 1792, bytesPerPixel: 8,
                                        format: .rgba16Unorm, device: device) else { return nil }
        return Textures(pigment: pigment, deltas: deltas)
    }

    private static func texture(_ compressed: Data, width: Int, height: Int, bytesPerPixel: Int,
                                format: MTLPixelFormat, device: MTLDevice) -> MTLTexture? {
        let row = width * bytesPerPixel
        let count = row * height
        guard !compressed.isEmpty else { return nil }
        var pixels = Data(count: count + 1)
        let decoded = compressed.withUnsafeBytes { source in
            pixels.withUnsafeMutableBytes { destination in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, count + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                 mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard decoded == count, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: row)
        }
        return texture
    }
}
