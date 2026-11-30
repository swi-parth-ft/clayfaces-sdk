import Foundation
import simd

/// Stage coordinates are display points: right, up and toward the viewer.
nonisolated struct LumaStageCamera {
    let projection: simd_float4x4     // OpenGL clip convention used by StudioGPU
    private(set) var head: simd_float4x4  // authored head coordinates -> stage points
    let body: simd_float4x4
    let keyedScale: Float
    let headDepth: Float
    let distance: Float
    let size: CGSize

    init(size: CGSize, portrait: CGSize, headCenter: CGPoint, matrix m: simd_float4x4?, lip: SIMD3<Float>?, headDepth baseDepth: Float = 0, key: LumaHandTransform = .init()) {
        self.size = size
        let extent = Float(min(portrait.width, portrait.height) * 0.5)
        let width = Float(max(1, size.width)), height = Float(max(1, size.height))
        let matrix = m ?? matrix_identity_float4x4
        let w = max(0.001, (matrix * SIMD4(lip ?? .zero, 1)).w)
        let wAxis = SIMD3(matrix[0].w, matrix[1].w, matrix[2].w)
        let xAxis = SIMD3(matrix[0].x, matrix[1].x, matrix[2].x)
        let d = max(320, extent * simd_length(xAxis) / max(0.1, simd_length(wAxis)))
        distance = d
        let center = SIMD2(Float(headCenter.x) - width / 2, height / 2 - Float(headCenter.y))
        var model = matrix_identity_float4x4
        for col in 0..<4 {
            let c = matrix[col] / w
            let origin: Float = col == 3 ? 1 : 0
            model[col] = SIMD4(extent * c.x + center.x * c.w, extent * c.y + center.y * c.w,
                               d * (origin - c.w), origin)
        }
        body = model
        let headDepth = min(d * 0.70, baseDepth + Float(key.z))
        self.headDepth = headDepth
        keyedScale = Float(key.scale)
        // Move on the viewing ray through the portrait center. X and Y remain
        // independently adjustable while depth changes perspective and occlusion.
        model[3] += SIMD4(-center.x * headDepth / d, -center.y * headDepth / d, headDepth, 0)
        let perspective = 1 - headDepth / d
        let pivot = SIMD4(center.x * perspective, center.y * perspective, headDepth, 1)
        if keyedScale != 1 {
            for column in 0..<3 { model[column] *= keyedScale }
            model[3] = pivot + (model[3] - pivot) * keyedScale
        }
        model[3] += SIMD4(Float(key.x), -Float(key.y), 0, 0) * perspective
        head = model
        let near: Float = 1, far = d + 4000
        let a = (far + near) / (far - near), b = 2 * far * near / (far - near)
        projection = simd_float4x4(columns: (SIMD4(2/width,0,0,0), SIMD4(0,2/height,0,0),
                    SIMD4(0,0,-a/d,-1/d), SIMD4(0,0,a-b/d,1)))
    }

    func point(_ screen: CGPoint, at z: Float = 0) -> SIMD3<Float> {
        let factor = 1 - z / distance
        return SIMD3(Float(screen.x - size.width / 2) * factor, Float(size.height / 2 - screen.y) * factor, z)
    }

    func placementTarget(for pose: LumaHandTransform, screen: SIMD2<Float>, depth: Float) -> SIMD3<Float> {
        let z = min(max(depth, distance * 0.7), depth + Float(pose.z))
        return point(CGPoint(x: CGFloat(screen.x) + pose.x, y: CGFloat(screen.y) + pose.y), at: z)
    }

    func placingHead(_ pose: LumaHandTransform, around landmark: SIMD3<Float>) -> Self {
        let pivot = head * SIMD4(landmark, 1)
        let target = placementTarget(for: pose, screen: project(pivot), depth: pivot.z)
        let scale = Float(pose.scale)
        var transform = simd_float4x4(pose.rotation) * simd_float4x4(diagonal: SIMD4(scale, scale, scale, 1))
        transform[3] = SIMD4(target, 1) - transform * SIMD4(pivot.x, pivot.y, pivot.z, 0)
        var result = self
        result.head = transform * head
        return result
    }

    func screen(_ point: SIMD3<Float>) -> SIMD2<Float> {
        project(head * SIMD4(point, 1))
    }

    func project(_ stagePosition: SIMD4<Float>) -> SIMD2<Float> {
        let clip = projection * stagePosition
        return SIMD2(Float(size.width), Float(size.height)) * 0.5
            * (SIMD2(1, 1) + SIMD2(clip.x, -clip.y) / clip.w)
    }
}

