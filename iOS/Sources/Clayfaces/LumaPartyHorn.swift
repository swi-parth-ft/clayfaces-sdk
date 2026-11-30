import Foundation
import simd

nonisolated struct LumaHornSpiral {
    let centers: [SIMD3<Float>]
    private let lengths, bends: [Float]
    private let axis: SIMD3<Float>
    private let total: Float

    init(centers: [SIMD3<Float>]) {
        self.centers = centers
        let forward = simd_normalize(centers[1] - centers[0])
        let axis = simd_normalize(simd_cross(forward, [0, 1, 0]))
        self.axis = axis
        var previous = forward
        var lengths = [Float](), bends = [Float]()
        for i in 1..<centers.count {
            let delta = centers[i] - centers[i-1]
            let tangent = simd_normalize(delta)
            lengths.append(simd_length(delta))
            bends.append(atan2(simd_dot(axis, simd_cross(previous, tangent)),
                               simd_dot(previous, tangent) - simd_dot(previous, axis) * simd_dot(tangent, axis)))
            previous = tangent
        }
        self.lengths = lengths
        self.bends = bends
        total = lengths.reduce(0, +)
    }

    /// Release curvature from the mouthpiece outward. Each cross section
    /// follows its predecessor at its original distance and retains its shape.
    func transforms(extension amount: Float) -> [simd_float4x4] {
        var joints = [matrix_identity_float4x4]
        var center = centers[0], distance: Float = 0, angle: Float = 0
        let front = min(1, max(0, amount)) * (total + 0.14)
        for i in lengths.indices {
            let t = min(1, max(0, (front - distance) / 0.14))
            angle -= bends[i] * t * t * (3 - 2 * t)
            let rotation = simd_quatf(angle: angle, axis: axis)
            center += rotation.act(centers[i+1] - centers[i])
            var matrix = simd_float4x4(rotation)
            matrix[3] = SIMD4(center - rotation.act(centers[i+1]), 1)
            joints.append(matrix)
            distance += lengths[i]
        }
        return joints
    }
}

nonisolated struct LumaHornEmission {
    static let time: Float = 0.88
    let birthTime, authoredTime: Float
    let prop: LumaStageStickerProp
    let groupPivot: SIMD3<Float>
    let sill: Float

    func position(index: Int, age: Float, tip: SIMD3<Float>, direction: SIMD2<Float>, camera: LumaStageCamera) -> SIMD3<Float> {
        let start = camera.project(SIMD4(tip, 1))
        let spread = Float((index * 5) % 9) / 8
        let width = Float(camera.size.width), height = Float(camera.size.height)
        let border: Float = 14
        let reach = 64 + 100 * spread
        let end = SIMD2(min(width - border, max(border, start.x + direction.x * reach + (spread - 0.5) * 115)),
                        min(height - border, max(start.y + 35, sill + 48 + 115 * spread)))
        let spray = SIMD2(direction.x * (86 + 72 * spread), direction.y * 55 - 85 + 70 * spread)
        let control = simd_clamp(start + spray, SIMD2(repeating: border), SIMD2(width-border, height-border))
        let u = 1 - age
        var p = u*u*start + 2*u*age*control + age*age*end
        p.x += 7 * sin(age * 14 + Float(index)) * sin(.pi * age)
        let depth = min(camera.distance * 0.80, tip.z + age * 74)
        return camera.point(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)), at: depth)
    }
}

/// Three staggered showers launch from the opening itself. The index fixes the
/// launch point, flutter and timing so scrubbing reproduces the same flight.
nonisolated struct LumaNotchConfetti {
    static let count = 27
    let index: Int

    private var side: Float { index.isMultiple(of: 2) ? -1 : 1 }
    private var spread: Float { Float((index * 7) % 27) / 26 }
    var birth: Float { 0.58 + Float(index / 9) * 0.23 + Float((index * 5) % 9) * 0.012 }
    var lifespan: Float { 1.02 + 0.20 * spread }

    func position(age: Float, opening: CGRect, camera: LumaStageCamera) -> SIMD3<Float> {
        let width = Float(opening.width), height = Float(opening.height)
        let center = Float(opening.midX), sill = Float(opening.maxY)
        let level = Float((index * 11) % 27) / 26
        let start = SIMD2(center + side * width * (0.14 + 0.25 * spread),
                          Float(opening.minY) + height * (0.32 + 0.41 * level))
        let border = SIMD2<Float>(repeating: 14)
        let limit = SIMD2(Float(camera.size.width), Float(camera.size.height)) - border
        let control = simd_clamp(start + SIMD2(side * width * (0.18 + 0.32 * level),
                                                -height * (0.24 + 0.35 * spread)), border, limit)
        let end = simd_clamp(SIMD2(center + side * (width * (0.24 + 0.31 * spread) + 90 * level),
                                   sill + 52 + 100 * level), border, limit)
        let u = pow(1 - age, 1.65 as Float)
        let travel = 1 - u
        var point = u*u*start + 2*u*travel*control + travel*travel*end
        point.x += (4 + 5 * level) * sin(age * 15 + Float(index)) * sin(.pi * age)
        let depth = camera.distance * 0.12 + 60 * age
        return camera.point(CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)), at: depth)
    }
}
