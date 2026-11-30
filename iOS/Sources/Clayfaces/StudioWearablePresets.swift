import Compression
import Foundation
import simd

/// Composes head-only hairstyles and hats from the authored fit variants.
nonisolated struct StudioWearablePresets: Sendable {
    // The values are the Headwear/Style menu IDs in LumaControls.json.
    private static let retainedFractureHeadwear: Set<Int> = [18, 19, 24, 25, 26, 27, 28, 29]

    private struct Manifest: Decodable, Sendable {
        let hair, hats, hairModes, smallEars, scalp, capturedHair, capturedHats: [Int]
        let smallEarChoice: Int
        let fits: [[Int]]
        let frames: [String: [Float]]
        let cameraOrigin, viewAxis: [Float]
        let parts: [String: [Int]]
    }

    private struct Part: Decodable {
        let vertices, colors: Data
        let topology: String?
        let indices, regions: Data?
        let opaqueCount: Int?

        var count: Int { vertices.count / 16 }

        func isValid(with topology: Topology) -> Bool {
            vertices.count.isMultiple(of: 16) && colors.count == vertices.count
                && topology.regions.count == count && topology.indices.count.isMultiple(of: 12)
                && topology.opaqueCount >= 0 && topology.opaqueCount <= topology.indices.count / 4
                && topology.opaqueCount.isMultiple(of: 3)
        }
    }

    private struct Topology: Decodable {
        let indices, regions: Data
        let opaqueCount: Int
    }

    private struct ShadowField: Decodable {
        let base, hat: Data
    }

    private struct ShadowArchive: Sendable {
        private struct Index: Decodable {
            let parts: [String: [Int]]
        }

        let data: Data
        let start: Int
        let parts: [String: [Int]]

        init?(_ data: Data) {
            guard let (start, header) = StudioWearablePresets.header(data),
                  let index = try? JSONDecoder().decode(Index.self, from: header) else { return nil }
            self.data = data
            self.start = start
            parts = index.parts
        }

        func field(_ key: String) -> ShadowField? {
            guard let packet = StudioWearablePresets.decompress(data, at: start, entry: parts[key]) else { return nil }
            return try? PropertyListDecoder().decode(ShadowField.self, from: packet)
        }
    }

    private struct DyeArchive: Sendable {
        private struct Index: Decodable {
            let hairColors, hatColors: [Int]
            let parts: [String: [Int]]
        }

        private let data: Data, start: Int, parts: [String: [Int]]
        private let hairColors, hatColors: [Int]
        private let hairPalette, hairFinish, hatPalette: Data

        init?(_ data: Data) {
            guard let (start, header) = StudioWearablePresets.header(data),
                  let index = try? JSONDecoder().decode(Index.self, from: header),
                  let hair = StudioWearablePresets.decompress(data, at: start, entry: index.parts["hairPalette"]),
                  let finish = StudioWearablePresets.decompress(data, at: start, entry: index.parts["hairFinish"]),
                  let hat = StudioWearablePresets.decompress(data, at: start, entry: index.parts["hatPalette"])
            else { return nil }
            self.data = data
            self.start = start
            parts = index.parts
            hairColors = index.hairColors
            hatColors = index.hatColors
            hairPalette = hair
            hairFinish = finish
            hatPalette = hat
        }

        private func entry(_ key: String) -> Data? {
            StudioWearablePresets.decompress(data, at: start, entry: parts[key])
        }

        func hair(_ colors: inout Data, key: String, setting: StudioWearableDye.Setting,
                  highlight: StudioWearableDye.Highlight?) -> Bool {
            guard let coefficients = entry(key), let swatch = hairColors.firstIndex(of: setting.color) else { return false }
            let accent = highlight?.pigment
            let accentIndex = accent.flatMap { hairColors.firstIndex(of: $0.color) }
            guard accent == nil || accentIndex != nil else { return false }
            let masks = highlight == nil ? nil : entry("m" + key.dropFirst())
            return StudioWearableDye.hair(&colors, coefficients: coefficients, setting: setting, colorIndex: swatch,
                                          accent: accent, accentIndex: accentIndex, technique: (highlight?.technique ?? 2) - 2,
                                          masks: masks, pigments: hairPalette, finishes: hairFinish)
        }

        func hat(_ colors: inout Data, key: String, regions: Data, dye: StudioWearableDye.Hat) -> Bool? {
            let indices = dye.slots.compactMap { hatColors.firstIndex(of: $0.color) }
            return StudioWearableDye.hat(&colors, coefficients: entry(key), regions: regions,
                                         settings: dye.slots, colorIndices: indices, palette: hatPalette)
        }

        func scalp(_ colors: inout Data, key: String, original: Data, setting: StudioWearableDye.Setting) -> Bool? {
            guard let swatch = hairColors.firstIndex(of: setting.color) else { return nil }
            return StudioWearableDye.scalp(&colors, skin: original, coefficients: entry(key), setting: setting,
                                            colorIndex: swatch, pigments: hairPalette)
        }
    }

    static let appearanceFields: Set<String> = [
        "Hairstyle/Style", "Hairstyle/Base color", "Hairstyle/Base shade",
        "Hairstyle/Color mode", "Hairstyle/Highlight style", "Hairstyle/Highlight color", "Hairstyle/Highlight shade",
        "Headwear/Style", "Headwear/Main color", "Headwear/Main shade", "Headwear/Color mode",
        "Headwear/Second color", "Headwear/Second shade", "Headwear/Third color", "Headwear/Third shade"
    ]

    static func needsExactRefinement(_ packet: Data) -> Bool {
        struct Refinement: Decodable { let wearableNeedsExactRefinement: Bool? }
        return (try? PropertyListDecoder().decode(Refinement.self, from: packet))?.wearableNeedsExactRefinement == true
    }

    private static let defaultTone = [0.84, 0.57, 0.14]
    private static let basicData = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh").flatMap {
        try? Data(contentsOf: $0, options: .mappedIfSafe)
    }
    private static let canonicalDetail: [String: Data] = {
        guard let basicData,
              let packet = (try? PropertyListSerialization.propertyList(from: basicData, format: nil)) as? [String: Any]
        else { return [:] }
        return ["detailUVs", "faceDetailUVs", "detailTexture"].reduce(into: [:]) { result, key in
            result[key] = packet[key] as? Data
        }
    }()
    private static let bundled: Self? = {
        func resource(_ name: String) -> Data? {
            Bundle.module.url(forResource: name, withExtension: "lumapack").flatMap {
                try? Data(contentsOf: $0, options: .mappedIfSafe)
            }
        }
        guard let data = resource("LumaWearables") else { return nil }
        return Self(data, shadows: resource("LumaWearableShadows"), dyes: resource("LumaWearableDyes"))
    }()

    private let archive: Data
    private let payloadStart: Int
    private let manifest: Manifest
    private let shadows: ShadowArchive?
    private let dyes: DyeArchive?

    private static func header(_ data: Data) -> (Int, Data)? {
        let headerSize = 12
        guard data.count >= headerSize, data.starts(with: "LUMAWER1".utf8) else { return nil }
        let manifestSize = data.withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        }
        guard manifestSize <= min(data.count - headerSize, 2_000_000) else { return nil }
        let start = headerSize + manifestSize
        let range = (data.startIndex + headerSize)..<(data.startIndex + start)
        return (start, Data(data[range]))
    }

    init?(_ data: Data, shadows: Data? = nil, dyes: Data? = nil) {
        guard let (start, header) = Self.header(data),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: header),
              !manifest.hair.isEmpty, !manifest.hats.isEmpty, manifest.hats.count == manifest.hairModes.count,
              manifest.hats.count == manifest.smallEars.count, manifest.fits.count == manifest.hats.count,
              manifest.fits.allSatisfy({ $0.count == manifest.hair.count }),
              manifest.cameraOrigin.count == 3, manifest.viewAxis.count == 3 else { return nil }
        archive = data
        payloadStart = start
        self.manifest = manifest
        self.shadows = shadows.flatMap(ShadowArchive.init)
        self.dyes = dyes.flatMap(DyeArchive.init)
    }

    @concurrent static func packet(for request: StudioRequest) async -> Data? {
        guard request.skin == 12, request.shade == 0, request.tone == defaultTone else { return nil }
        return await packetForDefaultComplexion(for: request)
    }

    @concurrent static func packetForDefaultComplexion(for request: StudioRequest) async -> Data? {
        guard request.mesh, request.rig, !request.usdz, !request.body, !request.previewOnly,
              request.pose == "Neutral",
              request.values.keys.allSatisfy(appearanceFields.contains),
              let bank = bundled, let bald = bank.manifest.hair.last, let noHat = bank.manifest.hats.first,
              let hair = Int(exactly: request.values["Hairstyle/Style"] ?? Double(bald)),
              let hat = Int(exactly: request.values["Headwear/Style"] ?? Double(noHat)),
              let hatIndex = bank.manifest.hats.firstIndex(of: hat) else { return nil }

        var baseRequest = request
        baseRequest.values = bank.manifest.smallEars[hatIndex] == 1
            ? ["Ears/Shape": Double(bank.manifest.smallEarChoice)] : [:]
        let fittedBase = baseRequest.values.isEmpty ? basicData : nil
        guard let base = fittedBase ?? StudioCompiledPresets.packetForDefaultComplexion(for: baseRequest) else { return nil }
        if hair == bald && hat == noHat { return base }
        func setting(_ prefix: String, fallback: StudioWearableDye.Setting) -> StudioWearableDye.Setting? {
            let shade = request.values[prefix + " shade"] ?? fallback.shade
            guard shade.isFinite,
                  let color = Int(exactly: request.values[prefix + " color"] ?? Double(fallback.color))
            else { return nil }
            return .init(color: color, shade: shade)
        }
        guard let hairDye = setting("Hairstyle/Base", fallback: .defaultHair),
              let main = setting("Headwear/Main", fallback: .defaultHat) else { return nil }
        var highlight: StudioWearableDye.Highlight?
        if request.values["Hairstyle/Color mode"] == 3 {
            guard let pigment = setting("Hairstyle/Highlight", fallback: .defaultHair),
                  let technique = Int(exactly: request.values["Hairstyle/Highlight style"] ?? 2)
            else { return nil }
            highlight = .init(pigment: pigment, technique: technique)
        }
        var second: StudioWearableDye.Setting?, third: StudioWearableDye.Setting?
        if request.values["Headwear/Color mode"] == 3 {
            guard let trim = setting("Headwear/Second", fallback: .init(color: 3, shade: -0.5)),
                  let thirdDye = setting("Headwear/Third", fallback: .init(color: 3, shade: 0.5)) else { return nil }
            second = trim
            third = thirdDye
        }
        return bank.assemble(base: base, hairstyle: hair, headwear: hat,
                             hairDye: hairDye, hatDye: main, highlight: highlight,
                             hatSlots: .init(main: main, second: second, third: third))
    }

    func assemble(base: Data, hairstyle hair: Int, headwear hat: Int,
                  hairDye: StudioWearableDye.Setting = .defaultHair,
                  hatDye: StudioWearableDye.Setting = .defaultHat,
                  highlight: StudioWearableDye.Highlight? = nil,
                  hatSlots: StudioWearableDye.Hat? = nil) -> Data? {
        guard let hairIndex = manifest.hair.firstIndex(of: hair),
              let hatIndex = manifest.hats.firstIndex(of: hat),
              manifest.capturedHair.contains(hair) || hair == manifest.hair.last,
              manifest.capturedHats.contains(hat) || hatIndex == 0,
              var packet = (try? PropertyListSerialization.propertyList(from: base, format: nil)) as? [String: Any],
              var points = packet["vertices"] as? Data, var colors = packet["colors"] as? Data,
              let meshIndices = packet["indices"] as? Data, let opaque = packet["opaqueIndexCount"] as? Int,
              points.count.isMultiple(of: 16), points.count > 0, points.count == colors.count,
              opaque >= 0, opaque <= meshIndices.count / 4,
              packet["headIndexCount"] as? Int == opaque else { return nil }

        var solid = Data(meshIndices.prefix(opaque * 4))
        var transparent = Data(meshIndices.dropFirst(opaque * 4))
        var regions = Data(count: points.count / 16)
        var detail = [String: Data]()
        for field in ["detailUVs", "faceDetailUVs"] {
            if let data = (packet[field] as? Data) ?? Self.canonicalDetail[field], data.count == points.count / 2 {
                detail[field] = data
            }
        }
        if packet["detailTexture"] == nil, let texture = Self.canonicalDetail["detailTexture"] {
            packet["detailTexture"] = texture
        }
        let mode = manifest.hairModes[hatIndex]
        let hairKey = "h:\(hair):\(mode)"
        let hatKey = "w:\(hat):\(manifest.fits[hatIndex][hairIndex])"
        let hatSlots = hatSlots ?? .init(main: hatDye, second: nil, third: nil)
        var requiresExact = false
        if mode != 3, manifest.scalp.contains(hair) {
            let scalpKey = "s:\(hair):\(hatIndex == 0 ? 0 : 1)"
            guard var scalp = decompress(scalpKey),
                  scalp.count == colors.count else { return nil }
            if hairDye != .defaultHair {
                guard let approximate = dyes?.scalp(&scalp, key: scalpKey, original: colors, setting: hairDye)
                else { return nil }
                requiresExact = approximate
            }
            colors = scalp
        }
        let shadow = hatIndex == 0 ? nil : shadows?.field(hatKey)
        if let shadow { Self.shade(&colors, by: shadow.base) }

        var keys: [String] = []
        if mode != 3, hair != manifest.hair.last, !manifest.scalp.contains(hair) { keys.append(hairKey) }
        if hatIndex != 0 { keys.append(hatKey) }
        var loaded: [(key: String, part: Part, topology: Topology)] = []
        for key in keys {
            guard let data = decompress(key),
                  let part = try? PropertyListDecoder().decode(Part.self, from: data),
                  let topology = topology(for: part), part.isValid(with: topology) else { return nil }
            loaded.append((key, part, topology))
        }
        let hatPart = loaded.first { $0.key == hatKey }
        for (key, part, topology) in loaded {
            guard let offset = UInt32(exactly: points.count / 16) else { return nil }
            points.append(part.vertices)
            var pigment = part.colors
            let isHair = key == hairKey
            if !isHair, !Self.retainedFractureHeadwear.contains(hat) {
                packet["fractureHeadwearRange"] = [Int(offset), part.count]
            }
            if isHair && (hairDye != .defaultHair || highlight != nil) {
                guard dyes?.hair(&pigment, key: key, setting: hairDye, highlight: highlight) == true else { return nil }
            } else if !isHair && !hatSlots.isNeutral {
                guard let approximate = dyes?.hat(&pigment, key: key, regions: topology.regions, dye: hatSlots)
                else { return nil }
                requiresExact = requiresExact || approximate
            }
            if !isHair, let shadow { Self.shade(&pigment, by: shadow.hat) }
            if isHair, let hatPart,
               let field = StudioWearableShadow.hair(part.vertices, indices: topology.indices,
                                                     under: hatPart.part.vertices, indices: hatPart.topology.indices) {
                Self.shade(&pigment, count: field.count) { field[$0] }
            }
            colors.append(pigment)
            regions.append(topology.regions)
            if !detail.isEmpty {
                let hiddenUV = [Float](repeating: -1, count: part.count * 2)
                let hidden = hiddenUV.withUnsafeBytes { Data($0) }
                for key in Array(detail.keys) { detail[key]?.append(hidden) }
            }
            let indices = Self.reindex(topology.indices, offset: offset)
            solid.append(indices.prefix(topology.opaqueCount * 4))
            transparent.append(indices.dropFirst(topology.opaqueCount * 4))
        }

        if hatIndex == 0 {
            guard let projection = manifest.frames[String(hair)], projection.count == 16 else { return nil }
            packet["matrix"] = projection.withUnsafeBytes { Data($0) }
        } else {
            guard let frames = decompress("wornFrames") else { return nil }
            let offset = (hairIndex * manifest.hats.count + hatIndex) * 64
            guard offset + 64 <= frames.count else { return nil }
            packet["matrix"] = Data(frames[offset..<offset + 64])
        }
        packet["vertices"] = points
        packet["colors"] = colors
        packet["indices"] = solid + transparent
        packet["headIndexCount"] = solid.count / 4
        packet["opaqueIndexCount"] = solid.count / 4
        packet["headTransparentIndexCount"] = transparent.count / 4
        packet["wearableRegions"] = regions
        packet["wearableSmallEars"] = manifest.smallEars[hatIndex] == 1
        if requiresExact { packet["wearableNeedsExactRefinement"] = true }
        packet["orbitCenter"] = orbitCenter(points)
        for (field, value) in detail { packet[field] = value }
        return try? PropertyListSerialization.data(fromPropertyList: packet, format: .binary, options: 0)
    }

    private func orbitCenter(_ points: Data) -> Data {
        let box = points.withUnsafeBytes { bytes in
            var minimum = SIMD3<Float>(repeating: .infinity), maximum = -minimum
            for position in stride(from: 0, to: bytes.count, by: 16) {
                let point = bytes.loadUnaligned(fromByteOffset: position, as: SIMD4<Float>.self)
                let xyz = SIMD3(point.x, point.y, point.z)
                minimum = simd_min(minimum, xyz)
                maximum = simd_max(maximum, xyz)
            }
            return (minimum + maximum) * 0.5
        }
        let origin = SIMD3(manifest.cameraOrigin[0], manifest.cameraOrigin[1], manifest.cameraOrigin[2])
        let axis = SIMD3(manifest.viewAxis[0], manifest.viewAxis[1], manifest.viewAxis[2])
        let center = origin + axis * simd_dot(axis, box - origin)
        return [center.x, center.y, center.z].withUnsafeBytes { Data($0) }
    }

    private func topology(for part: Part) -> Topology? {
        if let reference = part.topology, let data = decompress(reference) {
            return try? PropertyListDecoder().decode(Topology.self, from: data)
        }
        guard let indices = part.indices, let regions = part.regions, let opaqueCount = part.opaqueCount else { return nil }
        return Topology(indices: indices, regions: regions, opaqueCount: opaqueCount)
    }

    private static func reindex(_ data: Data, offset: UInt32) -> Data {
        var result = data
        result.withUnsafeMutableBytes { raw in
            let values = raw.bindMemory(to: UInt32.self)
            for i in values.indices {
                values[i] = (UInt32(littleEndian: values[i]) &+ offset).littleEndian
            }
        }
        return result
    }

    private static func shade(_ colors: inout Data, by weights: Data) {
        guard colors.count == weights.count * 8 else { return }
        weights.withUnsafeBytes { (factors: UnsafeRawBufferPointer) in
            let factors = factors.bindMemory(to: UInt16.self)
            shade(&colors, count: factors.count) { StudioWearableDye.half(factors[$0]) }
        }
    }

    private static func shade(_ colors: inout Data, count: Int, weight: (Int) -> Float) {
        guard colors.count == count * 16 else { return }
        let response = SIMD3<Float>(0.7042, 0.7934, 0.8648)
        let pigment = SIMD3<Float>(-0.0365, -0.1315, -0.2134)
        colors.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
            let pixels = pixels.bindMemory(to: SIMD4<Float>.self)
            for i in pixels.indices {
                let amount = weight(i)
                guard amount != 0 else { continue }
                let pixel = pixels[i]
                let rgb = SIMD3(pixel.x, pixel.y, pixel.z)
                let positive = simd_max(.zero, rgb)
                let root = SIMD3(positive.x.squareRoot(), positive.y.squareRoot(), positive.z.squareRoot())
                let transmission = 1 - amount * (response + pigment * root)
                pixels[i] = SIMD4(rgb * transmission, pixel.w)
            }
        }
    }

    private func decompress(_ key: String) -> Data? {
        Self.decompress(archive, at: payloadStart, entry: manifest.parts[key])
    }

    private static func decompress(_ archive: Data, at payloadStart: Int, entry: [Int]?) -> Data? {
        guard let info = entry, info.count == 3 else { return nil }
        let (offset, count, size) = (info[0], info[1], info[2])
        guard offset >= 0, offset <= archive.count - payloadStart, count > 0,
              count <= archive.count - payloadStart - offset, (1...50_000_000).contains(size) else { return nil }
        var output = Data(count: size + 1)
        let length = archive.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!.advanced(by: payloadStart + offset),
                                          count, nil, COMPRESSION_ZLIB)
            }
        }
        guard length == size else { return nil }
        output.removeLast()
        return output
    }
}
