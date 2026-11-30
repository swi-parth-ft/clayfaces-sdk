import ImageIO
import MetalKit
import QuartzCore
import simd
import SwiftUI

private nonisolated struct StudioMeshPacket: Decodable {
    let vertices, indices, matrix, orbitCenter, colors: Data
    let rig: [String: Data]
    let opaqueIndexCount: Int
    let headIndexCount, headTransparentIndexCount: Int?
    let notchHeadVertexCount: Int?
    let notchHeadHeightFraction: Float?
    let fractureHeadwearRange: [Int]?
    let upperFangsRange: [Int]?
    let upperFangTips: Data?
    let notchActionVertices, notchLipPoint, notchArmSkinColor: Data?
    let pigmentSources: Data?
    let oralSourceIDs: Data?
    let tongueSourceIDs: Data?
    let eyelashSection: [Int]?
    let eyelashMarkers: Data?
    let detailUVs, detailTexture: Data?
    let faceDetailUVs: Data?
    let faceDetailLight: Bool?
    let lensVertices: Data?
    let fabricCoordinates, fabricDyes: Data?
    let fabricTexture: String?
    let fabricStart: Int?
}

private nonisolated struct StudioLegacyEyeLayout {
    let vertices, colors, uv: Data

    init?(_ base: StudioMeshPacket) {
        guard let uv = base.detailUVs, let sources = base.pigmentSources,
              uv.count.isMultiple(of: 8), sources.count.isMultiple(of: 4) else { return nil }
        let first = sources.count / 4
        let count = uv.withUnsafeBytes { bytes in
            stride(from: first * 8, to: uv.count, by: 8).prefix {
                bytes.loadUnaligned(fromByteOffset: $0, as: Float.self) >= 0
            }.count
        }
        guard count > 0, first + count <= base.vertices.count / 16, first + count <= base.colors.count / 16 else { return nil }
        let range = (16 * first)..<(16 * (first + count))
        vertices = base.vertices.subdata(in: range)
        colors = base.colors.subdata(in: range)
        self.uv = uv.subdata(in: (8 * first)..<(8 * (first + count)))
    }

    func coordinates(for packet: StudioMeshPacket, vertexCount: Int) -> Data? {
        guard let sources = packet.pigmentSources, sources.count.isMultiple(of: 4) else { return nil }
        let start = sources.count / 4
        let end = start + vertices.count / 16
        guard end <= vertexCount else { return nil }
        let range = (16 * start)..<(16 * end)
        // Reuse UVs only when both eye geometry and fitted lighting are unchanged.
        guard packet.vertices[range].elementsEqual(vertices), packet.colors[range].elementsEqual(colors) else { return nil }
        var missing = [SIMD2<Float>](repeating: SIMD2(repeating: -1), count: vertexCount)
        missing.withUnsafeMutableBytes { destination in
            _ = uv.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: destination[(8 * start)..<(8 * end)]))
        }
        return missing.withUnsafeBytes { Data($0) }
    }
}

