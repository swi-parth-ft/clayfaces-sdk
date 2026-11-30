import Foundation
import Metal
import Observation
import OSLog
import simd

nonisolated struct LumaHandBounds: Sendable {
    var lower = SIMD3<Float>(repeating: .infinity)
    var upper = SIMD3<Float>(repeating: -.infinity)

    mutating func include(_ point: SIMD3<Float>) {
        lower = simd_min(lower, point)
        upper = simd_max(upper, point)
    }

    mutating func include(_ bounds: Self) {
        lower = simd_min(lower, bounds.lower)
        upper = simd_max(upper, bounds.upper)
    }

    func mixed(with other: Self, amount: Float) -> Self {
        Self(lower: lower * (1 - amount) + other.lower * amount,
             upper: upper * (1 - amount) + other.upper * amount)
    }

    func transformed(by model: simd_float4x4) -> Self {
        let center = model * SIMD4((lower + upper) * 0.5, 1)
        let radius = (upper - lower) * 0.5
        let extent = simd_abs(model[0]) * radius.x + simd_abs(model[1]) * radius.y + simd_abs(model[2]) * radius.z
        let middle = SIMD3(center.x, center.y, center.z)
        let halfSize = SIMD3(extent.x, extent.y, extent.z)
        return Self(lower: middle - halfSize, upper: middle + halfSize)
    }
}

nonisolated struct LumaHandGeometry: @unchecked Sendable {
    let vertices, poses, indices: MTLBuffer
    let count, indexCount, poseCount: Int
    let pinch: SIMD3<Float>
    let gripRadius: Float
    let fingerExtension: Range<Int>
    // Position bounds for each small region of the resting mesh, with the
    // authored pose endpoints belonging to the same vertices.
    let clearanceRegions: [[LumaHandBounds]]
    var hasStickerMorphs: Bool { poseCount == 22 || poseCount == 30 }

    private static func clearanceRegions(base: Data, deltas: Data, count: Int, poseCount: Int) -> [[LumaHandBounds]] {
        base.withUnsafeBytes { baseBytes in
            deltas.withUnsafeBytes { deltaBytes in
                let vertices = baseBytes.bindMemory(to: SIMD4<Float>.self)
                let poses = deltaBytes.bindMemory(to: SIMD4<Float16>.self)
                var regions: [[LumaHandBounds]] = []
                var grid: [SIMD3<Float>: Int] = [:]
                for i in 0..<count {
                    let v = vertices[2*i]
                    let point = SIMD3(v.x, v.y, v.z)
                    // A 12 mm cell keeps the silhouette tight under rotation
                    // while reducing each frame to a few hundred cached regions.
                    let cell = (point / 0.012).rounded(.down)
                    let region = grid[cell, default: regions.count]
                    if region == regions.count {
                        grid[cell] = region
                        regions.append([LumaHandBounds](repeating: .init(), count: poseCount + 1))
                    }
                    regions[region][0].include(point)
                    for pose in 0..<poseCount {
                        let d = poses[2*(pose*count + i)]
                        regions[region][pose + 1].include(point + SIMD3(Float(d.x), Float(d.y), Float(d.z)))
                    }
                }
                return regions
            }
        }
    }

    private static func gripRadius(base: Data, deltas: Data, count: Int, pinch: SIMD3<Float>, fingerExtension: Range<Int>) -> Float {
        var radiusSquared: Float = 0
        base.withUnsafeBytes { vertices in
            deltas.withUnsafeBytes { poses in
                let vertices = vertices.bindMemory(to: SIMD4<Float>.self)
                let poses = poses.bindMemory(to: SIMD4<Float16>.self)
                for i in 0..<count {
                    let v = vertices[2*i]
                    let point = SIMD3(v.x, v.y, v.z) - pinch
                    radiusSquared = max(radiusSquared, simd_length_squared(point))
                    for pose in fingerExtension {
                        let d = poses[2*(pose*count + i)]
                        let p = point + SIMD3(Float(d.x), Float(d.y), Float(d.z))
                        radiusSquared = max(radiusSquared, simd_length_squared(p))
                    }
                }
            }
        }
        return sqrt(radiusSquared)
    }

    private struct Packet: Decodable { let base, poses, indices: StudioPackedBlock }
    @concurrent static func load(_ name: String, rightPinch: SIMD3<Float>, device: StudioGPU) async throws -> [Self] {
        guard let url = Bundle.module.url(forResource: name, withExtension: "lumahands") else { throw StudioRenderError.missingModel }
        let packets = try PropertyListDecoder().decode([Packet].self, from: Data(contentsOf: url, options: .mappedIfSafe))
        guard packets.count == 2 else { throw StudioRenderError.ended }
        return try packets.enumerated().map { index, packet in
            let pinch = rightPinch * SIMD3<Float>(index == 0 ? 1 : -1, 1, 1)
            let v = try packet.base.unpack(), p = try packet.poses.unpack(), i = try packet.indices.unpack()
            let n = v.count / 32
            guard n > 0, v.count == n * 32, p.count.isMultiple(of: n * 16),
                  !i.isEmpty, i.count.isMultiple(of: 12),
                  i.withUnsafeBytes({ $0.bindMemory(to: UInt32.self).allSatisfy { $0 < n } }) else { throw StudioRenderError.ended }
            let poseCount = p.count / (n * 16)
            guard [20, 22, 28, 30].contains(poseCount) else { throw StudioRenderError.ended }
            let extensionTrack = poseCount >= 28 ? (poseCount - 8)..<poseCount : 0..<8
            func buffer(_ data: Data) throws -> MTLBuffer {
                guard let b = data.withUnsafeBytes({ device.device.makeBuffer(bytes: $0.baseAddress!, length: data.count) })
                else { throw StudioRenderError.ended }
                return b
            }
            return try Self(vertices: buffer(v), poses: buffer(p), indices: buffer(i), count: n,
                            indexCount: i.count / 4, poseCount: poseCount, pinch: pinch,
                            gripRadius: gripRadius(base: v, deltas: p, count: n, pinch: pinch, fingerExtension: extensionTrack),
                            fingerExtension: extensionTrack,
                            clearanceRegions: clearanceRegions(base: v, deltas: p, count: n, poseCount: poseCount))
        }
    }
}

