import Foundation
import Metal

/// Maps the authored inner-mouth and tongue lighting to a fitted mesh.
/// Accessories and clothing have no lining weights.
nonisolated enum StudioOralLining {
    private typealias Gain = SIMD4<UInt16>
    private static let unity = Gain(repeating: 0x3c00) // half-precision 1.0
    private static let tongueSource: UInt32 = 1 << 31
    private static let recordStride = 10

    private struct CanonicalTongue {
        let firstVertex: Int
        let count: Int
        let motion: Data
    }

    private static let gains: [UInt32: Gain] = {
        guard let url = Bundle.module.url(forResource: "LumaOralLining", withExtension: "lumacolors"),
              let data = try? Data(contentsOf: url), data.count.isMultiple(of: recordStride) else { return [:] }
        return data.withUnsafeBytes { bytes in
            var result: [UInt32: Gain] = [:]
            for offset in stride(from: 0, to: bytes.count, by: recordStride) {
                let source = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                let rgb = bytes.loadUnaligned(fromByteOffset: offset + 4, as: SIMD2<UInt16>.self)
                let blue = bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt16.self)
                result[source] = Gain(rgb.x, rgb.y, blue, source < tongueSource ? unity.w : 0)
            }
            return result
        }
    }()

    private static let canonicalTongue: CanonicalTongue? = {
        struct Base: Decodable { let rig: [String: Data] }
        guard let url = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let base = try? PropertyListDecoder().decode(Base.self, from: data),
              let motion = base.rig["Tongue out"], !motion.isEmpty,
              motion.count.isMultiple(of: recordStride) else { return nil }
        let count = motion.count / recordStride
        return motion.withUnsafeBytes { bytes in
            let first = Int(bytes.loadUnaligned(as: UInt32.self))
            guard (0..<count).allSatisfy({
                let index = bytes.loadUnaligned(fromByteOffset: $0 * recordStride, as: UInt32.self)
                return Int(index) == first + $0 && gains[tongueSource + UInt32($0)] != nil
            }) else { return nil }
            return CanonicalTongue(firstVertex: first, count: count, motion: motion)
        }
    }()

    static func buffer(for sourceIDs: Data?, tongueSourceIDs: Data?, tongueMotion: Data?,
                       vertexCount: Int, device: MTLDevice) -> MTLBuffer? {
        guard !gains.isEmpty else { return nil }
        let skin = sourceIDs.flatMap {
            $0.count.isMultiple(of: 4) && $0.count / 4 <= vertexCount ? $0 : nil
        }
        var tongue: (start: Int, count: Int, sources: Data?)?
        if let tongueSourceIDs, tongueSourceIDs.count > 4, tongueSourceIDs.count.isMultiple(of: 4) {
            let start = Int(tongueSourceIDs.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            let count = tongueSourceIDs.count / 4 - 1
            if start <= vertexCount - count {
                tongue = (start, count, tongueSourceIDs)
            }
        } else if let canonicalTongue, let tongueMotion, tongueMotion.starts(with: canonicalTongue.motion),
                  canonicalTongue.firstVertex <= vertexCount - canonicalTongue.count {
            // Native fitting preserves every base vertex index and appends accessory influences.
            tongue = (canonicalTongue.firstVertex, canonicalTongue.count, nil)
        }
        let count = max((skin?.count ?? 0) / 4, tongue.map { $0.start + $0.count } ?? 0)
        guard count > 0 else { return nil }
        guard let buffer = device.makeBuffer(length: count * MemoryLayout<Gain>.stride,
                                             options: .storageModeShared) else { return nil }
        let target = buffer.contents().bindMemory(to: Gain.self, capacity: count)
        target.initialize(repeating: unity, count: count)
        skin?.withUnsafeBytes { bytes in
            for i in 0..<(bytes.count / 4) {
                let source = bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                target[i] = gains[source] ?? unity
            }
        }
        if let tongue {
            if let sources = tongue.sources {
                sources.withUnsafeBytes { bytes in
                    for i in 0..<tongue.count {
                        let source = bytes.loadUnaligned(fromByteOffset: (i + 1) * 4, as: UInt32.self)
                        target[tongue.start + i] = gains[tongueSource | source] ?? unity
                    }
                }
            } else {
                for i in 0..<tongue.count {
                    target[tongue.start + i] = gains[tongueSource + UInt32(i)] ?? unity
                }
            }
        }
        return buffer
    }
}