// Buffers are fully populated before publication and stay read-only while drawing.
nonisolated final class StudioSurface: @unchecked Sendable {
    fileprivate struct Detail {
        let coordinates: MTLBuffer
        let texture: MTLTexture

        static func loadTexture(_ image: Data, device: MTLDevice, sRGB: Bool = true) -> MTLTexture? {
            try? MTKTextureLoader(device: device).newTexture(data: image, options: [
                .SRGB: sRGB,
                .origin: MTKTextureLoader.Origin.bottomLeft.rawValue,
                .generateMipmaps: true
            ])
        }
    }

    fileprivate struct RecoloredEyes {
        let texture: MTLTexture
        let activeSides: UInt32
    }

    fileprivate struct Fabric {
        let detail: Detail
        let start: UInt32
        let count: UInt32
        let dyes: Data
    }

    @concurrent static func load(_ data: Data, renderer: StudioGPU) async throws -> StudioSurface {
        try Task.checkCancellation()
        return try StudioSurface(data, renderer: renderer)
    }
    fileprivate let vertices, indices, colors, influenceOffsets, influences: MTLBuffer
    let indexCount, opaqueIndexCount, headIndexCount, headTransparentIndexCount: Int
    fileprivate let notchHeadVertexCount: UInt32
    fileprivate let fractureHeadwearRange: SIMD2<UInt32>
    fileprivate let upperFangs: MTLBuffer?
    fileprivate let notchActionVertices: MTLBuffer?
    fileprivate let notchArmSkinColor: SIMD4<Float>
    fileprivate let notchSkull: (crown: SIMD3<Float>, chin: SIMD3<Float>, skinIndex: Int?)
    let notchLipPoint: SIMD3<Float>
    private let lipDisplacements: [String: SIMD3<Float>]
    private let crownDisplacements, chinDisplacements: [String: SIMD3<Float>]
    static let expressionHeadFraction: Float = 0.40

    /// Crown and chin in the unit square of the unposed portrait rendered by StudioPortrait.
    var portraitSkull: SIMD4<Float> {
        let unit = CGSize(width: 1, height: 1)
        let crown = projectedPoint(notchSkull.crown, in: unit)
        let chin = projectedPoint(notchSkull.chin, in: unit)
        return SIMD4(Float(crown.x), Float(crown.y), Float(chin.x), Float(chin.y))
    }

    private func posedHeadLandmark(_ point: SIMD3<Float>, upperBody: StudioUpperBodyPose?) -> SIMD3<Float> {
        guard let upperBody else { return point }
        let neck = SIMD3<Float>(0, 0, -0.20)
        return neck + upperBody.rotation.act(point - neck) + upperBody.breath * SIMD3(0, -0.0025, 0.0055)
    }

    func posedSkullCenter(upperBody: StudioUpperBodyPose?) -> SIMD3<Float> {
        posedHeadLandmark((notchSkull.crown + notchSkull.chin) * 0.5, upperBody: upperBody)
    }

    /// The square viewport for an expression circle, in top-left stage texture coordinates.
    /// Track the posed skull center. Size from the unturned skull in the same camera so that
    /// nodding, turning, and foreground effects never change the framing scale.
    func expressionHeadCrop(camera: LumaStageCamera, upperBody: StudioUpperBodyPose?,
                            weights: [String: Float]) -> SIMD4<Float> {
        let facialCrown = Self.morphedPoint(notchSkull.crown, deltas: crownDisplacements, weights: weights)
        let facialChin = Self.morphedPoint(notchSkull.chin, deltas: chinDisplacements, weights: weights)
        let crown = camera.screen(posedHeadLandmark(facialCrown, upperBody: upperBody))
        let chin = camera.screen(posedHeadLandmark(facialChin, upperBody: upperBody))
        let headLength = simd_distance(camera.screen(notchSkull.crown), camera.screen(notchSkull.chin))
        let diameter = max(1, headLength / Self.expressionHeadFraction)
        let size = SIMD2(Float(camera.size.width), Float(camera.size.height))
        let origin = (0.5 * (crown + chin) - SIMD2(repeating: diameter / 2)) / size
        return SIMD4(origin.x, origin.y, diameter / size.x, diameter / size.y)
    }

    func stickerFrame(_ sticker: String, camera: LumaStageCamera, upperBody: StudioUpperBodyPose?,
                     weights: [String: Float]) -> (center: SIMD2<Float>, height: Float, lip: SIMD4<Float>) {
        let crown = camera.screen(posedHeadLandmark(notchSkull.crown, upperBody: upperBody))
        let chin = camera.screen(posedHeadLandmark(notchSkull.chin, upperBody: upperBody))
        let lip = camera.head * SIMD4(posedHeadLandmark(posedLipPoint(weights), upperBody: upperBody), 1)
        let height = abs(crown.y - chin.y)
        var center = (crown + chin) * 0.5
        // Leave space between the fracture and Luma's raised brows.
        if sticker == "exploding_head" { center.y -= height * 0.085 }
        return (center, height, lip)
    }

    func posedLipPoint(_ weights: [String: Float]) -> SIMD3<Float> {
        Self.morphedPoint(notchLipPoint, deltas: lipDisplacements, weights: weights)
    }

    private static func morphedPoint(_ base: SIMD3<Float>, deltas: [String: SIMD3<Float>],
                                     weights: [String: Float]) -> SIMD3<Float> {
        deltas.reduce(into: base) { point, channel in
            point += channel.value * min(1, max(0, weights[channel.key] ?? 0))
        }
    }
    let notchHeadHeightFraction: CGFloat?
    let matrix: simd_float4x4
    private let inverseMatrix: simd_float4x4
    fileprivate let orbitCenter: SIMD3<Float>
    fileprivate let cameraRotation: simd_quatf
    fileprivate let detail: Detail?
    fileprivate let faceDetail: Detail?
    fileprivate let lensMask: MTLBuffer?
    fileprivate let oralGains: MTLBuffer?
    fileprivate let eyelids: MTLBuffer?
    fileprivate let fabric: Fabric?
    fileprivate let recoloredEyes: RecoloredEyes?
    let controls: [String]
    fileprivate let squintChannels: SIMD4<UInt16>
    let vertexCount: Int
    let pigmentSources: Data?

    var exportEyeUVs: UnsafeBufferPointer<SIMD2<Float>>? {
        detail.map { UnsafeBufferPointer(start: $0.coordinates.contents().assumingMemoryBound(to: SIMD2<Float>.self), count: vertexCount) }
    }

    func exportArrays() -> (indices: [UInt32], positions: [SIMD4<Float>], targets: [[SIMD3<Float>]]) {
        let order = Array(UnsafeBufferPointer(start: indices.contents().assumingMemoryBound(to: UInt32.self), count: indexCount))
        let points = Array(UnsafeBufferPointer(start: vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: vertexCount))
        let offsets = influenceOffsets.contents().assumingMemoryBound(to: UInt32.self)
        let values = influences.contents().assumingMemoryBound(to: SIMD4<UInt16>.self)
        var targets = controls.map { _ in [SIMD3<Float>](repeating: .zero, count: vertexCount) }
        if !controls.isEmpty {
            for vertex in 0..<vertexCount {
                for i in offsets[vertex]..<offsets[vertex+1] {
                    let v = values[Int(i)]
                    targets[Int(v.w)][vertex] += SIMD3(Float(Float16(bitPattern: v.x)), Float(Float16(bitPattern: v.y)), Float(Float16(bitPattern: v.z)))
                }
            }
        }
        return (order, points, targets)
    }

    /// Project a point using the same forward-facing fit as the Metal viewport.
    func projectedPoint(_ point: SIMD3<Float>, in viewport: CGSize) -> CGPoint {
        let p = matrix * SIMD4(point, 1)
        let extent = min(viewport.width, viewport.height) * 0.5
        return CGPoint(x: viewport.width * 0.5 + CGFloat(p.x / p.w) * extent,
                       y: viewport.height * 0.5 - CGFloat(p.y / p.w) * extent)
    }

    /// Unproject a viewport point in the plane of the supplied reference's camera depth.
    func worldPoint(at screen: CGPoint, depthOf point: SIMD3<Float>, in viewport: CGSize) -> SIMD3<Float> {
        let extent = min(viewport.width, viewport.height) * 0.5
        guard extent > 0 else { return point }
        let p = matrix * SIMD4(point, 1)
        let x = Float((screen.x - viewport.width * 0.5) / extent)
        let y = Float((viewport.height * 0.5 - screen.y) / extent)
        let offset = SIMD4(x * p.w - p.x, y * p.w - p.y, 0, 0)
        let world = SIMD4(point, 1) + inverseMatrix * offset
        guard world.w.isFinite, abs(world.w) > 1e-5 else { return point }
        return SIMD3(world.x, world.y, world.z) / world.w
    }

    init(_ data: Data, renderer: StudioGPU) throws {
        let packet = try PropertyListDecoder().decode(StudioMeshPacket.self, from: data)
        let device = renderer.device
        guard !packet.vertices.isEmpty, packet.vertices.count.isMultiple(of: 16),
              !packet.indices.isEmpty, packet.indices.count.isMultiple(of: 12),
              packet.colors.count == packet.vertices.count,
              packet.matrix.count == MemoryLayout<simd_float4x4>.stride,
              packet.orbitCenter.count == 12 else { throw StudioRenderError.ended }
        let vertexCount = packet.vertices.count / 16
        let indexCount = packet.indices.count / 4
        let validIndices = packet.indices.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 4).allSatisfy {
                bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self) < vertexCount
            }
        }
        guard validIndices, (0...indexCount).contains(packet.opaqueIndexCount),
              packet.opaqueIndexCount.isMultiple(of: 3) else { throw StudioRenderError.ended }
        let (offsets, influences, controls) = try Self.influences(packet.rig, vertexCount: vertexCount)

        let vertexBuffer = try Self.buffer(packet.vertices, device: device)
        vertices = vertexBuffer
        indices = try Self.buffer(packet.indices, device: device)
        colors = try Self.buffer(packet.colors, device: device)
        influenceOffsets = try Self.buffer(offsets, device: device)
        self.influences = try Self.buffer(influences, device: device)
        self.controls = controls
        func weightIndex(_ name: String) -> UInt16 { UInt16((controls.firstIndex(of: name) ?? -1) + 1) }
        squintChannels = SIMD4(weightIndex("eyeSquintLeft"), weightIndex("cheekSquintLeft"),
                              weightIndex("eyeSquintRight"), weightIndex("cheekSquintRight"))
        self.vertexCount = vertexCount
        eyelids = renderer.closedLids?.bind(packet.pigmentSources ?? packet.oralSourceIDs,
                                          eyelashSection: packet.eyelashSection, eyelashMarkers: packet.eyelashMarkers,
                                          vertexCount: vertexCount, device: device)
        oralGains = StudioOralLining.buffer(for: packet.oralSourceIDs ?? packet.pigmentSources,
                                           tongueSourceIDs: packet.tongueSourceIDs,
                                           tongueMotion: packet.rig["Tongue out"],
                                           vertexCount: vertexCount, device: device)
        pigmentSources = packet.pigmentSources.flatMap {
            !$0.isEmpty && $0.count.isMultiple(of: 4) && $0.count / 4 <= vertexCount ? $0 : nil
        }
        self.indexCount = indexCount
        headIndexCount = packet.headIndexCount ?? packet.opaqueIndexCount
        headTransparentIndexCount = packet.headTransparentIndexCount ?? (indexCount - packet.opaqueIndexCount)
        opaqueIndexCount = packet.opaqueIndexCount
        let headCount = min(vertexCount, max(0, packet.notchHeadVertexCount ?? 0))
        notchHeadVertexCount = UInt32(clamping: headCount)
        if let range = packet.fractureHeadwearRange, range.count == 2,
           (0...headCount).contains(range[0]), (0...(headCount - range[0])).contains(range[1]) {
            fractureHeadwearRange = SIMD2(UInt32(range[0]), UInt32(range[1]))
        } else {
            fractureHeadwearRange = .zero
        }
        if let range = packet.upperFangsRange, range.count == 2,
           (0...vertexCount).contains(range[0]), range[1] > 0, range[1] <= vertexCount - range[0] {
            let header = SIMD2(UInt32(range[0]), UInt32(range[1]))
            var data = withUnsafeBytes(of: header) { Data($0) }
            let tipBytes = range[1] * MemoryLayout<Float16>.stride
            data.append(packet.upperFangTips.flatMap { $0.count == tipBytes ? $0 : nil } ?? Data(count: tipBytes))
            upperFangs = try? Self.buffer(data, device: device)
        } else {
            upperFangs = nil
        }
        let sourceIDs = packet.oralSourceIDs ?? packet.pigmentSources
        var crown = SIMD3<Float>(0, 0.012, 0.179)
        var chin = SIMD3<Float>(0, -0.115, -0.182)
        var crownIndex, chinIndex: Int?
        sourceIDs?.withUnsafeBytes { ids in
            let points = vertexBuffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
            let landmarkCount = packet.notchHeadVertexCount == nil ? vertexCount : headCount
            for index in 0..<min(landmarkCount, ids.count / 4) {
                let source = ids.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                if source == 18573 {
                    crown = SIMD3(points[index].x, points[index].y, points[index].z)
                    crownIndex = index
                }
                if source == 18415 {
                    chin = SIMD3(points[index].x, points[index].y, points[index].z)
                    chinIndex = index
                }
            }
        }
        notchSkull = (crown, chin, crownIndex)
        let lipSamples = StudioNotchBody.lipVertices(sourceIDs: sourceIDs, headCount: headCount)
        func displacements(for samples: [Int]) -> [String: SIMD3<Float>] {
            var deltas: [String: SIMD3<Float>] = [:]
            for vertex in samples {
                for index in offsets[vertex]..<offsets[vertex + 1] {
                    let v = influences[Int(index)]
                    let delta = SIMD3(Float(Float16(bitPattern: v.x)), Float(Float16(bitPattern: v.y)), Float(Float16(bitPattern: v.z)))
                    deltas[controls[Int(v.w)], default: .zero] += delta / Float(samples.count)
                }
            }
            return deltas
        }
        lipDisplacements = displacements(for: lipSamples)
        crownDisplacements = displacements(for: crownIndex.map { [$0] } ?? [])
        chinDisplacements = displacements(for: chinIndex.map { [$0] } ?? [])
        notchHeadHeightFraction = packet.notchHeadHeightFraction.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil }
        notchActionVertices = packet.notchActionVertices.flatMap { vertices in
            let stride = StudioNotchBody.actionVertexStride
            guard headCount > 0, vertices.count == (vertexCount - headCount) * stride else {
                return nil
            }
            return try? Self.buffer(vertices, device: device)
        }
        notchArmSkinColor = packet.notchArmSkinColor.flatMap { data in
            guard data.count == MemoryLayout<SIMD4<Float>>.stride else { return nil }
            return data.withUnsafeBytes { $0.loadUnaligned(as: SIMD4<Float>.self) }
        } ?? .zero
        notchLipPoint = packet.notchLipPoint.flatMap { data in
            guard data.count == MemoryLayout<SIMD4<Float>>.stride else { return nil }
            let p = data.withUnsafeBytes { $0.loadUnaligned(as: SIMD4<Float>.self) }
            return SIMD3(p.x, p.y, p.z)
        } ?? StudioNotchBody.defaultLipPoint
        matrix = packet.matrix.withUnsafeBytes { $0.loadUnaligned(as: simd_float4x4.self) }
        inverseMatrix = matrix.inverse
        orbitCenter = try Self.center(packet.orbitCenter)
        cameraRotation = try Self.cameraRotation(matrix)
        detail = Self.loadDetail(packet, vertexCount: vertexCount, renderer: renderer)
        let faceTexture = packet.faceDetailLight == true ? renderer.lightFaceDetailTexture : renderer.defaultFaceDetailTexture
        faceDetail = Self.boundDetail(packet.faceDetailUVs, texture: faceTexture,
                                      vertexCount: vertexCount, device: device)
        lensMask = Self.lensMask(packet.lensVertices, vertexCount: vertexCount, device: device)
        fabric = Self.loadFabric(packet, vertexCount: vertexCount, device: device)
        recoloredEyes = nil
    }

    private init(base: StudioSurface, colors: MTLBuffer, recoloredEyes: RecoloredEyes?, faceDetail: Detail?) {
        vertices = base.vertices
        indices = base.indices
        self.colors = colors
        influenceOffsets = base.influenceOffsets
        influences = base.influences
        indexCount = base.indexCount
        headIndexCount = base.headIndexCount
        headTransparentIndexCount = base.headTransparentIndexCount
        opaqueIndexCount = base.opaqueIndexCount
        notchHeadVertexCount = base.notchHeadVertexCount
        fractureHeadwearRange = base.fractureHeadwearRange
        upperFangs = base.upperFangs
        notchHeadHeightFraction = base.notchHeadHeightFraction
        notchActionVertices = base.notchActionVertices
        notchArmSkinColor = base.notchArmSkinColor
        notchSkull = base.notchSkull
        notchLipPoint = base.notchLipPoint
        lipDisplacements = base.lipDisplacements
        crownDisplacements = base.crownDisplacements
        chinDisplacements = base.chinDisplacements
        matrix = base.matrix
        inverseMatrix = base.inverseMatrix
        orbitCenter = base.orbitCenter
        cameraRotation = base.cameraRotation
        detail = base.detail
        lensMask = base.lensMask
        oralGains = base.oralGains
        eyelids = base.eyelids
        fabric = base.fabric
        self.faceDetail = faceDetail
        self.recoloredEyes = recoloredEyes
        controls = base.controls
        squintChannels = base.squintChannels
        vertexCount = base.vertexCount
        pigmentSources = base.pigmentSources
    }

    private static func loadDetail(_ packet: StudioMeshPacket, vertexCount: Int, renderer: StudioGPU) -> Detail? {
        let coordinates = packet.detailUVs ?? renderer.defaultEyeLayout?.coordinates(for: packet, vertexCount: vertexCount)
        guard let coordinates else { return nil }
        let texture = if let image = packet.detailTexture {
            Detail.loadTexture(image, device: renderer.device)
        } else {
            renderer.defaultDetailTexture
        }
        return boundDetail(coordinates, texture: texture, vertexCount: vertexCount, device: renderer.device)
    }

    private static func boundDetail(_ coordinates: Data?, texture: MTLTexture?, vertexCount: Int, device: MTLDevice) -> Detail? {
        guard let texture, let coordinates,
              coordinates.count == vertexCount * MemoryLayout<SIMD2<Float>>.stride,
              let buffer = try? buffer(coordinates, device: device) else { return nil }
        return Detail(coordinates: buffer, texture: texture)
    }

    private static func lensMask(_ indices: Data?, vertexCount: Int, device: MTLDevice) -> MTLBuffer? {
        guard let indices, !indices.isEmpty, indices.count.isMultiple(of: 4) else { return nil }
        var flags = [UInt8](repeating: 0, count: vertexCount)
        indices.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                let id = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                if id < flags.count { flags[id] = 1 }
            }
        }
        return try? buffer(flags, device: device)
    }

    private static func loadFabric(_ packet: StudioMeshPacket, vertexCount: Int, device: MTLDevice) -> Fabric? {
        guard let start = packet.fabricStart, (0...vertexCount).contains(start),
              let coordinates = packet.fabricCoordinates, !coordinates.isEmpty, coordinates.count.isMultiple(of: 16),
              let dyes = packet.fabricDyes, dyes.count == 48,
              let name = packet.fabricTexture, let image = StudioFabric.texture(name),
              coordinates.count / 16 <= vertexCount - start,
              let buffer = try? buffer(coordinates, device: device),
              let texture = Detail.loadTexture(image, device: device) else { return nil }
        return Fabric(detail: Detail(coordinates: buffer, texture: texture),
                      start: UInt32(start), count: UInt32(coordinates.count / 16), dyes: dyes)
    }

    func recolored(vertexCount: Int, renderer: StudioGPU, keepFaceDetail: Bool = true, lightFaceDetail: Bool = false,
                   update: (UnsafeMutableBufferPointer<SIMD4<Float>>) -> Void) throws -> StudioSurface {
        guard colors.length == vertexCount * MemoryLayout<SIMD4<Float>>.stride,
              let buffer = renderer.device.makeBuffer(length: colors.length, options: .storageModeShared) else {
            throw StudioRenderError.ended
        }
        buffer.contents().copyMemory(from: colors.contents(), byteCount: colors.length)
        let pixels = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: vertexCount)
        update(UnsafeMutableBufferPointer(start: pixels, count: vertexCount))
        let faceTexture = lightFaceDetail ? renderer.lightFaceDetailTexture : renderer.defaultFaceDetailTexture
        let face = if keepFaceDetail, let coordinates = faceDetail?.coordinates, let faceTexture {
            Detail(coordinates: coordinates, texture: faceTexture)
        } else {
            nil as Detail?
        }
        return StudioSurface(base: self, colors: buffer, recoloredEyes: recoloredEyes, faceDetail: face)
    }

    func applyingEyePigments(_ selection: StudioEyePigments.Selection, renderer: StudioGPU) -> StudioSurface? {
        if selection.isNeutral {
            return recoloredEyes == nil ? self
                : StudioSurface(base: self, colors: colors, recoloredEyes: nil, faceDetail: faceDetail)
        }
        guard let detail, let texture = renderer.recolorEyes(detail.texture, selection: selection) else { return nil }
        let eyes = RecoloredEyes(texture: texture, activeSides: selection.activeSides)
        return StudioSurface(base: self, colors: colors, recoloredEyes: eyes, faceDetail: faceDetail)
    }

    private static func center(_ data: Data) throws -> SIMD3<Float> {
        let center = data.withUnsafeBytes { bytes in
            SIMD3(
                bytes.loadUnaligned(fromByteOffset: 0, as: Float.self),
                bytes.loadUnaligned(fromByteOffset: 4, as: Float.self),
                bytes.loadUnaligned(fromByteOffset: 8, as: Float.self)
            )
        }
        guard center.x.isFinite, center.y.isFinite, center.z.isFinite else { throw StudioRenderError.ended }
        return center
    }

    private static func cameraRotation(_ matrix: simd_float4x4) throws -> simd_quatf {
        let horizontal = SIMD3(matrix[0].x, matrix[1].x, matrix[2].x)
        let vertical = SIMD3(matrix[0].y, matrix[1].y, matrix[2].y)
        let perspectiveBack = -SIMD3(matrix[0].w, matrix[1].w, matrix[2].w)
        let back = simd_normalize(simd_length_squared(perspectiveBack) > 0 ? perspectiveBack : simd_cross(horizontal, vertical))
        let right = simd_normalize(horizontal - back * simd_dot(back, horizontal))
        let up = simd_cross(back, right)
        guard back.x.isFinite, right.x.isFinite, up.x.isFinite else { throw StudioRenderError.ended }
        return simd_quatf(simd_float3x3(columns: (right, up, back)))
    }

    private static func buffer(_ data: Data, device: MTLDevice) throws -> MTLBuffer {
        try data.withUnsafeBytes { try buffer($0, device: device) }
    }

    private static func buffer<T>(_ data: [T], device: MTLDevice) throws -> MTLBuffer {
        try data.withUnsafeBytes { try buffer($0, device: device) }
    }

    private static func buffer(_ bytes: UnsafeRawBufferPointer, device: MTLDevice) throws -> MTLBuffer {
        guard let address = bytes.baseAddress, !bytes.isEmpty,
              let buffer = device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared) else {
            throw StudioRenderError.ended
        }
        return buffer
    }

    private static func influences(_ rig: [String: Data], vertexCount: Int) throws -> ([UInt32], [SIMD4<UInt16>], [String]) {
        // Reindex Blender's sparse, control-major records so the shader can read
        // each vertex's influences directly without scanning the entire rig.
        let recordSize = 10
        let controls = rig.keys.sorted()
        // Metal's inline uniform buffer holds at most 4,096 bytes.
        guard controls.count < 1024 else { throw StudioRenderError.ended }
        let records = controls.compactMap { rig[$0] }
        var offsets = [UInt32](repeating: 0, count: vertexCount + 1)
        guard !records.isEmpty else { return ([0], [.zero], []) }
        for data in records {
            guard data.count.isMultiple(of: recordSize) else { throw StudioRenderError.ended }
            try data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: recordSize) {
                    let vertex = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    guard vertex < vertexCount else { throw StudioRenderError.ended }
                    offsets[vertex + 1] += 1
                }
            }
        }
        for index in 1...vertexCount { offsets[index] += offsets[index - 1] }
        var next = offsets
        var influences = [SIMD4<UInt16>](repeating: .zero, count: max(1, Int(offsets[vertexCount])))
        for (control, data) in records.enumerated() {
            data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: recordSize) {
                    let vertex = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    influences[Int(next[vertex])] = SIMD4(
                        bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt16.self),
                        bytes.loadUnaligned(fromByteOffset: offset + 6, as: UInt16.self),
                        bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt16.self),
                        UInt16(control)
                    )
                    next[vertex] += 1
                }
            }
        }
        return (offsets, influences, controls)
    }
}

