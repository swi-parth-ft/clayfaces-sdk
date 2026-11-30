import Foundation
import MetalKit
import simd

nonisolated struct LumaStageStickerProp {
    let id: String
    let origin: SIMD3<Float>
    let scale: Float
    let skin: SIMD4<Float>

    func placement(_ pose: LumaStickerElementPose, pivot: SIMD3<Float>) -> simd_float4x4 {
        var placement = simd_float4x4(diagonal: SIMD4(scale, scale, scale, 1))
        placement[3] = SIMD4(origin, 1)
        return pose.matrix(around: origin + pivot * scale, unit: scale) * placement
    }

    static func placed(id: String, amount: Float, lip: SIMD3<Float>, headCenter: CGPoint,
                       headHeight: CGFloat, skin: SIMD4<Float>, in camera: LumaStageCamera) -> [Self] {
        guard amount.isFinite, amount > 0.001, headHeight.isFinite, headHeight > 0 else { return [] }
        let height = Float(headHeight)
        let w = 1 - lip.z / camera.distance
        guard w.isFinite, w > 0.001 else { return [] }
        let mouth = SIMD3(lip.x / w, lip.y / w, lip.z)
        let origin: SIMD3<Float>
        switch id {
        case "face_with_party_horn":
            origin = mouth + SIMD3(0, 0, 0.035) * height
        case "person_with_tissue":
            origin = mouth + SIMD3(0, 0, 0.13) * height
        case "exploding_head":
            origin = camera.point(headCenter, at: 0) + SIMD3(0, 0, lip.z - 0.07 * height)
        default:
            return []
        }
        return [Self(id: id, origin: origin, scale: height, skin: skin)]
    }
}