nonisolated struct LumaStageHand {
    let mesh: LumaHandGeometry
    var model: simd_float4x4
    let skin: SIMD4<Float>
    var weights: [Float]
    var sill: SIMD4<Float>   // sill Y, edge depth, lowest visible Y, reach
    var wrist: SIMD3<Float>
    var restingWrist: SIMD3<Float>
    var maskPlacement: LumaAvatarTransform?
    var phaseVisibility = LumaNotchLayer.automatic.visibility
    var fingerRelease: Float = 0
    var rimGrip: Float = 1
    var followsSticker = false
    var surface: LumaStageStickerHand?

    func boardClearance(in camera: LumaStageCamera) -> (depth: ClosedRange<Float>, top: CGFloat) {
        let activePoses = weights.enumerated().filter { $0.element > 0 }
        let restWeight = 1 - activePoses.reduce(0) { $0 + $1.element }
        let fit = surface?.fitAmount ?? 0
        let fitted = fit > 0 ? surface?.clearanceBounds() : nil
        var tuck: Float = 0
        if mesh.poseCount >= 28 && sill.w > 0 && fingerRelease == 0 && rimGrip > 0 {
            let radius = max(1, mesh.gripRadius * simd_length(model.columns.0))
            let travel = simd_distance(camera.project(SIMD4(wrist, 1)), camera.project(SIMD4(restingWrist, 1)))
            tuck = (1 - simd_smoothstep(Float(0.75), 2, travel / radius)) * rimGrip
        }
        var bounds = LumaHandBounds()
        var top = camera.size.height
        for region in mesh.clearanceRegions {
            let rest = region[0]
            // The shader adds weighted deltas. Express that as a weighted sum
            // of endpoint positions, including a signed rest contribution.
            var posed = LumaHandBounds(lower: (restWeight >= 0 ? rest.lower : rest.upper) * restWeight,
                                      upper: (restWeight >= 0 ? rest.upper : rest.lower) * restWeight)
            for (index, weight) in activePoses {
                posed.lower += region[index + 1].lower * weight
                posed.upper += region[index + 1].upper * weight
            }
            var world = posed.transformed(by: model)
            if let fitted { world = world.mixed(with: fitted, amount: fit) }
            if tuck > 0 {
                // Each vertex's rim influence can reduce the shader's tuck.
                world.include(world.mixed(with: rest.transformed(by: model), amount: tuck))
            }
            bounds.include(world)
            // A vertex above the camera center projects highest at the nearest
            // depth. Below center it projects highest at the farthest depth.
            let z = world.upper.y >= 0 ? world.upper.z : world.lower.z
            let perspective = max(1, camera.distance - z) / camera.distance
            top = min(top, camera.size.height / 2 - CGFloat(world.upper.y / perspective))
        }
        // Geometry above the viewport cannot cover the board there.
        return ((bounds.lower.z - 0.01)...(bounds.upper.z + 0.01), max(0, top - 0.01))
    }

    mutating func applyKeyframe(_ key: LumaHandTransform) {
        guard key != .init() else { return }
        transform(around: wrist, by: key.rotation, translation: key.translation, scale: Float(key.scale))
        sill.x += key.translation.y
        sill.y += key.translation.z
        sill.z += key.translation.y
    }

    mutating func adjustPlacement(_ pose: LumaHandTransform, in camera: LumaStageCamera) {
        guard pose != .init() else { return }
        let pivot = wrist
        let p = camera.project(SIMD4(pivot, 1))
        let target = camera.placementTarget(for: pose, screen: p, depth: pivot.z)
        let delta = target - pivot
        let rotation = pose.rotation, scale = Float(pose.scale)
        restingWrist = target + rotation.act((restingWrist - pivot) * scale)
        transform(around: pivot, by: rotation, translation: delta, scale: scale)
        sill.x = target.y + (sill.x - pivot.y) * scale
        sill.y = target.z + (sill.y - pivot.z) * scale
        sill.z = target.y + (sill.z - pivot.y) * scale
        let magnification = scale * (camera.distance - pivot.z) / (camera.distance - target.z)
        maskPlacement = .init(scale: CGFloat(magnification), offset: CGSize(width: pose.x, height: pose.y),
                              pivot: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)))
    }

    mutating func transform(around pivot: SIMD3<Float>, by rotation: simd_quatf, translation: SIMD3<Float>, scale: Float = 1) {
        var transform = simd_float4x4(rotation) * simd_float4x4(diagonal: SIMD4(scale,scale,scale,1))
        transform[3] = SIMD4(pivot + translation, 1) - transform * SIMD4(pivot, 0)
        model = transform * model
        if var fitted = surface {
            fitted.model = transform * fitted.model
            fitted.lens.z /= scale
            surface = fitted
        }
        wrist = pivot + translation + rotation.act((wrist - pivot) * scale)
    }
}

