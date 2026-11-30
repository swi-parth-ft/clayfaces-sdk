import Foundation
import simd

/// Each choice carries the measured change from the same authored neutral face.
/// Head family and size are sampled together because Blender drives them as a pair.
nonisolated struct StudioFaceShapes {
    static let fields: Set<String> = [
        "Head shape/Family", "Head shape/Size", "Head shape/Age", "Eyes/Shape",
        "Nose/Shape", "Mouth/Shape", "Ears/Shape"
    ]

    private struct Library: Decodable {
        let count: Int
        let defaults: [String: Int]
        let entries: [String: StudioPackedBlock]
    }

    private struct Patch: Decodable {
        let vertices, colors: Data
        let rig: [String: Data]
    }

    private static let library: Library? = {
        guard let file = Bundle.module.url(forResource: "LumaFaceShapes", withExtension: "lumapack"),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode(Library.self, from: data)
    }()
    private static let lighting: [String: StudioPackedBlock]? = {
        guard let file = Bundle.module.url(forResource: "LumaFaceLighting", withExtension: "lumapack"),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode([String: StudioPackedBlock].self, from: data)
    }()

    private static func keys(for values: [String: Double], smallEars: Bool) -> [String]? {
        guard let library else { return nil }
        var keys: [String] = []
        let family = "Head shape/Family", size = "Head shape/Size"
        if values[family] != nil || values[size] != nil {
            guard let f = values[family].flatMap(Int.init(exactly:)) ?? library.defaults[family],
                  let s = values[size].flatMap(Int.init(exactly:)) ?? library.defaults[size] else { return nil }
            keys.append("head-\(f)-\(s)")
        }
        for key in values.keys.sorted() where key != family && key != size {
            if key == "Ears/Shape" && smallEars { continue }
            guard let raw = values[key], let value = Int(exactly: raw) else { return nil }
            keys.append("\(key)-\(value)")
        }
        return keys
    }

    static func lightCorrection(for values: [String: Double], smallEars: Bool) throws -> [SIMD3<Float>] {
        guard !values.isEmpty, let library, let lighting, let keys = keys(for: values, smallEars: smallEars) else { return [] }
        var correction = [SIMD3<Float>](repeating: .zero, count: library.count)
        for key in keys {
            guard let block = lighting[key] else { continue }
            let data = try block.unpack()
            guard data.count.isMultiple(of: 16) else { throw StudioRenderError.ended }
            try data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: data.count, by: 16) {
                    let index = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    guard index < correction.count else { throw StudioRenderError.ended }
                    correction[index] += SIMD3(bytes.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                                               bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self),
                                               bytes.loadUnaligned(fromByteOffset: offset + 12, as: Float.self))
                }
            }
        }
        return correction
    }

    static func applying(_ values: [String: Double], to base: Data) throws -> Data? {
        if values.isEmpty { return base }
        guard let library, var packet = try PropertyListSerialization.propertyList(from: base, format: nil) as? [String: Any],
              var vertices = packet["vertices"] as? Data, var colors = packet["colors"] as? Data,
              var rig = packet["rig"] as? [String: Data], vertices.count >= library.count * 16,
              vertices.count == colors.count,
              let keys = keys(for: values, smallEars: packet["wearableSmallEars"] as? Bool ?? false) else { return nil }
        for key in keys {
            guard let entry = library.entries[key] else { return nil }
            try Task.checkCancellation()
            let patch = try PropertyListDecoder().decode(Patch.self, from: entry.unpack())
            try add(patch.vertices, to: &vertices, vertexCount: library.count)
            try add(patch.colors, to: &colors, vertexCount: library.count)
            // The Metal influence list sums all sparse displacements for the channel.
            // This also keeps posed eyelids fitted to the selected eye shape.
            for (name, adjustments) in patch.rig { rig[name, default: Data()].append(adjustments) }
        }
        packet["vertices"] = vertices
        packet["colors"] = colors
        packet["rig"] = rig
        return try PropertyListSerialization.data(fromPropertyList: packet, format: .binary, options: 0)
    }

    private static func add(_ changes: Data, to buffer: inout Data, vertexCount: Int) throws {
        guard changes.count.isMultiple(of: 16) else { throw StudioRenderError.ended }
        try buffer.withUnsafeMutableBytes { target in
            try changes.withUnsafeBytes { source in
                for offset in stride(from: 0, to: source.count, by: 16) {
                    let index = Int(source.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    guard index < vertexCount else { throw StudioRenderError.ended }
                    let dest = index * 16
                    var value = target.loadUnaligned(fromByteOffset: dest, as: SIMD4<Float>.self)
                    value.x += source.loadUnaligned(fromByteOffset: offset + 4, as: Float.self)
                    value.y += source.loadUnaligned(fromByteOffset: offset + 8, as: Float.self)
                    value.z += source.loadUnaligned(fromByteOffset: offset + 12, as: Float.self)
                    target.storeBytes(of: value, toByteOffset: dest, as: SIMD4<Float>.self)
                }
            }
        }
    }
}