nonisolated final class StudioStickerPropRenderer: @unchecked Sendable {
    private enum Material: String, Decodable {
        case mouthpiece, spiral, paper, skin

        var pigment: SIMD3<Float> {
            switch self {
            case .mouthpiece: SIMD3(0.125, 0.069, 0.768)
            case .spiral, .paper, .skin: SIMD3(repeating: 1)
            }
        }
    }

    private struct Packet: Decodable {
        struct Mesh: Decodable {
            let material: Material
            let vertices, indices: Data
        }

        struct Rig: Decodable {
            let centers: [SIMD3<Float>]
            let rings: Data
        }
        let spiralRig: Rig
        let meshes: [String: [Mesh]]
        let spiralTexture, fractureMask, fractureShadow: Data
    }

    private struct Mesh {
        let material: Material
        let vertices, indices: MTLBuffer
        let indexCount: Int
        let center: SIMD3<Float>
    }

    private struct Transform {
        var artwork, group: simd_float4x4
        var normal: simd_float3x3
        var usesRings: UInt32
    }

    private struct Draw {
        let mesh: Mesh
        let transform: Transform
        let color: SIMD4<Float>
        let depth: Float
        let joints: [simd_float4x4]
    }

    private let pipeline, depthOnly: MTLRenderPipelineState
    private let depth, depthEqual: MTLDepthStencilState
    private let meshes: [String: [Mesh]]
    private let spiral: LumaHornSpiral
    private let ringIndices: MTLBuffer
    private let spiralTexture: MTLTexture
    let fracture: (mask: MTLTexture, shadow: MTLTexture)?

    init?(device: MTLDevice, library: MTLLibrary, sampleCount: Int) {
        guard let url = Bundle.module.url(forResource: "LumaStickerProps", withExtension: "lumaprops"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let packet = try? PropertyListDecoder().decode(Packet.self, from: data) else { return nil }
        let rig = packet.spiralRig
        guard (2...60).contains(rig.centers.count),
              let paper = packet.meshes["face_with_party_horn"]?.first(where: { $0.material == .spiral }),
              rig.rings.count == paper.vertices.count / 32, rig.rings.allSatisfy({ Int($0) < rig.centers.count }),
              let indices = rig.rings.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else { return nil }
        spiral = LumaHornSpiral(centers: rig.centers)
        ringIndices = indices
        var meshes: [String: [Mesh]] = [:]
        for (id, parts) in packet.meshes {
            var loaded: [Mesh] = []
            for part in parts {
                guard !part.vertices.isEmpty, !part.indices.isEmpty,
                      part.vertices.count.isMultiple(of: 32), part.indices.count.isMultiple(of: 6),
                      let center = Self.center(of: part.vertices),
                      let vertices = part.vertices.withUnsafeBytes({ bytes in
                          bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count) }
                      }), let indices = part.indices.withUnsafeBytes({ bytes in
                          bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count) }
                      }) else { return nil }
                loaded.append(Mesh(material: part.material, vertices: vertices, indices: indices,
                                   indexCount: part.indices.count / MemoryLayout<UInt16>.stride,
                                   center: center))
            }
            meshes[id] = loaded
        }
        self.meshes = meshes
        var options: [MTKTextureLoader.Option: Any] = [
            .SRGB: true,
            .origin: MTKTextureLoader.Origin.topLeft.rawValue,
            .generateMipmaps: true
        ]
        let loader = MTKTextureLoader(device: device)
        guard let texture = try? loader.newTexture(data: packet.spiralTexture, options: options) else { return nil }
        spiralTexture = texture
        options[.SRGB] = false
        options[.generateMipmaps] = false
        if let mask = try? loader.newTexture(data: packet.fractureMask, options: options),
           let shadow = try? loader.newTexture(data: packet.fractureShadow, options: options) {
            fracture = (mask, shadow)
        } else {
            fracture = nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "lumaStickerPropVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lumaStickerPropColor")
        descriptor.rasterSampleCount = sampleCount
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = StudioGPU.colorPixelFormat
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let depth = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }
        self.pipeline = pipeline
        self.depth = depth
        color.writeMask = []
        descriptor.fragmentFunction = library.makeFunction(name: "lumaStickerPropDepth")
        depthDescriptor.depthCompareFunction = .equal
        depthDescriptor.isDepthWriteEnabled = false
        guard let depthOnly = try? device.makeRenderPipelineState(descriptor: descriptor),
              let depthEqual = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }
        self.depthOnly = depthOnly
        self.depthEqual = depthEqual
    }

    func draw(_ props: [LumaStageStickerProp], in stage: LumaStageFrame,
              groupPivot: SIMD3<Float>, clip: SIMD4<Float> = .zero, openingTop maskTop: Float? = nil, into encoder: MTLRenderCommandEncoder) {
        guard !props.isEmpty, let effect = stage.stickerEffect else { return }
        var window = clip, openingTop = maskTop ?? Float(stage.openingTop)
        encoder.setFragmentBytes(&window, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.setFragmentBytes(&openingTop, length: MemoryLayout<Float>.stride, index: 3)
        let group = effect.groupMatrix(around: groupPivot)
        let elements = effect.elements
        let draws = props.flatMap { prop -> [Draw] in
            guard let parts = meshes[prop.id] else { return [] }
            return elements.compactMap { element in
                guard element.kind == .prop, let part = element.partIndex, parts.indices.contains(part) else {
                    return nil
                }
                let mesh = parts[part]
                let pose = effect.pose(for: element)
                guard pose.opacity.isFinite, pose.opacity > 0.001 else { return nil }
                let artwork = prop.placement(pose, pivot: element.pivot ?? mesh.center)
                let isPaper = mesh.material == .spiral
                let joints = isPaper ? spiral.transforms(extension: pose.sample.unroll * pose.intensity) : []
                let model = group * artwork
                let linear = simd_float3x3(columns: (model[0].xyz, model[1].xyz, model[2].xyz))
                let determinant = simd_determinant(linear)
                guard determinant.isFinite, abs(determinant) > 1e-8 else { return nil }
                let normal = simd_transpose(simd_inverse(linear))
                let center = artwork * SIMD4(mesh.center, 1)
                let w = 1 - center.z / stage.camera.distance
                let z = (group * SIMD4(center.x * w, center.y * w, center.z, 1)).z
                guard z.isFinite else { return nil }
                let pigment = mesh.material == .skin ? prop.skin.xyz : mesh.material.pigment
                return Draw(mesh: mesh, transform: Transform(artwork: artwork, group: group, normal: normal, usesRings: isPaper ? 1 : 0),
                            color: SIMD4(pigment, min(1, pose.opacity)), depth: z, joints: joints)
            }
        }
        guard !draws.isEmpty else { return }
        encoder.setCullMode(.none)
        encoder.setFrontFacing(.counterClockwise)
        var camera = stage.avatarProjection
        var distance = stage.camera.distance
        encoder.setVertexBytes(&camera, length: MemoryLayout<simd_float4x4>.stride, index: 2)
        encoder.setVertexBytes(&distance, length: MemoryLayout<Float>.stride, index: 3)
        encoder.setFragmentTexture(spiralTexture, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        for item in draws where item.color.w == 1 {
            bind(item, into: encoder)
            draw(item.mesh, into: encoder)
        }
        // A fading part contributes just its nearest surface. Drawing opaque
        // parts first and then fading parts back to front retains overlap color.
        for item in draws.filter({ $0.color.w < 1 }).sorted(by: { $0.depth < $1.depth }) {
            bind(item, into: encoder)
            encoder.setRenderPipelineState(depthOnly)
            encoder.setDepthStencilState(depth)
            draw(item.mesh, into: encoder)
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(depthEqual)
            draw(item.mesh, into: encoder)
        }
    }

    func nozzle(for emission: LumaHornEmission, effect: LumaStageStickerEffect, camera: LumaStageCamera) -> (tip: SIMD3<Float>, direction: SIMD2<Float>)? {
        guard let paper = effect.elements.first(where: { $0.id == "spiral" }), let pivot = paper.pivot else { return nil }
        let pose = effect.pose(for: paper, at: emission.authoredTime)
        let joints = spiral.transforms(extension: pose.sample.unroll * pose.intensity)
        let artwork = emission.prop.placement(pose, pivot: pivot)
        let group = effect.groupMatrix(around: emission.groupPivot)
        func world(_ i: Int) -> SIMD3<Float> {
            var p = artwork * joints[i] * SIMD4(spiral.centers[i], 1)
            let w = 1 - p.z / camera.distance
            p.x *= w
            p.y *= w
            return (group * p).xyz
        }
        let end = joints.count - 1
        let tip = world(end)
        let tangent = camera.project(SIMD4(tip, 1)) - camera.project(SIMD4(world(end-1), 1))
        return (tip, simd_length(tangent) > 0.001 ? simd_normalize(tangent) : SIMD2(1, 0))
    }

    private func bind(_ item: Draw, into encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(ringIndices, offset: 0, index: 4)
        if item.joints.isEmpty {
            var identity = matrix_identity_float4x4
            encoder.setVertexBytes(&identity, length: MemoryLayout<simd_float4x4>.stride, index: 5)
        } else {
            item.joints.withUnsafeBytes {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 5)
            }
        }
        var transform = item.transform
        var color = item.color
        var textured: UInt32 = item.mesh.material == .spiral ? 1 : 0
        encoder.setVertexBytes(&transform, length: MemoryLayout<Transform>.stride, index: 1)
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentBytes(&textured, length: MemoryLayout<UInt32>.stride, index: 1)
    }

    private static func center(of vertices: Data) -> SIMD3<Float>? {
        vertices.withUnsafeBytes { bytes in
            var lower = SIMD3<Float>(repeating: .infinity)
            var upper = -lower
            for offset in stride(from: 0, to: bytes.count, by: 32) {
                let point = SIMD3(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self),
                                  bytes.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                                  bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
                guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return nil }
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
            return (lower + upper) * 0.5
        }
    }

    private func draw(_ mesh: Mesh, into encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint16,
                                      indexBuffer: mesh.indices, indexBufferOffset: 0)
    }
}

private extension SIMD4 where Scalar == Float {
    nonisolated var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
