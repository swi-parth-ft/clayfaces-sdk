import Foundation
import Metal
import simd

nonisolated struct LumaStickerHand: Decodable, Sendable {
    let rotation: SIMD4<Float>
    let wrist: SIMD3<Float>
    let tip: SIMD3<Float>?
    let posedSpan: Float
    let gripRotation: SIMD4<Float>
    let gripOrigin: SIMD3<Float>
    let gripScale: Float

    typealias Library = [String: [Self?]]

    static func load(_ layout: String) throws -> Library {
        guard let url = Bundle.module.url(forResource: layout + "-continuous-placement", withExtension: "json") else {
            throw StudioRenderError.missingModel
        }
        let placements = try JSONDecoder().decode(Library.self, from: Data(contentsOf: url))
        guard placements.values.allSatisfy({ $0.count == 2 }) else { throw StudioRenderError.ended }
        return placements
    }
}

nonisolated struct LumaStickerHandFrame: Decodable, Sendable {
    let offset: SIMD3<Float>
    let view: SIMD3<Float>?
    let rotation: SIMD4<Float>
    let contact: SIMD3<Float>?
    let palm, span: Float?

    static let catalog: [String: [Self?]] = {
        guard let url = Bundle.module.url(forResource: "LumaStickerHandFrames", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let frames = try? JSONDecoder().decode([String: [Self?]].self, from: data) else { return [:] }
        return frames
    }()
}

/// Every sample addresses the same vertices and triangles as the resting hand.
nonisolated struct LumaStickerHandSurface: @unchecked Sendable {
    struct Track: @unchecked Sendable {
        let vertices: MTLBuffer
        let bounds: [LumaHandBounds]
    }

    let main: Track
    let release, returning: Track?
    let count, frameCount: Int
    let tip: SIMD3<Float>?

    typealias Library = [String: [String: Self]]
    struct Bank: Sendable {
        let poses: Library
        let indices: [String: Data]
    }

    private struct Packet: Decodable {
        let count, indexCount, frameCount: Int
        let vertices, indices: StudioPackedBlock
        let releaseVertices, returnVertices: StudioPackedBlock?
        let tip: SIMD3<Double>?
    }

    private static let packets = Task.detached(priority: .userInitiated) {
        guard let url = Bundle.module.url(forResource: "LumaContinuousHandSurfaces", withExtension: "lumapack") else {
            throw StudioRenderError.missingModel
        }
        return try PropertyListDecoder().decode([String: [String: Packet]].self,
            from: Data(contentsOf: url, options: .mappedIfSafe))
    }

    static let shared = Task.detached(priority: .userInitiated) { try await load() }

    @concurrent static func load(stickerID: String? = nil) async throws -> Bank {
        let gpu = try await StudioGPU.shared.value
        let packets = try await Self.packets.value
        func upload(_ block: StudioPackedBlock, count: Int, frames: Int) throws -> Track {
            let bytes = try block.unpack()
            guard let buffer = bytes.withUnsafeBytes({ gpu.device.makeBuffer(bytes: $0.baseAddress!, length: bytes.count) }) else {
                throw StudioRenderError.ended
            }
            let bounds = bytes.withUnsafeBytes { raw in
                let points = raw.bindMemory(to: SIMD4<Float16>.self)
                return (0..<frames).map { frame in
                    var bounds = LumaHandBounds()
                    for vertex in 0..<count {
                        let point = points[2*(frame*count + vertex)]
                        bounds.include(SIMD3(Float(point.x), Float(point.y), Float(point.z)))
                    }
                    return bounds
                }
            }
            return Track(vertices: buffer, bounds: bounds)
        }
        var indices: [String: Data] = [:]
        var library: Library = [:]
        for (gesture, hands) in packets where stickerID == nil || gesture == stickerID {
            for (side, p) in hands {
                guard ["R","L"].contains(side), (2...128).contains(p.frameCount), (3...100_000).contains(p.count),
                      (3...600_000).contains(p.indexCount), p.indexCount.isMultiple(of: 3),
                      p.vertices.length == p.frameCount * p.count * 16, p.indices.length == p.indexCount * 4,
                      (p.releaseVertices == nil) == (p.returnVertices == nil),
                      [p.releaseVertices, p.returnVertices].compactMap({ $0 }).allSatisfy({ $0.length == p.vertices.length })
                else { throw StudioRenderError.ended }
                let topology = try p.indices.unpack()
                if let fixed = indices[side], fixed != topology { throw StudioRenderError.ended }
                indices[side] = topology
                let tip = p.tip.map { SIMD3<Float>($0) }
                guard tip.map({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) ?? true else { throw StudioRenderError.ended }
                library[gesture, default: [:]][side] = try Self(main: upload(p.vertices, count: p.count, frames: p.frameCount),
                    release: p.releaseVertices.map { try upload($0, count: p.count, frames: p.frameCount) },
                    returning: p.returnVertices.map { try upload($0, count: p.count, frames: p.frameCount) },
                    count: p.count, frameCount: p.frameCount, tip: tip)
            }
        }
        return Bank(poses: library, indices: indices)
    }
}

nonisolated struct LumaStageStickerHand {
    let surface: LumaStickerHandSurface
    let track: LumaStickerHandSurface.Track
    var vertices: MTLBuffer { track.vertices }
    var model: simd_float4x4
    let progress, fitAmount, opticalBlend: Float
    var lens: SIMD4<Float>

    func clearanceBounds() -> LumaHandBounds {
        let time = min(1, max(0, progress)) * Float(surface.frameCount - 1)
        let first = Int(time), second = min(first + 1, surface.frameCount - 1)
        var bounds = track.bounds[first].mixed(with: track.bounds[second], amount: time - Float(first))
            .transformed(by: model)
        guard lens.w > 0, opticalBlend > 0 else { return bounds }

        // Apply the shader's optical correction over the full coordinate
        // ranges. It shifts the image-plane coordinates without moving depth.
        let wrist = model[3]
        let near = bounds.upper.z - wrist.z, far = bounds.lower.z - wrist.z
        let range = max(1, lens.w - wrist.z)
        let nearScale = 1 - near/range, farScale = 1 - far/range
        let nearDenominator = max(0.25, 1 - lens.z*near)
        let farDenominator = max(0.25, 1 - lens.z*far)
        let smallDenominator = min(nearDenominator, farDenominator)
        let largeDenominator = max(nearDenominator, farDenominator)
        for axis in 0..<2 {
            let smallOffset = min(lens[axis]*near, lens[axis]*far)
            let largeOffset = max(lens[axis]*near, lens[axis]*far)
            let smallNumerator = bounds.lower[axis] - wrist[axis] + smallOffset
            let largeNumerator = bounds.upper[axis] - wrist[axis] + largeOffset
            let low = smallNumerator / (smallNumerator < 0 ? smallDenominator : largeDenominator)
            let high = largeNumerator / (largeNumerator > 0 ? smallDenominator : largeDenominator)
            let lowRay = min(low*nearScale, low*farScale, high*nearScale, high*farScale)
            let highRay = max(low*nearScale, low*farScale, high*nearScale, high*farScale)
            let lowWrist = min(wrist[axis]*nearScale, wrist[axis]*farScale)
            let highWrist = max(wrist[axis]*nearScale, wrist[axis]*farScale)
            bounds.lower[axis] += (lowRay + lowWrist - bounds.lower[axis]) * opticalBlend
            bounds.upper[axis] += (highRay + highWrist - bounds.upper[axis]) * opticalBlend
        }
        return bounds
    }
}
