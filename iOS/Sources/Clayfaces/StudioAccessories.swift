import Foundation
import simd

/// Independent, pre-fitted accessory meshes. The stored attachment points follow
/// the matching fitted face while the accessory's own sparse rig remains active.
nonisolated enum StudioAccessories {
    static let styleKeys: Set<String> = [
        "Eyewear/Style", "Eyewear/Patch", "Nose piercings/Style", "Mouth piercings/Style",
        "Tongue piercings/Style", "Brow piercings/Style", "Oxygen tube/Style", "Headwear/Facewear",
        "Earrings/Left style", "Earrings/Right style", "Audio accessories/Left style",
        "Audio accessories/Right style", "Facial hair/Sideburns", "Facial hair/Style",
        "Eyelashes/Style", "Teeth/Style"
    ]
    static let keys = styleKeys.union(["Earrings/Match ears", "Audio accessories/Match ears"])

    private struct Piece: Decodable {
        let vertices, colors, indices, anchors, paint: Data
        let opaque: Int
        let rig: [String: Data]
        let replace: Data?
    }
    private struct Basic: Decodable { let vertices: Data }

    private static let bank: [String: StudioPackedBlock]? = {
        guard let url = Bundle.module.url(forResource: "LumaAccessories", withExtension: "lumapack"),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode([String: StudioPackedBlock].self, from: bytes)
    }()
    private static let features: [String: StudioPackedBlock]? = {
        guard let url = Bundle.module.url(forResource: "LumaFeatures", withExtension: "lumapack"),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode([String: StudioPackedBlock].self, from: bytes)
    }()
    private static let original: Data? = {
        guard let url = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode(Basic.self, from: data).vertices
    }()

    static func applying(_ choices: [String: Double], pigments: [String: Double] = [:], hat: Int?, to input: Data) throws -> Data? {
        guard !choices.isEmpty else { return input }
        guard let bank, let original,
              var packet = try PropertyListSerialization.propertyList(from: input, format: nil) as? [String: Any],
              var positions = packet["vertices"] as? Data, var colors = packet["colors"] as? Data,
              let indices = packet["indices"] as? Data, let cutoff = packet["opaqueIndexCount"] as? Int,
              var rig = packet["rig"] as? [String: Data], positions.count >= original.count,
              cutoff >= 0, cutoff <= indices.count / 4 else { return nil }
        var selected = choices
        let hatIndex = (hat ?? 2) - 2
        for group in ["Earrings", "Audio accessories"] {
            if choices[group + "/Match ears", default: 1] != 0 {
                selected[group + "/Right style"] = choices[group + "/Left style"]
            }
            let covered = group == "Earrings" ? [16,17,22,23,24,25,26,43] : [16,17,22,23,24,25,26]
            if covered.contains(hatIndex) {
                selected[group + "/Left style"] = nil
                selected[group + "/Right style"] = nil
            }
        }
        var solid = Data(indices.prefix(cutoff * 4))
        var transparent = Data(indices.dropFirst(cutoff * 4))
        let fittedFace = positions
        for key in selected.keys.sorted() where styleKeys.contains(key) {
            let pieces = key == "Eyelashes/Style" || key == "Teeth/Style" ? features : bank
            guard let raw = selected[key], let value = Int(exactly: raw),
                  let entry = pieces?["\(key)-\(value)"] else { return nil }
            let part = try PropertyListDecoder().decode(Piece.self, from: entry.unpack())
            if let replace = part.replace, !replace.isEmpty {
                guard replace.count.isMultiple(of: 4) else { throw StudioRenderError.ended }
                let replaced = replace.withUnsafeBytes { raw in
                    Set(stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self) })
                }
                solid = removingTriangles(in: replaced, from: solid)
                transparent = removingTriangles(in: replaced, from: transparent)
            }
            try Task.checkCancellation()
            guard let first = UInt32(exactly: positions.count / 16),
                  part.opaque <= part.indices.count / 4, part.vertices.count == part.colors.count,
                  part.vertices.count / 4 == part.anchors.count else { throw StudioRenderError.ended }
            var fitted = part.vertices
            try fitted.withUnsafeMutableBytes { points in
                try part.anchors.withUnsafeBytes { anchors in
                    try original.withUnsafeBytes { base in
                        try fittedFace.withUnsafeBytes { face in
                            for start in stride(from: 0, to: points.count, by: 16) {
                                let anchor = Int(anchors.loadUnaligned(fromByteOffset: start / 4, as: UInt32.self)) * 16
                                guard anchor <= base.count - 16 else { throw StudioRenderError.ended }
                                let rest = base.loadUnaligned(fromByteOffset: anchor, as: SIMD4<Float>.self)
                                let current = face.loadUnaligned(fromByteOffset: anchor, as: SIMD4<Float>.self)
                                let point = points.loadUnaligned(fromByteOffset: start, as: SIMD4<Float>.self)
                                points.storeBytes(of: point + current - rest, toByteOffset: start, as: SIMD4<Float>.self)
                            }
                        }
                    }
                }
            }
            positions.append(fitted)
            if key == "Eyelashes/Style" {
                packet["eyelashSection"] = [Int(first), part.vertices.count / 16, value]
            }
            if key == "Teeth/Style", value == 4,
               let jaw = part.rig["Jaw open"], jaw.count >= 10 {
                // The compiled upper arch precedes the first jaw-driven lower vertex.
                let upperCount = jaw.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
                if (1..<(part.vertices.count / 16)).contains(upperCount) {
                    packet["upperFangsRange"] = [Int(first), upperCount]
                    // Keep the measured fang silhouette in the open smile. The
                    // rest of the upper arch uses only the shared registration.
                    let tips = part.vertices.withUnsafeBytes { vertices in
                        (0..<upperCount).map { index -> Float16 in
                            let point = vertices.loadUnaligned(fromByteOffset: index * 16, as: SIMD4<Float>.self)
                            let canine = max(0, 1 - abs(abs(point.x) - 0.028) / 0.014)
                            let edge = min(1, max(0, (-point.z - 0.115) / 0.007))
                            return Float16(0.0035 * canine * edge)
                        }
                    }
                    packet["upperFangTips"] = tips.withUnsafeBytes { Data($0) }
                }
            }
            paint(part.paint, into: &colors)
            colors.append(StudioAccessoryPigments.applying(pigments, to: part.colors, style: key, value: value, styles: choices))
            if key == "Eyewear/Style",
               let newLenses = StudioAccessoryPigments.lensVertices(for: value, beginningAt: first,
                                                                      count: part.vertices.count / 16) {
                var lenses = packet["lensVertices"] as? Data ?? Data()
                lenses.append(newLenses)
                packet["lensVertices"] = lenses
            }
            let remapped = offsetIndices(part.indices, stride: 4, by: first)
            solid.append(remapped.prefix(part.opaque * 4))
            transparent.append(remapped.dropFirst(part.opaque * 4))
            for (name, offsets) in part.rig {
                rig[name, default: Data()].append(offsetIndices(offsets, stride: 10, by: first))
            }
            let noUV = [Float](repeating: -1, count: part.vertices.count / 8)
            for name in ["detailUVs", "faceDetailUVs"] {
                if var uv = packet[name] as? Data {
                    noUV.withUnsafeBytes { uv.append(contentsOf: $0) }
                    packet[name] = uv
                }
            }
        }
        packet["vertices"] = positions
        packet["colors"] = colors
        packet["rig"] = rig
        packet["indices"] = solid + transparent
        packet["opaqueIndexCount"] = solid.count / 4
        packet["headIndexCount"] = solid.count / 4
        packet["headTransparentIndexCount"] = transparent.count / 4
        return try PropertyListSerialization.data(fromPropertyList: packet, format: .binary, options: 0)
    }

    private static func removingTriangles(in vertices: Set<UInt32>, from indices: Data) -> Data {
        var result = Data()
        result.reserveCapacity(indices.count)
        indices.withUnsafeBytes { bytes in
            for triangle in stride(from: 0, to: bytes.count, by: 12) {
                if !vertices.contains(bytes.loadUnaligned(fromByteOffset: triangle, as: UInt32.self)) {
                    result.append(contentsOf: bytes[triangle..<(triangle + 12)])
                }
            }
        }
        return result
    }

    private static func offsetIndices(_ data: Data, stride size: Int, by first: UInt32) -> Data {
        var result = data
        result.withUnsafeMutableBytes { bytes in
            for start in stride(from: 0, to: bytes.count, by: size) {
                let index = bytes.loadUnaligned(fromByteOffset: start, as: UInt32.self) + first
                bytes.storeBytes(of: index, toByteOffset: start, as: UInt32.self)
            }
        }
        return result
    }

    private static func paint(_ paint: Data, into colors: inout Data) {
        colors.withUnsafeMutableBytes { target in
            paint.withUnsafeBytes { source in
                for start in stride(from: 0, to: source.count, by: 10) {
                    let destination = Int(source.loadUnaligned(fromByteOffset: start, as: UInt32.self)) * 16
                    guard destination <= target.count - 16 else { continue }
                    var rgb = target.loadUnaligned(fromByteOffset: destination, as: SIMD4<Float>.self)
                    for component in 0..<3 {
                        let bits = source.loadUnaligned(fromByteOffset: start + 4 + component * 2, as: UInt16.self)
                        #if arch(x86_64)
                        let exponent = Int((bits >> 10) & 31)
                        let mantissa = Float(bits & 1023) / 1024
                        let magnitude = exponent == 0 ? mantissa / 16384 : ldexpf(1 + mantissa, Int32(exponent - 15))
                        rgb[component] += bits & 0x8000 == 0 ? magnitude : -magnitude
                        #else
                        rgb[component] += Float(Float16(bitPattern: bits))
                        #endif
                    }
                    target.storeBytes(of: rgb, toByteOffset: destination, as: SIMD4<Float>.self)
                }
            }
        }
    }
}
