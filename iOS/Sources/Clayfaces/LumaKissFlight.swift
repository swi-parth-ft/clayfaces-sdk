import Foundation
import simd

/// Two releases during the outward hand stroke. Launch points are sampled at
/// their birth poses so a scrubbed frame and live playback have identical paths.
nonisolated struct LumaKissFlight {
    struct Heart {
        let burst: Int
        let delay, lifespan, lateral, drop, diameter, twist: Float
        var birth: Float { LumaKissFlight.releaseTimes[burst] + delay }
    }
    static let releaseTimes: [Float] = [1.49, 1.71]
    static let hearts = [
        Heart(burst: 0, delay: 0, lifespan: 1.32, lateral: -1.00, drop: 0.59, diameter: 12, twist: -0.46),
        Heart(burst: 0, delay: 0.04, lifespan: 1.43, lateral: 0.25, drop: 1.00, diameter: 8, twist: 0.42),
        Heart(burst: 0, delay: 0.08, lifespan: 1.12, lateral: -0.45, drop: 0.82, diameter: 10, twist: 0.31),
        Heart(burst: 1, delay: 0, lifespan: 1.26, lateral: 0.70, drop: 0.76, diameter: 11, twist: -0.31),
        Heart(burst: 1, delay: 0.04, lifespan: 1.35, lateral: -0.71, drop: 0.95, diameter: 8, twist: 0.56),
        Heart(burst: 1, delay: 0.08, lifespan: 1.16, lateral: -0.03, drop: 0.63, diameter: 9, twist: -0.52)
    ]

    /// Launch X and Y are projected display points. Z is actual hand depth in stage points.
    let launches: [SIMD3<Float>]
    let sill, notchWidth: Float

    func position(_ heart: Heart, progress t: Float, camera: LumaStageCamera) -> SIMD3<Float> {
        let launch = launches[heart.burst]
        let start = SIMD2(launch.x, launch.y)
        let width = Float(camera.size.width), height = Float(camera.size.height)
        let border: Float = 22
        let reach = min(360, 0.48 * notchWidth + 130)
        let end = SIMD2(
            min(width-border, max(border, start.x + reach * heart.lateral)),
            min(height-border, max(start.y+45, sill + 38 + heart.drop * 155)))
        // Leave in the direction of the throw, then fan out toward the desktop.
        let bend = SIMD2(min(width-border, max(border, start.x - 28 + heart.lateral * 65)),
                         max(border, start.y - 36 - 12 * heart.drop))
        let u = 1 - t
        let point = u*u*start + 2*u*t*bend + t*t*end
        let depth = min(camera.distance * 0.76, launch.z + 8 + t * 105)
        return camera.point(CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)), at: depth)
    }
}