nonisolated enum StudioRenderScene {
    case editor
    case notch(LumaStageFrame)
    var stage: LumaStageFrame? {
        if case .notch(let stage) = self { return stage }
        return nil
    }
}

nonisolated struct StudioUpperBodyPose {
    let rotation: simd_quatf
    let breath: Float
    var actionWrist: SIMD3<Float>? = nil
    var otherActionWrist: SIMD3<Float>? = nil
}

// Pipeline states are immutable. Metal supports concurrent use of devices and queues.
nonisolated final class StudioGPU: @unchecked Sendable {
    static let shared = Task.detached(priority: .userInitiated) { try StudioGPU() }
    static let colorPixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    private struct Pipelines {
        let opaque, translucent: MTLRenderPipelineState
    }

    private struct Uniforms {
        var matrix: simd_float4x4
        var headRotation: SIMD4<Float>
        var forearm: simd_float4x4
        var otherForearm: simd_float4x4
        var armSkinColor: SIMD4<Float>
        var usesDetail: UInt32
        var usesFaceDetail: UInt32
        var cullsLensBacks: UInt32
        var fabricStart: UInt32
        var fabricCount: UInt32
        var movingHeadCount: UInt32
        var breath: Float
        var oralVertexCount: UInt32
        var mouthOpening: Float
        var movingArms: UInt32
        var armLift: SIMD2<Float>
        var tongueExtension: Float
        var upperFangRegistration: Float
        var headClipDelta: simd_float4x4
        var headCount, freeHeadCount: UInt32
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let liveSampleCount: Int
    private let notchHandPipeline: MTLRenderPipelineState
    private let stickerRenderer: LumaStageStickerRenderer?
    private let stickerProps: StudioStickerPropRenderer?
    private let messageBoardRenderer: LumaMessageBoardRenderer
    fileprivate let closedLids: StudioClosedLids?
    private let singleSample, live: Pipelines
    private let depth, depthRead, boardDepth, handInFrontOfBoard: MTLDepthStencilState
    private let emptyDetail: StudioSurface.Detail
    private let eyePigments: StudioEyePigments.Textures?
    private let eyePipeline: MTLComputePipelineState?
    fileprivate let defaultDetailTexture, defaultFaceDetailTexture, lightFaceDetailTexture: MTLTexture?
    fileprivate let defaultEyeLayout: StudioLegacyEyeLayout?
    var hasEyePigments: Bool { eyePigments != nil && eyePipeline != nil }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = (try? device.makeDefaultLibrary(bundle: .module)) else { throw StudioRenderError.render("Metal could not open the avatar viewport.") }
        self.device = device
        self.queue = queue
        let emptyTextureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorPixelFormat,
                                                                             width: 1, height: 1, mipmapped: false)
        emptyTextureDescriptor.usage = .shaderRead
        guard let emptyTexture = device.makeTexture(descriptor: emptyTextureDescriptor),
              let emptyCoordinates = device.makeBuffer(length: StudioNotchBody.actionVertexStride) else {
            throw StudioRenderError.ended
        }
        emptyDetail = StudioSurface.Detail(coordinates: emptyCoordinates, texture: emptyTexture)
        defaultDetailTexture = Bundle.module.url(forResource: "LumaEyeDetail", withExtension: "png")
            .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            .flatMap { StudioSurface.Detail.loadTexture($0, device: device) }
        defaultFaceDetailTexture = Bundle.module.url(forResource: "LumaFaceDetail", withExtension: "png")
            .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            .flatMap { StudioSurface.Detail.loadTexture($0, device: device, sRGB: false) }
        lightFaceDetailTexture = Bundle.module.url(forResource: "LumaFaceDetailFair", withExtension: "png")
            .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            .flatMap { StudioSurface.Detail.loadTexture($0, device: device, sRGB: false) }
        defaultEyeLayout = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh")
            .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            .flatMap { try? PropertyListDecoder().decode(StudioMeshPacket.self, from: $0) }
            .flatMap { StudioLegacyEyeLayout($0) }
        eyePigments = StudioEyePigments.bundled?.textures(device: device)
        eyePipeline = library.makeFunction(name: "studioRecolorIris").flatMap {
            try? device.makeComputePipelineState(function: $0)
        }

        let singleSample = try Self.pipelines(device: device, library: library, sampleCount: 1)
        self.singleSample = singleSample
        var live = singleSample
        var liveSampleCount = 1
        for count in [8, 4, 2] where device.supportsTextureSampleCount(count) {
            if let multisampled = try? Self.pipelines(device: device, library: library, sampleCount: count) {
                live = multisampled
                liveSampleCount = count
                break
            }
        }
        self.live = live
        self.liveSampleCount = liveSampleCount

        let handPipeline = MTLRenderPipelineDescriptor()
        handPipeline.vertexFunction = library.makeFunction(name: "lumaStageHandVertex")
        handPipeline.fragmentFunction = library.makeFunction(name: "lumaStageHandColor")
        handPipeline.rasterSampleCount = liveSampleCount
        handPipeline.depthAttachmentPixelFormat = .depth32Float
        let target = handPipeline.colorAttachments[0]!
        target.pixelFormat = Self.colorPixelFormat
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .sourceAlpha
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.sourceAlphaBlendFactor = .one
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        notchHandPipeline = try device.makeRenderPipelineState(descriptor: handPipeline)
        stickerRenderer = try? LumaStageStickerRenderer(device: device, queue: queue, library: library, samples: liveSampleCount)
        stickerProps = StudioStickerPropRenderer(device: device, library: library, sampleCount: liveSampleCount)
        messageBoardRenderer = try LumaMessageBoardRenderer(device: device, library: library, sampleCount: liveSampleCount)
        closedLids = StudioClosedLids(device: device)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .lessEqual
        depth.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: depth) else { throw StudioRenderError.ended }
        self.depth = state
        depth.isDepthWriteEnabled = false
        guard let depthRead = device.makeDepthStencilState(descriptor: depth) else { throw StudioRenderError.ended }
        self.depthRead = depthRead
        depth.isDepthWriteEnabled = true
        depth.depthCompareFunction = .always
        guard let boardDepth = device.makeDepthStencilState(descriptor: depth) else { throw StudioRenderError.ended }
        self.boardDepth = boardDepth
        depth.depthCompareFunction = .less
        guard let handInFrontOfBoard = device.makeDepthStencilState(descriptor: depth) else { throw StudioRenderError.ended }
        self.handInFrontOfBoard = handInFrontOfBoard
    }

    private static func pipelines(device: MTLDevice, library: MTLLibrary, sampleCount: Int) throws -> Pipelines {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "studioSurfaceVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "studioSurfaceColor")
        descriptor.depthAttachmentPixelFormat = .depth32Float
        descriptor.rasterSampleCount = sampleCount
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = Self.colorPixelFormat
        let opaque = try device.makeRenderPipelineState(descriptor: descriptor)
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let translucent = try device.makeRenderPipelineState(descriptor: descriptor)
        return Pipelines(opaque: opaque, translucent: translucent)
    }

    fileprivate func recolorEyes(_ source: MTLTexture, selection: StudioEyePigments.Selection) -> MTLTexture? {
        guard let eyePigments, let eyePipeline else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: source.width,
                                                                 height: source.height, mipmapped: true)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let result = device.makeTexture(descriptor: descriptor), let command = queue.makeCommandBuffer(),
              let compute = command.makeComputeCommandEncoder() else { return nil }
        var samples = selection.samples
        compute.setComputePipelineState(eyePipeline)
        compute.setTexture(source, index: 0)
        compute.setTexture(eyePigments.pigment, index: 1)
        compute.setTexture(eyePigments.deltas, index: 2)
        compute.setTexture(result, index: 3)
        compute.setBytes(&samples, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        let width = eyePipeline.threadExecutionWidth
        let height = max(1, min(8, eyePipeline.maxTotalThreadsPerThreadgroup / width))
        compute.dispatchThreadgroups(.init(width: (source.width + width - 1) / width,
                                           height: (source.height + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: .init(width: width, height: height, depth: 1))
        compute.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: result)
        blit.endEncoding()
        // Draws share this queue and sample the atlas after its mips are generated.
        command.commit()
        return result
    }

    func draw(
        _ surface: StudioSurface, orientation: simd_quatf, zoom: Float, aspect: Float,
        weights: [String: Float], upperBody: StudioUpperBodyPose? = nil,
        into encoder: MTLRenderCommandEncoder, sampleCount: Int = 1, scene: StudioRenderScene = .editor, pointPerPixel: Float = 1
    ) {
        var rasterOrigin = scene.stage?.rasterOrigin ?? .zero
        encoder.setFragmentBytes(&rasterOrigin, length: MemoryLayout.size(ofValue: rasterOrigin), index: 13)
        (scene.stage?.cornerProfile ?? [0]).withUnsafeBytes { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 11)
        }
        let pipelines = sampleCount == liveSampleCount ? live : singleSample
        let worldRotation = surface.cameraRotation * simd_normalize(orientation) * surface.cameraRotation.inverse
        var orbit = simd_float4x4(worldRotation)
        orbit.columns.3 = SIMD4(surface.orbitCenter - worldRotation.act(surface.orbitCenter), 1)
        let fit = simd_float4x4(diagonal: SIMD4(zoom / max(aspect, 1), zoom * min(aspect, 1), 1, 1))
        let jaw = Self.weight(weights["Jaw open"])
        // Full extension is visible at the sticker's jawOpen value of 0.697753.
        let tongueExposure = min(1, max(0, (jaw - 0.35) / (0.69 - 0.35)))
        let tongueExtension = Self.weight(weights["Tongue out"]) * tongueExposure
        let smile = Self.weight(weights["Smile left"]) + Self.weight(weights["Smile right"])
        let upperFangRegistration = surface.upperFangs == nil ? 0 : min(1, smile / 1.7) * min(1, jaw / 0.42)
        let arm = surface.notchActionVertices.flatMap { _ in
            upperBody?.actionWrist.map { StudioNotchBody.actionArm(toward: $0, side: -1) }
        }
        let otherArm = surface.notchActionVertices.flatMap { _ in
            upperBody?.otherActionWrist.map { StudioNotchBody.actionArm(toward: $0, side: 1) }
        }
        var wateryEyes: Float = 0
        var wateryProjection = matrix_identity_float3x3
        var fracturePose = SIMD4<Float>.zero
        var fractureFrame = SIMD4<Float>.zero
        var fractureProjection = matrix_identity_float3x3
        let stage = scene.stage
        let projection = stage.map { $0.avatarProjection * $0.camera.body } ?? (fit * surface.matrix)
        var bodyMask = stage.map { $0.openingMask(pointsPerPixel: pointPerPixel, visibility: 0) } ?? (window: .zero, top: 0)
        var actorBias = stage?.avatar.maskBias ?? .zero
        var headMask = stage.map { $0.openingMask(pointsPerPixel: pointPerPixel, visibility: $0.allowsHeadOverflow ? $0.headVisibility : 0) } ?? (window: .zero, top: 0)
        let sticker = stage?.stickerEffect
        let stickerStyle = sticker.flatMap { stickerRenderer?.style(for: $0) }
        let skull = surface.notchSkull
        let stickerFrame = stage.flatMap { stage -> (center: SIMD2<Float>, height: Float, lip: SIMD4<Float>)? in
            guard let sticker else { return nil }
            return surface.stickerFrame(sticker.sticker, camera: stage.camera, upperBody: upperBody, weights: weights)
        }
        let fracture = stickerProps?.fracture
        if let stage, let sticker, let (center, height, lip) = stickerFrame, height > 0 {
            let elements = sticker.elements
            if elements.contains(where: { $0.kind == .surface }) {
                let pivot = stage.camera.point(CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)), at: lip.z)
                let group = sticker.groupMatrix(around: pivot)
                for element in elements where element.kind == .surface {
                    let pose = sticker.pose(for: element)
                    guard pose.opacity > 0,
                          let inverse = Self.inverseStickerPlane(
                            group * pose.matrix(around: pivot, unit: height), depth: lip.z, camera: stage.camera
                          ) else { continue }
                    switch element.id {
                    case "watery-eyes":
                        wateryEyes = pose.opacity
                        wateryProjection = inverse
                    case "fracture" where fracture != nil:
                        fracturePose = SIMD4(skull.crown.z, skull.chin.z, pose.opacity, Float(surface.notchHeadVertexCount))
                        fractureFrame = SIMD4(center.x, center.y, height, pose.opacity)
                        fractureProjection = inverse
                    default:
                        break
                    }
                }
            }
        }
        let headClipDelta = stage.map { $0.avatarProjection * ($0.camera.head - $0.camera.body) * orbit } ?? simd_float4x4(diagonal: .zero)
        let freeHeadCount = stage?.allowsHeadOverflow == true ? surface.notchHeadVertexCount : 0
        let fractureMask = fracture?.mask, fractureShadow = fracture?.shadow
        encoder.setFragmentBytes(&bodyMask.window, length: 16, index: 2)
        encoder.setFragmentBytes(&bodyMask.top, length: MemoryLayout<Float>.stride, index: 8)
        encoder.setFragmentBytes(&actorBias, length: MemoryLayout<SIMD2<Float>>.stride, index: 12)
        encoder.setFragmentBytes(&headMask.window, length: 16, index: 9)
        encoder.setFragmentBytes(&headMask.top, length: MemoryLayout<Float>.stride, index: 10)
        encoder.setVertexBytes(&fracturePose, length: MemoryLayout<SIMD4<Float>>.stride, index: 14)
        var fractureHeadwear = surface.fractureHeadwearRange
        encoder.setVertexBytes(&fractureHeadwear, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 15)
        encoder.setVertexBuffer(surface.upperFangs ?? emptyDetail.coordinates, offset: 0, index: 18)
        encoder.setFragmentBytes(&wateryEyes, length: MemoryLayout<Float>.stride, index: 3)
        encoder.setFragmentBytes(&fractureFrame, length: MemoryLayout<SIMD4<Float>>.stride, index: 4)
        var fragmentSampleCount = UInt32(sampleCount)
        encoder.setFragmentBytes(&fragmentSampleCount, length: MemoryLayout<UInt32>.stride, index: 5)
        encoder.setFragmentBytes(&wateryProjection, length: MemoryLayout<simd_float3x3>.stride, index: 6)
        encoder.setFragmentBytes(&fractureProjection, length: MemoryLayout<simd_float3x3>.stride, index: 7)
        encoder.setFragmentTexture(fractureMask ?? emptyDetail.texture, index: 4)
        encoder.setFragmentTexture(fractureShadow ?? emptyDetail.texture, index: 5)
        var uniforms = Uniforms(matrix: projection * orbit,
                                headRotation: upperBody?.rotation.vector ?? SIMD4(0, 0, 0, 1),
                                forearm: arm?.forearm ?? matrix_identity_float4x4,
                                otherForearm: otherArm?.forearm ?? matrix_identity_float4x4,
                                armSkinColor: surface.notchArmSkinColor,
                                usesDetail: surface.detail == nil ? 0 : 1,
                                usesFaceDetail: surface.faceDetail == nil ? 0 : 1,
                                cullsLensBacks: surface.lensMask == nil ? 0 : 1,
                                fabricStart: surface.fabric?.start ?? 0, fabricCount: surface.fabric?.count ?? 0,
                                movingHeadCount: upperBody == nil ? 0 : surface.notchHeadVertexCount,
                                breath: upperBody?.breath ?? 0,
                                oralVertexCount: UInt32((surface.oralGains?.length ?? 0) / MemoryLayout<SIMD4<UInt16>>.stride),
                                mouthOpening: min(1, 8 * jaw + 4 * smile),
                                movingArms: (arm == nil ? 0 : 1) | (otherArm == nil ? 0 : 2),
                                armLift: SIMD2(arm?.lift ?? 0, otherArm?.lift ?? 0),
                                tongueExtension: tongueExtension,
                                upperFangRegistration: upperFangRegistration,
                                headClipDelta: headClipDelta,
                                headCount: surface.notchHeadVertexCount,
                                freeHeadCount: freeHeadCount)
        encoder.setDepthStencilState(depth)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setVertexBuffer(surface.vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)

        var rigWeights: [Float] = [0]
        rigWeights += surface.controls.map {
            $0 == "Tongue out" ? tongueExtension : Self.weight(weights[$0])
        }
        rigWeights[0] = rigWeights.contains { $0 > 0 } ? 1 : 0
        encoder.setRenderPipelineState(pipelines.opaque)
        encoder.setVertexBuffer(surface.colors, offset: 0, index: 2)
        encoder.setVertexBuffer(surface.influenceOffsets, offset: 0, index: 3)
        encoder.setVertexBuffer(surface.influences, offset: 0, index: 4)
        let detail = surface.detail ?? emptyDetail
        encoder.setVertexBuffer(detail.coordinates, offset: 0, index: 6)
        encoder.setFragmentTexture(detail.texture, index: 0)
        let faceDetail = surface.faceDetail ?? emptyDetail
        encoder.setVertexBuffer(faceDetail.coordinates, offset: 0, index: 7)
        encoder.setVertexBuffer(surface.lensMask ?? emptyDetail.coordinates, offset: 0, index: 8)
        encoder.setVertexBuffer(surface.fabric?.detail.coordinates ?? emptyDetail.coordinates, offset: 0, index: 9)
        encoder.setVertexBuffer(surface.oralGains ?? emptyDetail.coordinates, offset: 0, index: 10)
        encoder.setVertexBuffer(surface.notchActionVertices ?? emptyDetail.coordinates, offset: 0, index: 11)
        encoder.setVertexBuffer(surface.eyelids ?? emptyDetail.coordinates, offset: 0, index: 12)
        var blink = SIMD4(Self.weight(weights["Blink left"]), Self.weight(weights["Blink right"]),
                          Float((surface.eyelids?.length ?? 0) / 24), 0)
        encoder.setVertexBytes(&blink, length: 16, index: 13)
        var squints = surface.squintChannels
        encoder.setVertexBytes(&squints, length: 8, index: 16)
        encoder.setFragmentTexture(closedLids?.texture ?? emptyDetail.texture, index: 6)
        encoder.setFragmentTexture(faceDetail.texture, index: 1)
        encoder.setFragmentTexture(surface.recoloredEyes?.texture ?? detail.texture, index: 2)
        encoder.setFragmentTexture(surface.fabric?.detail.texture ?? emptyDetail.texture, index: 3)
        let dyes = surface.fabric?.dyes ?? Data(count: 48)
        dyes.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        var activeSides = surface.recoloredEyes?.activeSides ?? 0
        encoder.setFragmentBytes(&activeSides, length: MemoryLayout<UInt32>.stride, index: 0)
        rigWeights.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 5)
        }
        drawTriangles(surface, from: 0, count: surface.opaqueIndexCount, into: encoder)
        if surface.opaqueIndexCount < surface.indexCount {
            encoder.setRenderPipelineState(pipelines.translucent)
            encoder.setDepthStencilState(depthRead)
            drawTriangles(surface, from: surface.opaqueIndexCount,
                          count: surface.indexCount - surface.opaqueIndexCount, into: encoder)
        }
        if sampleCount == liveSampleCount, let stage, let sticker, let (center, height, lip) = stickerFrame {
            let color = skull.skinIndex.map {
                surface.colors.contents().assumingMemoryBound(to: SIMD4<Float>.self)[$0]
            } ?? SIMD4<Float>(0.84, 0.57, 0.14, 1)
            let props = LumaStageStickerProp.placed(id: sticker.sticker, amount: sticker.weight,
                lip: SIMD3(lip.x, lip.y, lip.z), headCenter: CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)),
                headHeight: CGFloat(height), skin: color, in: stage.camera)
            let groupPivot = stage.camera.point(CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)), at: lip.z)
            let effectClip = headMask.window
            stickerProps?.draw(props, in: stage, groupPivot: groupPivot, clip: effectClip, openingTop: headMask.top, into: encoder)
            if let stickerStyle {
                let opening = CGRect(x: (stage.camera.size.width - stage.width) / 2, y: stage.openingTop,
                                     width: stage.width, height: stage.edge - stage.openingTop)
                stickerRenderer?.draw(style: stickerStyle, effect: sticker, camera: stage.camera, projection: stage.avatarProjection, center: center,
                    headHeight: height, lipDepth: lip.z, skin: SIMD3(color.x, color.y, color.z),
                    nozzle: sticker.hornEmission.flatMap { stickerProps?.nozzle(for: $0, effect: sticker, camera: stage.camera) },
                    clip: effectClip, openingTop: headMask.top, opening: opening, depth: depthRead, into: encoder)
            }
        }
    }

    @MainActor
    func drawMessageBoard(_ stage: LumaStageFrame, pointsPerPixel: Float,
                          into encoder: MTLRenderCommandEncoder) {
        guard let board = stage.messageBoard else { return }
        if board.openingVisibility == 0 && (board.rect.minY > stage.edge || board.rect.maxY < stage.openingTop) { return }

        // The face and glasses are already drawn. Only the visible paper samples
        // replace scene depth. Replay the hands against the paper's actual plane.
        guard messageBoardRenderer.draw(board, in: stage, pointsPerPixel: pointsPerPixel,
                                        depthState: boardDepth, into: encoder) else { return }
        // A strict comparison leaves existing hand pixels outside the paper alone,
        // including fingers seen through glasses or covered by a sticker effect.
        drawHands(stage, pointsPerPixel: pointsPerPixel, depthState: handInFrontOfBoard,
                  excluding: board.gesturingHandIndex, into: encoder)
    }

    func drawHands(_ stage: LumaStageFrame, pointsPerPixel: Float = 1, depthState: MTLDepthStencilState? = nil,
                   excluding excludedIndex: Int? = nil, into encoder: MTLRenderCommandEncoder) {
        var rasterOrigin = stage.rasterOrigin
        encoder.setFragmentBytes(&rasterOrigin, length: MemoryLayout.size(ofValue: rasterOrigin), index: 13)
        stage.cornerProfile.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 11)
        }
        encoder.setDepthStencilState(depthState ?? depth)
        encoder.setCullMode(.none)
        var projection = stage.avatarProjection
        encoder.setVertexBytes(&projection, length: 64, index: 3)
        encoder.setRenderPipelineState(notchHandPipeline)
        for (index, hand) in stage.hands.enumerated() where index != excludedIndex {
            let placement = hand.maskPlacement.map { stage.avatar.placing($0) } ?? stage.avatar
            var lip = stage.openingMask(pointsPerPixel: pointsPerPixel, visibility: 0, transform: placement)
            lip.window.w += 1
            encoder.setFragmentBytes(&lip.window, length: 16, index: 5)
            encoder.setFragmentBytes(&lip.top, length: MemoryLayout<Float>.stride, index: 6)
            var mask = stage.openingMask(pointsPerPixel: pointsPerPixel, visibility: hand.phaseVisibility.x, transform: placement)
            if mask.window.z != 0 { mask.window.w += hand.fingerRelease }
            encoder.setFragmentBytes(&mask.window, length: 16, index: 2)
            encoder.setFragmentBytes(&mask.top, length: MemoryLayout<Float>.stride, index: 3)
            var skin = hand.skin, sill = hand.sill
            let lift = hand.phaseVisibility.y * Float(max(stage.camera.size.width, stage.camera.size.height))
            sill.y -= lift
            sill.z -= lift
            if hand.phaseVisibility.y >= 0.999999 { sill.w = 1 }
            encoder.setFragmentBytes(&skin, length: 16, index: 0)
            encoder.setFragmentBytes(&sill, length: 16, index: 1)
            let radius = max(1, hand.mesh.gripRadius * simd_length(hand.model.columns.0))
            let wrist = stage.camera.project(SIMD4(hand.wrist, 1))
            let grip = stage.camera.project(SIMD4(hand.restingWrist, 1))
            let distance = simd_distance(wrist, grip) / radius
            let proximity = 1 - simd_smoothstep(Float(0.75), 2.0, distance)
            var release = SIMD4(Float(stage.edge) + placement.maskBias.y, lip.window.x, hand.fingerRelease, proximity * hand.rimGrip)
            encoder.setFragmentBytes(&release, length: 16, index: 4)
            var palmRadius = radius / Float(hand.maskPlacement?.scale ?? 1)
            encoder.setFragmentBytes(&palmRadius, length: MemoryLayout<Float>.stride, index: 7)
            var model = hand.model
            var layout = SIMD2(UInt32(hand.mesh.count), UInt32(hand.mesh.poseCount))
            encoder.setVertexBuffer(hand.mesh.vertices, offset: 0, index: 0)
            encoder.setVertexBuffer(hand.mesh.poses, offset: 0, index: 1)
            encoder.setVertexBytes(&model, length: 64, index: 2)
            hand.weights.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 4) }
            encoder.setVertexBytes(&layout, length: MemoryLayout.size(ofValue: layout), index: 5)

            let clip = hand.surface
            let vertices = clip?.vertices ?? hand.mesh.poses
            var first = 0, second = 0, sample = SIMD4<Float>.zero
            if let clip {
                let time = min(1, max(0, clip.progress)) * Float(clip.surface.frameCount - 1)
                first = Int(time)
                second = min(first + 1, clip.surface.frameCount - 1)
                sample = SIMD4(time - Float(first), clip.fitAmount, clip.opticalBlend, 0)
            }
            sample.w = hand.sill.w > 0 && hand.fingerRelease == 0 ? release.w : 0
            let frameBytes = hand.mesh.count * 16
            var clipModel = clip?.model ?? hand.model, lens = clip?.lens ?? .zero
            encoder.setVertexBuffer(vertices, offset: first * frameBytes, index: 6)
            encoder.setVertexBuffer(vertices, offset: second * frameBytes, index: 7)
            encoder.setVertexBytes(&clipModel, length: 64, index: 8)
            encoder.setVertexBytes(&sample, length: 16, index: 9)
            encoder.setVertexBytes(&lens, length: 16, index: 10)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: hand.mesh.indexCount, indexType: .uint32,
                                          indexBuffer: hand.mesh.indices, indexBufferOffset: 0)
        }
    }

    private func drawTriangles(_ surface: StudioSurface, from first: Int, count: Int, into encoder: MTLRenderCommandEncoder) {
        guard count > 0 else { return }
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint32,
                                      indexBuffer: surface.indices, indexBufferOffset: first * MemoryLayout<UInt32>.stride)
    }

    /// Project a stage plane back to the original screen points used by the surface masks.
    private static func inverseStickerPlane(_ transform: simd_float4x4, depth: Float,
                                            camera: LumaStageCamera) -> simd_float3x3? {
        let factor = 1 - depth / camera.distance
        guard factor > 0 else { return nil }
        let projection = camera.projection * transform
        let halfSize = SIMD2(Float(camera.size.width), Float(camera.size.height)) * 0.5
        func screen(_ point: SIMD4<Float>) -> SIMD3<Float> {
            let clip = projection * point
            return SIMD3(halfSize.x * (clip.x + clip.w), halfSize.y * (clip.w - clip.y), clip.w)
        }
        let mapping = simd_float3x3(columns: (
            screen(SIMD4(factor, 0, 0, 0)), screen(SIMD4(0, -factor, 0, 0)),
            screen(SIMD4(camera.point(.zero, at: depth), 1))
        ))
        let determinant = simd_determinant(mapping)
        return determinant.isFinite && abs(determinant) > 1e-6 ? simd_inverse(mapping) : nil
    }

    private static func weight(_ value: Float?) -> Float {
        guard let value, value.isFinite else { return 0 }
        return min(1, max(0, value))
    }
}