/// The final screen-space placement for the whole posed character, including detached hands.
nonisolated struct LumaAvatarTransform {
    let scale: CGFloat
    private let translation: CGPoint

    init(scale: CGFloat = 1, offset: CGSize = .zero, pivot: CGPoint = .zero) {
        self.scale = scale
        translation = CGPoint(x: (1 - scale) * pivot.x + offset.width,
                              y: (1 - scale) * pivot.y + offset.height)
    }

    func actorPoint(for display: CGPoint) -> CGPoint {
        CGPoint(x: (display.x - translation.x) / scale, y: (display.y - translation.y) / scale)
    }

    func displayY(for actorY: CGFloat) -> CGFloat { actorY * scale + translation.y }

    // A fragment's local point is its display point / scale minus this bias.
    var maskBias: SIMD2<Float> { SIMD2(Float(translation.x / scale), Float(translation.y / scale)) }

    func placing(_ child: Self) -> Self {
        Self(scale: scale * child.scale,
             offset: CGSize(width: translation.x + scale * child.translation.x,
                            height: translation.y + scale * child.translation.y))
    }

    func projection(for camera: LumaStageCamera) -> simd_float4x4 {
        guard scale != 1 || translation != .zero else { return camera.projection }
        let s = Float(scale)
        var transform = simd_float4x4(diagonal: SIMD4(s, s, 1, 1))
        transform.columns.3.x = s - 1 + Float(2 * translation.x / max(1, camera.size.width))
        transform.columns.3.y = 1 - s - Float(2 * translation.y / max(1, camera.size.height))
        return transform * camera.projection
    }
}

nonisolated struct LumaStageFrame {
    let camera: LumaStageCamera
    let avatar: LumaAvatarTransform
    let avatarProjection: simd_float4x4
    let width, edge: CGFloat
    let openingTop: CGFloat
    // Top-left pixel of a cropped render target in the full stage raster.
    var rasterOrigin = SIMD2<Float>.zero
    var headVisibility: Float = 1
    var cornerProfile: [Float] = [0]
    let allowsHeadOverflow: Bool
    let attached: Bool
    var hands: [LumaStageHand]
    let stickerEffect: LumaStageStickerEffect?
    let messageBoard: LumaMessageBoardPlacement?

    func openingMask(pointsPerPixel: Float, visibility: Float, forAvatar: Bool = true) -> (window: SIMD4<Float>, top: Float) {
        openingMask(pointsPerPixel: pointsPerPixel, visibility: visibility, transform: forAvatar ? avatar : .init())
    }

    func openingMask(pointsPerPixel: Float, visibility: Float, transform: LumaAvatarTransform) -> (window: SIMD4<Float>, top: Float) {
        guard visibility < 0.999999 else { return (.zero, 0) }
        let padding = CGFloat(max(0, visibility)) * max(camera.size.width, camera.size.height)
        let span = Float(width + 2 * padding)
        let bias = transform.maskBias
        let units = pointsPerPixel / Float(transform.scale)
        return (SIMD4(units, Float(camera.size.width / 2) + bias.x, attached ? -span : span,
                      Float(edge - openingTop - 1 + 2 * padding)), Float(openingTop - padding) + bias.y)
    }

    init(camera: LumaStageCamera, width: CGFloat, edge: CGFloat, attached: Bool, hands: [LumaStageHand],
         stickerEffect: LumaStageStickerEffect? = nil, openingTop: CGFloat = 0, allowsHeadOverflow: Bool = false,
         messageBoard: LumaMessageBoardPlacement? = nil, avatar: LumaAvatarTransform = .init()) {
        self.openingTop = openingTop
        self.allowsHeadOverflow = allowsHeadOverflow
        self.camera = camera
        self.avatar = avatar
        self.avatarProjection = avatar.projection(for: camera)
        self.width = width
        self.edge = edge
        self.attached = attached
        self.hands = hands
        self.stickerEffect = stickerEffect
        self.messageBoard = messageBoard
    }
}
