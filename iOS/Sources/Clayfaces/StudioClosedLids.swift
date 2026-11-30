import Foundation
import Metal

/// Full closure exposes skin that was folded inside the open eye in the lighting bake.
/// Bind each lid to nearby lit skin by stable pigment source ID, including on fitted faces.
nonisolated final class StudioClosedLids {
    private struct Archive: Decodable {
        let records, light: Data
        let width, height: Int
        let lashMarkers: [String: Data]
    }
    private struct Calibration {
        let upper, lower: UInt32
        let sample, coupling: SIMD4<UInt16>
    }
    private struct Binding {
        var upper, lower: UInt32
        var sample, coupling: SIMD4<UInt16>
    }
    let texture: MTLTexture
    private let records: [UInt32: Calibration]
    private let lashMarkers: [String: Data]

    init?(device: MTLDevice) {
        guard let url = Bundle.module.url(forResource: "LumaClosedLids", withExtension: "lumalids"),
              let data = try? Data(contentsOf: url),
              let archive = try? PropertyListDecoder().decode(Archive.self, from: data),
              archive.width == 512, archive.height == 128,
              archive.light.count == archive.width * archive.height, archive.records.count.isMultiple(of: 28)
        else { return nil }
        lashMarkers = archive.lashMarkers
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: archive.width,
                                                                  height: archive.height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        self.texture = texture
        archive.light.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, archive.width, archive.height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: archive.width)
        }
        records = archive.records.withUnsafeBytes { bytes in
            var records: [UInt32: Calibration] = [:]
            for i in stride(from: 0, to: bytes.count, by: 28) {
                let source = bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)
                records[source] = Calibration(upper: bytes.loadUnaligned(fromByteOffset: i+4, as: UInt32.self),
                    lower: bytes.loadUnaligned(fromByteOffset: i+8, as: UInt32.self),
                    sample: bytes.loadUnaligned(fromByteOffset: i+12, as: SIMD4<UInt16>.self),
                    coupling: bytes.loadUnaligned(fromByteOffset: i+20, as: SIMD4<UInt16>.self))
            }
            return records
        }
    }

    func bind(_ sources: Data?, eyelashSection: [Int]? = nil, eyelashMarkers: Data? = nil,
              vertexCount: Int, device: MTLDevice) -> MTLBuffer? {
        guard let sources, sources.count.isMultiple(of: 4), sources.count/4 <= vertexCount else { return nil }
        let ids = sources.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        var bySource: [UInt32: UInt32] = [:]
        for (i, source) in ids.enumerated() where source != 0 { bySource[source] = UInt32(i) }
        let empty = Binding(upper: 0, lower: 0, sample: .zero, coupling: .zero)
        var bindings = ids.map { source in
            guard let item = records[source], let upper = bySource[item.upper], let lower = bySource[item.lower] else { return empty }
            return Binding(upper: upper, lower: lower, sample: item.sample, coupling: item.coupling)
        }
        func markLiners(_ data: Data?, first: Int, count: Int, canonical: Bool) {
            guard let data, data.count.isMultiple(of: 5) else { return }
            data.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: raw.count, by: 5) {
                    let index = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    guard index < count else { continue }
                    let vertex = first + index
                    if canonical && ids[vertex] != 0 { continue }
                    let side = raw.loadUnaligned(fromByteOffset: offset + 4, as: Int8.self)
                    // Magnitudes above one tag the physical liner on the given side.
                    bindings[vertex].sample.z = side > 0 ? 0x4000 : 0xc000
                }
            }
        }
        if let eyelashMarkers {
            // Blender exports absolute indices for the evaluated skin mesh.
            markLiners(eyelashMarkers, first: 0, count: ids.count, canonical: true)
        } else if let section = eyelashSection, section.count == 3,
           (0...vertexCount).contains(section[0]), (0...(vertexCount - section[0])).contains(section[1]) {
            let end = section[0] + section[1]
            if end > bindings.count {
                bindings.append(contentsOf: repeatElement(empty, count: end - bindings.count))
            }
            markLiners(lashMarkers[String(section[2])], first: section[0], count: section[1], canonical: false)
        } else if let base = lashMarkers["base"], base.count >= 5, base.count.isMultiple(of: 5) {
            let last = Int(base.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: $0.count - 5, as: UInt32.self) })
            if last + 1 == ids.count {
                markLiners(base, first: 0, count: ids.count, canonical: true)
            }
        }
        return bindings.withUnsafeBytes {
            guard let start = $0.baseAddress, !$0.isEmpty else { return nil }
            return device.makeBuffer(bytes: start, length: $0.count)
        }
    }
}
