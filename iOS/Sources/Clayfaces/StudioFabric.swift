import Foundation
import simd

/// The authored repeat textures and per-garment native UV samples.
nonisolated enum StudioFabric {
    struct Garment: Decodable {
        let texture: String
        let coordinates: StudioPackedBlock
        let seams: StudioPackedBlock?
    }

    private struct Bank: Decodable {
        let textures: [String: Data]
        let garments: [String: Garment]
    }

    private static let bank = Bundle.module.url(forResource: "LumaFabric", withExtension: "lumapack")
        .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        .flatMap { try? PropertyListDecoder().decode(Bank.self, from: $0) }

    static func garment(_ outfit: Int) -> Garment? { bank?.garments[String(outfit)] }
    static func texture(_ name: String) -> Data? { bank?.textures[name] }

    static func applyingSeams(_ garment: Garment, coordinates: Data, start: UInt32,
                              positions: inout Data, colors: inout Data, indices: inout Data) -> Data {
        guard let compressed = garment.seams, let seams = try? compressed.unpack(),
              !seams.isEmpty, seams.count.isMultiple(of: 16) else { return coordinates }
        var rewritten = indices
        var extraPositions = Data()
        var extraColors = Data()
        var extraUVs = [SIMD4<Float>]()
        let first = UInt32(positions.count / 16)
        let matches = rewritten.withUnsafeMutableBytes { target in
            seams.withUnsafeBytes { patch in
                coordinates.withUnsafeBytes { source in
                    for offset in stride(from: 0, to: patch.count, by: 16) {
                        let corner = Int(patch.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                        let local = patch.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                        let original = start + local
                        guard corner < target.count / 4, Int(local) < source.count / 16,
                              target.loadUnaligned(fromByteOffset: corner * 4, as: UInt32.self) == original,
                              original < first else { return false }
                        target.storeBytes(of: first + UInt32(extraUVs.count), toByteOffset: corner * 4, as: UInt32.self)
                        let range = Int(original) * 16..<(Int(original) + 1) * 16
                        extraPositions.append(positions.subdata(in: range))
                        extraColors.append(colors.subdata(in: range))
                        let old = source.loadUnaligned(fromByteOffset: Int(local) * 16, as: SIMD4<Float>.self)
                        let new = patch.loadUnaligned(fromByteOffset: offset + 8, as: SIMD2<Float>.self)
                        extraUVs.append(SIMD4(new.x, new.y, old.z, old.w))
                    }
                    return true
                }
            }
        }
        guard matches else { return coordinates }
        positions.append(extraPositions)
        colors.append(extraColors)
        indices = rewritten
        return coordinates + extraUVs.withUnsafeBytes { Data($0) }
    }
}