#if os(macOS)
final class StudioMetalView: MTKView {
    var stage: LumaStageFrame?
    var upperBody: StudioUpperBodyPose?
    var gpu: StudioGPU?
    var surface: StudioSurface?
    var orientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    var zoom: Float = 1
    var weights: [String: Float] = [:]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard let window else { return }
        let pixels = convertToBacking(bounds).integral.size
        guard pixels.width > 0, pixels.height > 0 else { return }
        if layer?.contentsScale != window.backingScaleFactor {
            layer?.contentsScale = window.backingScaleFactor
        }
        if pixels != drawableSize {
            drawableSize = pixels
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let gpu, surface != nil || stage != nil, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = gpu.queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        let aspect = Float(max(1, drawableSize.width) / max(1, drawableSize.height))
        let pointsPerPixel = Float(bounds.width / max(1, drawableSize.width))
        if let stage {
            gpu.drawHands(stage, pointsPerPixel: pointsPerPixel, into: encoder)
        }
        if let surface {
            gpu.draw(surface, orientation: orientation, zoom: zoom, aspect: aspect, weights: weights,
                     upperBody: upperBody, into: encoder, sampleCount: sampleCount, scene: stage.map(StudioRenderScene.notch) ?? .editor,
                     pointPerPixel: pointsPerPixel)
        }
        if let stage {
            gpu.drawMessageBoard(stage, pointsPerPixel: pointsPerPixel, into: encoder)
        }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}

struct StudioMeshView: NSViewRepresentable {
    let gpu: StudioGPU
    let surface: StudioSurface?
    let orientation: simd_quatf
    let zoom: Double
    var weights: [String: Float] = [:]
    var upperBody: StudioUpperBodyPose?