@MainActor @Observable final class LumaNotchHandScene {
    private static let log = Logger(subsystem: "Softspot", category: "NotchHands")
    private static let pointsPerMetre: Float = 298.5745
    static func bzlsScale(forHeadHeight h: CGFloat) -> CGFloat { h * 0.75 / CGFloat(pointsPerMetre * 0.156861) }
    private struct Landmarks: Decodable {
        let rightWrist, rightPIP, gripForward, gripBend, palmAcross, palmForward, kissTip: SIMD3<Float>
        var stickerWaveStageRotation, stickerKissStageRotation: SIMD4<Float>?
        var stickerWavePalmAcross, stickerWavePalmForward, stickerKissPalmAcross, stickerKissPalmForward, stickerKissTip: SIMD3<Float>?
    }
    private let resource: String
    private let marks: Landmarks
    private let palms: simd_quatf
    private let grips: [simd_quatf]
    private let kiss, blow: simd_quatf
    private let stickerWave, stickerKiss: simd_quatf?
    private struct LoadedHands: Sendable {
        let gpu: StudioGPU
        let meshes: [LumaHandGeometry]
        let stickers: [String: [LumaStickerHand?]]
    }
    @ObservationIgnored private var loading: Task<LoadedHands, Error>?
    private(set) var gpu: StudioGPU?
    private var meshes: [LumaHandGeometry] = []
    private var stickers: [String: [LumaStickerHand?]] = [:]
    private var surfaces: LumaStickerHandSurface.Library = [:]
    @ObservationIgnored private var loadedAllAnimations = false
    init(layout: LumaNotchLayout) {
        let chest = Landmarks(rightWrist: [-0.00322,-0.01109,0.00383], rightPIP: [0.01485,-0.00226,0.11777],
            gripForward: [0.16883,-0.24594,0.95447], gripBend: [0.00358,-0.05631,-0.00984],
            palmAcross: [0.0706213,0.0025224,0.0056291], palmForward: [0.00821,0.00195,0.04688],
            kissTip: [0.0173933,-0.0389712,0.1481948])
        resource = "Luma-Bzls-hands"
        let landmarksURL = Bundle.module.url(forResource: resource + "-continuous", withExtension: "json")
            ?? Bundle.module.url(forResource: resource, withExtension: "json")
        let m = landmarksURL
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Landmarks.self, from: $0) } ?? chest
        marks = m
        grips = [Float(1), -1].map { sign in
            let side = SIMD3<Float>(sign,1,1), f = simd_normalize(m.gripForward * side)
            let across = simd_normalize(simd_cross(f, m.gripBend * side))
            return simd_quatf(simd_float3x3(columns: (across, simd_cross(f, across), f))).inverse
        }
        func palmBasis(across: SIMD3<Float>, forward: SIMD3<Float>) -> simd_quatf {
            let across = simd_normalize(across)
            let finger = simd_normalize(forward - simd_dot(forward, across) * across)
            return simd_quatf(simd_float3x3(columns: (across, finger, simd_cross(across, finger))))
        }
        func retarget(_ stage: SIMD4<Float>?, across: SIMD3<Float>?, forward: SIMD3<Float>?) -> simd_quatf? {
            guard let stage, let across, let forward else { return nil }
            return simd_normalize(simd_quatf(vector: stage)) * palmBasis(across: across, forward: forward).inverse
        }
        palms = palmBasis(across: m.palmAcross, forward: m.palmForward).inverse
        stickerWave = retarget(m.stickerWaveStageRotation, across: m.stickerWavePalmAcross, forward: m.stickerWavePalmForward)
        stickerKiss = retarget(m.stickerKissStageRotation, across: m.stickerKissPalmAcross, forward: m.stickerKissPalmForward)
        kiss = simd_quatf(angle: -1.21, axis: [0,0,1]) * simd_quatf(angle: 2.55, axis: [0,1,0])
            * simd_quatf(angle: 0.14, axis: [1,0,0]) * palms
        let send = simd_normalize(SIMD3<Float>(-0.64,-0.23,0.73))
        let thumb = simd_normalize(simd_cross(send, SIMD3<Float>(0.13,0.96,0.28)))
        blow = simd_quatf(simd_float3x3(columns: (thumb, send, simd_cross(thumb,send)))) * palms
    }
    func loadRestingHands(reusing source: LumaNotchHandScene? = nil) async {
        guard meshes.isEmpty else { return }
        if let source, source.resource == resource {
            if let cachedGPU = source.gpu, !source.meshes.isEmpty {
                gpu = cachedGPU
                meshes = source.meshes
                stickers = source.stickers
                return
            }
            if loading == nil { loading = source.loading }
        }
        if loading == nil {
            let pinch = marks.rightPIP + marks.gripBend * 0.40
            loading = Task { [resource] in
                let device = try await StudioGPU.shared.value
                let meshes = try await LumaHandGeometry.load(resource + "-continuous", rightPinch: pinch, device: device)
                let stickers = try LumaStickerHand.load(resource)
                return LoadedHands(gpu: device, meshes: meshes, stickers: stickers)
            }
        }
        if let loaded = try? await loading?.value {
            gpu = loaded.gpu
            meshes = loaded.meshes
            stickers = loaded.stickers
        }
        loading = nil
    }

    func load() async {
        await loadRestingHands()
        await loadAnimation(for: nil)
    }

    func retainAnimations(for ids: Set<String>) {
        if surfaces.keys.contains(where: { !ids.contains($0) }) {
            surfaces = surfaces.filter { ids.contains($0.key) }
            loadedAllAnimations = false
        }
    }

    func loadAnimation(for stickerID: String?, keepPrevious: Bool = true) async {
        guard meshes.count == 2 else { return }
        if !keepPrevious {
            surfaces = surfaces.filter { $0.key == stickerID }
            loadedAllAnimations = false
        }
        if loadedAllAnimations { return }
        if let stickerID, surfaces[stickerID] != nil { return }
        do {
            let bank: LumaStickerHandSurface.Bank
            if let stickerID {
                bank = try await LumaStickerHandSurface.load(stickerID: stickerID)
                if bank.poses.isEmpty {
                    surfaces[stickerID] = [:]
                    return
                }
            } else {
                bank = try await LumaStickerHandSurface.shared.value
            }
            for (index, side) in ["R", "L"].enumerated() where bank.indices[side] != nil {
                let mesh = meshes[index]
                let indices = Data(bytesNoCopy: mesh.indices.contents(), count: mesh.indexCount * 4, deallocator: .none)
                guard bank.indices[side] == indices,
                      bank.poses.values.allSatisfy({ $0[side].map { $0.count == mesh.count } ?? true })
                else { throw StudioRenderError.ended }
            }
            surfaces.merge(bank.poses) { _, new in new }
            if stickerID == nil { loadedAllAnimations = true }
        } catch {
            Self.log.error("Could not load continuous hand animation for \(self.resource, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    func kissPalm(of hand: LumaStageHand) -> SIMD3<Float> {
        let palm = hand.model * SIMD4(marks.rightWrist + marks.palmForward * 1.28, 1)
        return SIMD3(palm.x, palm.y, palm.z)
    }

    func kissWristOffset() -> CGPoint {
        let tip = (stickerKiss ?? kiss).act((marks.stickerKissTip ?? marks.kissTip) - marks.rightWrist) * Self.pointsPerMetre
        return CGPoint(x: -CGFloat(tip.x), y: CGFloat(tip.y))
    }

    struct BoardGrip {
        let contact: SIMD3<Float>
        let knuckles: SIMD3<Float>
        let radius: Float
        static let boardRotation = simd_quatf(angle: .pi / 6, axis: [1, 0, 0])

        func submergedTop(in camera: LumaStageCamera, edge: CGFloat) -> CGFloat {
            // The hand turns from fingers-up to the board grip below the lip.
            // Bound that entire rotation, including the intermediate finger shapes.
            let lip = edge + 4
            let slope = Float(camera.size.height / 2 - lip) / camera.distance
            let perspective = 1 - LumaMessageBoardMotion.pickupDepth / camera.distance
            return lip + CGFloat(radius * sqrt(1 + slope * slope) / perspective)
        }
    }

    func boardGrip(for hand: LumaStageHand, side: LumaHandSide) -> BoardGrip {
        let mirror = SIMD3<Float>(side == .left ? 1 : -1, 1, 1)
        let roots = hand.model * SIMD4((marks.rightPIP - marks.gripForward) * mirror, 1)
        let contact = hand.model * SIMD4(hand.mesh.pinch, 1)
        return BoardGrip(contact: SIMD3(contact.x, contact.y, contact.z),
                         knuckles: SIMD3(roots.x, roots.y, roots.z),
                         radius: hand.mesh.gripRadius * simd_length(hand.model.columns.0))
    }

    func holdMessageBoard(_ frame: LumaMessageBoardMotion.Frame, grip: BoardGrip, edge: CGFloat,
                          in camera: LumaStageCamera, avatar: LumaAvatarTransform, hand: inout LumaStageHand) {
        // Seat the root of the four fingers just inside the lip. Cross on the
        // viewing ray through those knuckles so perspective cannot lift them off it.
        let root = grip.knuckles
        let rootForContact = camera.point(CGPoint(x: 0, y: edge + 2), at: root.z)
        let settling = SIMD3<Float>(0, min(0, rootForContact.y - root.y) * frame.release, 0)
        let seated = root + settling
        let projected = camera.project(SIMD4(seated, 1))
        let behind = camera.point(CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y)),
                                  at: min(root.z - 16, LumaMessageBoardMotion.pickupDepth))
        let tucked = grip.contact + settling + (behind - seated) * frame.cross
        let board = camera.point(avatar.actorPoint(for: frame.gripPoint), at: frame.boardDepth)
        let target = tucked + (board - tucked) * frame.reach
        let turn = simd_slerp(Self.identity, BoardGrip.boardRotation, frame.grasp)
        hand.transform(around: grip.contact, by: turn, translation: target - grip.contact)

        // Shrink the front mask to the lip as the curled pads roll off it.
        // Keep normal palm occlusion until the hand closes on the hidden board.
        hand.fingerRelease = frame.release
        hand.rimGrip *= 1 - frame.grasp
        let front = hand.phaseVisibility.x
        let canvasSpan = Float(max(1, max(camera.size.width, camera.size.height)))
        let rimPadding = min(front, 2 * grip.radius / canvasSpan)
        let curled = 1 - frame.release
        hand.phaseVisibility.x = frame.handOpeningVisibility + rimPadding * curled + (front - rimPadding) * pow(curled, 8)
        hand.phaseVisibility.y = hand.phaseVisibility.y * curled + frame.grasp

        let samples = hand.mesh.fingerExtension
        let step = Float(samples.count) * frame.release * (1 - frame.grasp)
        for i in hand.weights.indices { hand.weights[i] *= 1 - frame.release }
        for (i, pose) in samples.enumerated() {
            hand.weights[pose] += frame.release * max(0, 1 - abs(step - Float(i + 1)))
        }
    }

    func hasActionHand(for kind: LumaNotchGesture.Kind) -> Bool {
        if kind == .kiss || kind.stickerID == "person_waving" { return true }
        return stickers[kind.stickerID]?.contains(where: { $0 != nil }) == true
    }

    func placed(in camera: LumaStageCamera, grips points: [CGPoint], edge: CGFloat, reveal: LumaNotchReveal,
                scale: CGFloat, appearance: StudioLook, tuning: LumaNotchTuning.Values?, gesture: LumaNotchGesture?,
                waveTarget: CGPoint?, cuff: SIMD3<Float>?, restingCuff: SIMD3<Float>,
                mouth: CGPoint?, send: CGPoint?, headHeight: CGFloat = 150, mouthDepth: Float? = nil) -> [LumaStageHand] {
        guard meshes.count == 2, reveal.handVisibility > 0,
              let rgb = StudioCatalog.bundled?.palette.skinRGB(appearance.skin, shade: appearance.shade) else { return [] }
        func linear(_ c: Double) -> Float { Float(c <= 0.04045 ? c / 12.92 : pow((c+0.055)/1.055,2.4)) }
        let skin = SIMD4(linear(rgb[0]), linear(rgb[1]), linear(rgb[2]), Float(reveal.handVisibility))
        let curl = Float(reveal.curl * (tuning?.fingerCurl ?? 1))
        let behind = 1 - Self.smooth(Float(reveal.handVisibility)) * (0.72 + 0.28 * Self.smooth(min(1, curl/0.72)))
        let lift = gesture?.release ?? 0, sendMix = gesture?.blow ?? 0
        let isKiss = gesture?.kind == .kiss
        let handID = gesture?.kind.stickerID
        let isWave = handID == "person_waving"
        let pair = handID.flatMap { stickers[$0] }
        let frames = handID.flatMap { LumaStickerHandFrame.catalog[$0] }
        let swing = min(1,max(-1,gesture?.swing ?? 0))
        return LumaHandSide.allCases.enumerated().map { index, side in
            func pose(_ action: LumaNotchPreviewAction) -> LumaHandTransform { tuning?[action, side] ?? .init() }
            let viewerLeft = side == .left
            let size = Float(scale * (viewerLeft ? tuning?.leftHandScale ?? 1 : tuning?.rightHandScale ?? 1))
            let metre = size * Self.pointsPerMetre
            let anchor = marks.rightPIP * SIMD3<Float>(viewerLeft ? 1 : -1,1,1)
            let grip = pose(.grip)
            let reach = pose(.reveal)
            let revealAmount = 1 - Self.smooth(Float(min(1, max(0, (reveal.progress - 0.5)/0.5))))
            let correction = simd_slerp(Self.identity, reach.rotation, revealAmount)
            var orient = correction * grip.rotation * simd_quatf(angle: Float(tuning?.gripTilt ?? 0) * .pi / 180, axis: [1,0,0]) * grips[index]
            var handSize = Float(grip.scale) * (1 + Float(reach.scale - 1) * revealAmount)
            let base = CGPoint(x: points[index].x, y: points[index].y - CGFloat((8+6*behind)*size))
            var pivot = camera.point(base, at: -38*behind*size) + grip.translation + reach.translation * revealAmount
            var weights = [Float](repeating: 0, count: meshes[index].poseCount)
            let localWrist = marks.rightWrist * SIMD3<Float>(viewerLeft ? 1 : -1, 1, 1)
            let held = pivot + orient.act(localWrist-anchor) * (metre*handSize)
            let reference = pair?[index]
            let source = frames?[index]
            let surface = handID.flatMap { surfaces[$0]?[viewerLeft ? "R" : "L"] }
            let isLegacyGesture = (isKiss || isWave) && (frames == nil || surfaces.isEmpty)
            // Only a hand present in the sticker leaves its grip.
            let legacySide: LumaHandSide = isWave ? .right : .left
            let participates = isLegacyGesture ? side == legacySide : surface != nil && reference != nil
            let moving = participates && (!isWave || side == .right) ? lift : 0
            // Pass through the authored half-open hand before blending to the sticker.
            // The intermediate poses keep the knuckles round while the grip unrolls.
            let fingerProgress = Self.smooth(min(1, moving * 1.24))
            let stickerMix = Self.smooth(min(1, max(0, (fingerProgress - 0.32) / 0.68)))
            func morph(start: Int, count: Int, step: Float, gain: Float) {
                for i in 1...count { weights[start+i-1] = max(0,1-abs(step-Float(i))) * gain }
            }
            morph(start: 0, count: 8, step: 8*(1-curl), gain: max(0,1-4*fingerProgress))
            var stickerSurface: LumaStageStickerHand?
            if let gesture, !isLegacyGesture, let handID, let reference, let surface, moving > 0 {
                let adjustment = pose(gesture.tuningPose)
                let sign: Float = viewerLeft ? -1 : 1
                let cameraRotation = source.map { simd_normalize(simd_quatf(vector: $0.rotation)) } ?? Self.identity
                let authoredOrientation = cameraRotation * simd_normalize(simd_quatf(vector: reference.rotation))
                let wave = isWave ? swing * Float(tuning?.waveSwing ?? 1) : 0
                let waveRotation = simd_quatf(angle: 0.23*wave, axis: [0,0,1])
                    * simd_quatf(angle: 0.11*wave, axis: [0,1,0])
                var endOrientation = adjustment.rotation * waveRotation * authoredOrientation
                let h = Float(headHeight)
                var reach = held
                var endScale = Float(adjustment.scale)
                let localUnit = source?.palm == nil ? reference.posedSpan : simd_length(marks.palmAcross)
                var handOffset = adjustment.translation
                if let mouth, let source {
                    let offset = source.offset * h
                    let target = CGPoint(x: mouth.x + CGFloat(offset.x + wave * 3),
                                         y: mouth.y - CGFloat(offset.y))
                    let depth = min(camera.distance * 0.60, (mouthDepth ?? 0) + offset.z)
                    let projectedSize = source.palm.map { $0 / max(0.001, simd_length(marks.palmAcross)) }
                        ?? (source.span ?? 0.53) / max(0.001, reference.posedSpan)
                    let userSize = Float(tuning?.handsScale ?? 1)
                        * Float(viewerLeft ? tuning?.leftHandScale ?? 1 : tuning?.rightHandScale ?? 1)
                    endScale *= projectedSize * h * (1 - depth / camera.distance) * userSize / max(0.001, metre)
                    reach = camera.point(target, at: depth)
                    let rigTip = handID == "chefs_kiss" ? marks.stickerKissTip : reference.tip
                    let tipOffset = surface.tip.map { authoredOrientation.inverse.act($0) * localUnit }
                        ?? rigTip.map { $0 - localWrist }
                    if let touch = source.contact, let tipOffset {
                        let goal = CGPoint(x: mouth.x + CGFloat(touch.x * h), y: mouth.y - CGFloat(touch.y * h))
                        let point = camera.point(goal, at: (mouthDepth ?? 0) + touch.z * h)
                        let delta = endOrientation.act(tipOffset) * (metre*endScale)
                        var contact = point - delta
                        if let view = source.view, surface.tip != nil {
                            let units = max(0.001, localUnit * metre * endScale)
                            let sourceDepth = max(0.25, 1 - delta.z * view.z / units)
                            let screenScale = 1 / (sourceDepth * (1 - contact.z/camera.distance))
                            let dx = (delta.x + view.x*delta.z)*screenScale
                            let dy = (delta.y + view.y*delta.z)*screenScale
                            let wristScreen = CGPoint(x: goal.x-CGFloat(dx), y: goal.y+CGFloat(dy))
                            contact = camera.point(wristScreen, at: contact.z)
                        }
                        let contactWeight: Float = handID == "chefs_kiss" || handID == "shushing_face" ? 1 : 0.66
                        reach += (contact - reach) * contactWeight
                    }
                    if isKiss, let send {
                        let release = pose(.blow)
                        let away = camera.point(send, at: 32*size)
                        reach += (away - reach) * sendMix + SIMD3<Float>(0, 8, 13) * (4 * sendMix * (1-sendMix) * size)
                        handOffset += (release.translation-handOffset)*sendMix
                        endOrientation = simd_slerp(endOrientation, release.rotation * blow, sendMix)
                        endScale *= 1 + (Float(release.scale/adjustment.scale)-1)*sendMix
                    }
                } else if let mouth {
                    reach = camera.point(mouth) + SIMD3<Float>(0, -0.19, -0.27) * h + reference.wrist * (h * 0.58)
                }
                let arc = SIMD3<Float>(sign*6, 8, 13) * (4*moving*(1-moving)*size)
                let wrist = held + (reach + handOffset - held)*lift + arc
                orient = simd_slerp(orient,endOrientation,lift)
                handSize += (endScale-handSize)*lift
                pivot = wrist - orient.act(localWrist-anchor) * (metre*handSize)
                // Register the two grip coordinate systems before turning the wrist.
                // The palm rotates rigidly while the fingers follow the sampled joints.
                let turn = Self.smooth(moving)
                let gripRotation = simd_normalize(simd_quatf(vector: reference.gripRotation))
                let clipRotation = simd_slerp(gripRotation, authoredOrientation.inverse, turn)
                let unit = reference.gripScale + (localUnit-reference.gripScale)*turn
                let factor = metre * handSize
                let units = factor * unit
                var transform = simd_float4x4(orient * clipRotation)
                    * simd_float4x4(diagonal: SIMD4(units, units, units, 1))
                let origin = orient.act(reference.gripOrigin-localWrist) * (factor*(1-turn))
                transform.columns.3 = SIMD4(wrist + origin, 1)
                let lens = source?.view.map { SIMD4($0.x, $0.y, $0.z/max(units,0.001), camera.distance) } ?? .zero
                let blend = Self.smooth(min(1, moving / 0.27))
                var track = surface.main, progress = moving
                if isKiss, sendMix > 0, let release = surface.release, let returning = surface.returning {
                    track = sendMix >= 1 ? returning : release
                    progress = sendMix >= 1 ? 1-moving : sendMix
                }
                stickerSurface = LumaStageStickerHand(surface: surface, track: track, model: transform,
                    progress: progress, fitAmount: blend, opticalBlend: turn, lens: lens)
            } else if isLegacyGesture && moving > 0 {
                var wrist = held
                let endRotation: simd_quatf
                let endScale: Float
                if isKiss {
                    let reference = meshes[index].hasStickerMorphs && stickerKiss != nil ? stickerMix : 0
                    morph(start: 12,count:4,step:4*fingerProgress,gain:(1-sendMix)*(1-reference))
                    morph(start: 16,count:4,step:4*fingerProgress,gain:sendMix)
                    if meshes[index].hasStickerMorphs { weights[21] = reference * (1 - sendMix) }
                    let contact = pose(.kiss), release = pose(.blow)
                    let a = contact.rotation * (stickerKiss ?? kiss), b = release.rotation * blow
                    endRotation = simd_slerp(a,b,sendMix)
                    endScale = Float(contact.scale) + Float(release.scale-contact.scale)*sendMix
                    if let mouth, let send {
                        // The selected fingertip touches the moving lip in XYZ at zero offset.
                        let fingertip = marks.stickerKissTip ?? marks.kissTip
                        let atLip = camera.point(mouth, at: (mouthDepth ?? 0) + 2) + contact.translation
                            - a.act(fingertip-marks.rightWrist) * (metre*Float(contact.scale))
                        let away = camera.point(send, at: 32*size) + release.translation
                        let kissArc = SIMD3<Float>(0, 8, 13) * (size * 4 * sendMix * (1-sendMix))
                        wrist += (atLip + (away-atLip)*sendMix + kissArc - held)*moving
                    }
                } else {
                    let reference = meshes[index].hasStickerMorphs && stickerWave != nil ? stickerMix : 0
                    morph(start:8,count:4,step:4*fingerProgress,gain:1-reference)
                    if meshes[index].hasStickerMorphs { weights[20] = reference }
                    let t = pose(.wave), s = swing * Float(tuning?.waveSwing ?? 1)
                    let authored = (stickerWave ?? palms).vector
                    let mirrored = simd_quatf(vector: authored * SIMD4(1, -1, -1, 1))
                    endRotation = t.rotation * simd_quatf(angle: -0.36*s,axis:[0,0,1])
                        * simd_quatf(angle: -0.18*s,axis:[0,1,0]) * mirrored
                    endScale = Float(t.scale)
                    if let waveTarget {
                        let raised = camera.point(waveTarget, at: held.z + 32*size) + t.translation
                        wrist += (raised - held) * moving
                    }
                }
                // Make clearance over the sill, then approach the face from the front.
                if let cuff, !isKiss || mouth == nil {
                    wrist = cuff + (held - restingCuff) * (1 - moving)
                } else {
                    wrist += SIMD3<Float>(-8, 5, 14) * (size * 4 * moving * (1-moving))
                }
                orient = simd_slerp(orient,endRotation,moving)
                handSize += (endScale-handSize)*moving
                pivot = wrist - orient.act(localWrist-anchor) * (metre*handSize)
            } else if let gesture, !isWave {
                // Wave leaves the viewer-left hand at its exact grip, including for older saved tuning.
                let a = pose(gesture.tuningPose), b = isKiss ? pose(.blow) : a
                let strength = gesture.tuningStrength
                pivot += (a.translation + (b.translation-a.translation)*sendMix)*strength
                orient = simd_slerp(Self.identity,simd_slerp(a.rotation,b.rotation,sendMix),strength)*orient
                handSize *= 1 + Float(a.scale-1 + (b.scale-a.scale)*Double(sendMix))*strength
            }
            let factor = metre*handSize
            var model = simd_float4x4(orient) * simd_float4x4(diagonal: SIMD4(factor,factor,factor,1))
            model.columns.3 = SIMD4(pivot - orient.act(anchor)*factor,1)
            let sillY = Float(camera.size.height/2-edge)
            let sill = SIMD4(sillY, (-8-120*moving)*size, sillY-(12+13*(1-curl)+72*moving)*size, moving)
            // Seat the thumb before the last part of the fingertips' return.
            let rimGrip = 1 - Self.smooth(min(1, max(0, (moving - 0.22) / 0.44)))
            return LumaStageHand(mesh: meshes[index], model: model, skin: skin, weights: weights, sill: sill,
                                 wrist: pivot + orient.act(localWrist-anchor)*factor, restingWrist: held,
                                 rimGrip: rimGrip, followsSticker: moving > 0 && (source != nil || (isKiss && mouth != nil)), surface: stickerSurface)
        }
    }

    private static let identity = simd_quatf(angle: 0, axis: [0,0,1])
    private static func smooth(_ x: Float) -> Float { x*x*(3-2*x) }
}