    var stage: LumaStageFrame?

    func makeNSView(context: Context) -> StudioMetalView {
        let view = StudioMetalView(frame: .zero, device: gpu.device)
        view.gpu = gpu
        view.colorPixelFormat = StudioGPU.colorPixelFormat
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = gpu.liveSampleCount
        view.autoResizeDrawable = false
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.layer?.isOpaque = false
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        return view
    }

    func updateNSView(_ view: StudioMetalView, context: Context) {
        view.stage = stage
        view.surface = surface
        view.orientation = orientation
        view.zoom = Float(zoom)
        view.weights = weights
        view.upperBody = upperBody
        view.needsDisplay = true
    }
}

#endif

nonisolated extension StudioGPU {
    func exportPipeline() throws -> MTLComputePipelineState {
        guard let kernel = (try? device.makeDefaultLibrary(bundle: .module))?.makeFunction(name: "studioExportAtlas") else {
            throw StudioRenderError.missingModel
        }
        return try device.makeComputePipelineState(function: kernel)
    }

    func exportAtlas(_ surface: StudioSurface, indices: ArraySlice<UInt32>, tile: Int, columns: Int,
                     pipeline: MTLComputePipelineState, to url: URL) throws {
        let count = indices.count / 3
        let width = tile * columns, height = tile * ((count + columns - 1) / columns)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderWrite
        guard let texture = device.makeTexture(descriptor: desc),
              let ids = indices.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }),
              let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
        else { throw StudioRenderError.ended }
        let eye = surface.detail ?? emptyDetail, face = surface.faceDetail ?? emptyDetail
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(ids, offset: 0, index: 0)
        encoder.setBuffer(surface.colors, offset: 0, index: 1)
        encoder.setBuffer(eye.coordinates, offset: 0, index: 2)
        encoder.setBuffer(face.coordinates, offset: 0, index: 3)
        encoder.setBuffer(surface.fabric?.detail.coordinates ?? emptyDetail.coordinates, offset: 0, index: 4)
        var atlas = SIMD4(UInt32(tile), UInt32(columns), UInt32(count), surface.recoloredEyes?.activeSides ?? 0)
        var layout = SIMD4<UInt32>(surface.detail == nil ? 0 : 1, surface.faceDetail == nil ? 0 : 1,
                                   surface.fabric?.start ?? 0, surface.fabric?.count ?? 0)
        encoder.setBytes(&atlas, length: 16, index: 5)
        encoder.setBytes(&layout, length: 16, index: 6)
        let dyes = surface.fabric?.dyes ?? Data(count: 48)
        dyes.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 7) }
        encoder.setTexture(eye.texture, index: 0)
        encoder.setTexture(face.texture, index: 1)
        encoder.setTexture(surface.recoloredEyes?.texture ?? eye.texture, index: 2)
        encoder.setTexture(surface.fabric?.detail.texture ?? emptyDetail.texture, index: 3)
        encoder.setTexture(texture, index: 4)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 4, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw StudioRenderError.ended }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    }
}
