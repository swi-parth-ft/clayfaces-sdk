import Foundation
import simd

/// Poses the sleeves against the sill and frames the dressed avatar from crown to chest.
nonisolated enum StudioNotchBody {
    struct ActionArm {
        let wrist: SIMD3<Float>
        let forearm: simd_float4x4
        let lift: Float
    }

    private struct ActionVertex {
        var bind = SIMD4<Float>.zero
        var normal = SIMD4<Float>.zero
        var skin: UInt32 = 0
        var armMask: UInt32 = 0
    }
    static let actionVertexStride = MemoryLayout<ActionVertex>.stride

    private struct BoneSection {
        let start, end, direction: SIMD3<Float>
        let length: Float

        init(from start: SIMD3<Float>, to end: SIMD3<Float>) {
            self.start = start
            self.end = end
            length = simd_distance(start, end)
            direction = (end - start) / length
        }

        func project(_ point: SIMD3<Float>) -> (progress: Float, radial: SIMD3<Float>) {
            let offset = point - start
            let along = simd_dot(offset, direction)
            return (along / length, offset - along * direction)
        }
    }

    static let defaultLipPoint = SIMD3<Float>(0, -0.155, -0.1165)
    private static let lipSourceIDs: Set<UInt32> = [7848, 7861, 8110, 8123, 16862, 16869, 17112, 17131]
    private static let neck = SIMD3<Float>(0, 0, -0.20)
    private static let bodyScale = SIMD3<Float>(0.98, 0.97, 0.80)
    static let actionElbow = SIMD3<Float>(-0.20, -0.40, -0.31)
    static let actionForearmRadius = restingLower.length
    private static let sourceLower = BoneSection(from: [-0.37, -0.01, -0.52], to: [-0.49, -0.09, -0.61])
    private static let restingLower = BoneSection(from: actionElbow, to: wristPoint(side: -1))
    private static let lowerCrossSection = simd_quatf(from: sourceLower.direction, to: restingLower.direction)
    private static let sourceKeyLight = SIMD3<Float>(0, -0.876, 0.483)

    // Blender's full-body packets carry the distant body camera. The bundled
    // portrait supplies the editor viewpoint when a separate head matrix is absent.
    private static let referencePortrait: Data? = {
        struct Portrait: Decodable { let matrix: Data }
        guard let url = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return (try? PropertyListDecoder().decode(Portrait.self, from: data))?.matrix
    }()

    static func wristPoint(side: Float) -> SIMD3<Float> {
        stature(reachWrist(side: side))
    }

    static func actionElbow(side: Float) -> SIMD3<Float> {
        actionElbow * actionReflection(side: side)
    }

    static func actionWrist(toward target: SIMD3<Float>, side: Float = -1) -> SIMD3<Float> {
        let elbow = actionElbow(side: side)
        let offset = target - elbow
        let distance = simd_length(offset)
        guard distance.isFinite, distance > 1e-6 else { return wristPoint(side: side) }
        return elbow + (actionForearmRadius / distance) * offset
    }

    static func actionArm(toward target: SIMD3<Float>, side: Float = -1) -> ActionArm {
        let wrist = wristPoint(side: side)
        let elbow = actionElbow(side: side)
        let reachedWrist = actionWrist(toward: target, side: side)
        let displacement = simd_distance(target, wrist)
        guard displacement > 1e-6 else {
            return ActionArm(wrist: wrist, forearm: matrix_identity_float4x4, lift: 0)
        }
        let direction = (reachedWrist - elbow) / actionForearmRadius
        let rotation = simd_quatf(from: restingLower.direction * actionReflection(side: side), to: direction)
        var forearm = simd_float4x4(rotation)
        // Carry the bent forearm to the authored wrist without stretching its mesh.
        let translation = target - reachedWrist
        forearm.columns.3 = SIMD4(elbow + translation - rotation.act(elbow), 1)
        return ActionArm(wrist: target, forearm: forearm, lift: smoothstep(0, 0.095, displacement))
    }

    private static func actionReflection(side: Float) -> SIMD3<Float> {
        SIMD3(side < 0 ? 1 : -1, 1, 1)
    }

    /// Fit the complete standalone editor head in the notch, leaving space below the chin.
    static func headPacket(_ data: Data) -> Data? {
        guard var packet = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let vertices = packet["vertices"] as? Data, !vertices.isEmpty, vertices.count.isMultiple(of: 16),
              let camera = packet["matrix"] as? Data, camera.count == MemoryLayout<simd_float4x4>.size,
              let head = packet["headIndexCount"] as? Int, let opaque = packet["opaqueIndexCount"] as? Int,
              head > 0, head == opaque else { return nil }
        let portrait = camera.withUnsafeBytes { $0.loadUnaligned(as: simd_float4x4.self) }
        let count = vertices.count / 16
        var low = SIMD2<Float>(repeating: .infinity)
        var high = SIMD2<Float>(repeating: -.infinity)
        // Centerline skin landmarks on the base mesh, also used by older packets without source IDs.
        var crown = SIMD4<Float>(0, 0.012, 0.179, 1)
        var chin = SIMD4<Float>(0, -0.115, -0.182, 1)
        let sourceIDs = (packet["oralSourceIDs"] ?? packet["pigmentSources"]) as? Data
        sourceIDs?.withUnsafeBytes { ids in
            vertices.withUnsafeBytes { bytes in
                for index in 0..<min(count, ids.count / 4) {
                    switch ids.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self) {
                    case 18573: crown = bytes.loadUnaligned(fromByteOffset: index * 16, as: SIMD4<Float>.self)
                    case 18415: chin = bytes.loadUnaligned(fromByteOffset: index * 16, as: SIMD4<Float>.self)
                    default: break
                    }
                }
            }
        }
        vertices.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 16) {
                let p = portrait * bytes.loadUnaligned(fromByteOffset: offset, as: SIMD4<Float>.self)
                guard p.w > 0 else { continue }
                let xy = SIMD2(p.x, p.y) / p.w
                low = simd_min(low, xy)
                high = simd_max(high, xy)
            }
        }
        let extents = high - low
        guard extents.x.isFinite, extents.y.isFinite, extents.x > 0, extents.y > 0 else { return nil }
        let scale = min(1.56 / extents.y, 2.32 / extents.x)
        let center = (low + high) * 0.5
        var crop = matrix_identity_float4x4
        crop[0].x = scale
        crop[1].y = scale
        crop[3].x = -center.x * scale
        crop[3].y = 0.06 - center.y * scale
        let matrix = crop * portrait
        let lip = lipPoint(in: vertices, sourceIDs: sourceIDs, headCount: count)
        let projectedCrown = matrix * crown
        let projectedChin = matrix * chin
        packet["notchHeadHeightFraction"] = (projectedCrown.y / projectedCrown.w - projectedChin.y / projectedChin.w) * 0.5
        packet["matrix"] = withUnsafeBytes(of: matrix) { Data($0) }
        packet["notchHeadVertexCount"] = count
        packet["notchLipPoint"] = withUnsafeBytes(of: SIMD4(lip, 1)) { Data($0) }
        return try? PropertyListSerialization.data(fromPropertyList: packet, format: .binary, options: 0)
    }

    static func packet(_ data: Data) -> Data? {
        guard var packet = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              var vertices = packet["vertices"] as? Data, vertices.count.isMultiple(of: 16),
              let indices = packet["indices"] as? Data, indices.count.isMultiple(of: 12),
              let head = packet["headIndexCount"] as? Int, let opaque = packet["opaqueIndexCount"] as? Int,
              let camera = packet["portraitMatrix"] as? Data ?? referencePortrait,
              camera.count == MemoryLayout<simd_float4x4>.size,
              head >= 0, head < opaque, opaque <= indices.count / 4,
              head.isMultiple(of: 3), opaque.isMultiple(of: 3) else { return nil }

        let firstBody = indices.withUnsafeBytes { bytes in
            stride(from: head * 4, to: opaque * 4, by: 4).lazy.map {
                Int(bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self))
            }.min()
        }
        let count = vertices.count / 16
        guard let firstBody, firstBody > 0, firstBody < count else { return nil }

        let portrait = camera.withUnsafeBytes { $0.loadUnaligned(as: simd_float4x4.self) }
        let lipPoint = lipPoint(in: vertices, sourceIDs: (packet["oralSourceIDs"] ?? packet["pigmentSources"]) as? Data,
                                headCount: firstBody)
        let skin = bodySkin(in: packet, firstBody: firstBody, count: count)
        let hasSkin = skin.contains(true)
        let sourceNormals = actionNormals(vertices: vertices, indices: indices, head: head, opaque: opaque,
                                          firstBody: firstBody, skinVertices: skin)
        let skinColor = hasSkin ? actionSkinColor(vertices: vertices, colors: packet["colors"] as? Data,
                                                 indices: firstBody..<count, skin: skin, normals: sourceNormals.skin) : nil
        var crown = -Float.infinity
        var actionVertices = [ActionVertex](repeating: ActionVertex(), count: count - firstBody)
        vertices.withUnsafeMutableBytes { bytes in
            for index in 0..<count {
                let offset = index * 16
                let v = bytes.loadUnaligned(fromByteOffset: offset, as: SIMD4<Float>.self)
                if index < firstBody {
                    let clip = portrait * v
                    if clip.w > 0 { crown = max(crown, clip.y / clip.w) }
                } else {
                    let point = SIMD3(v.x, v.y, v.z)
                    let resting = putArmAtSide(point)
                    let influence = armInfluence(point)
                    let posed = stature(reachingArm(point, resting: resting, influence: influence))
                    bytes.storeBytes(of: SIMD4(posed, 1), toByteOffset: offset, as: SIMD4<Float>.self)
                    let normals = skin[index] ? sourceNormals.skin : sourceNormals.material
                    actionVertices[index - firstBody] = actionVertex(at: point, normal: normals[point] ?? .zero, influence: influence,
                                                                    skin: skin[index], hasSkin: hasSkin)
                }
            }
        }

        // Crop in the editor's projected image. The physical wrist sits just
        // below the sill, and the upper margin follows the visible bust height.
        let rim = portrait * SIMD4(wristPoint(side: 1) + SIMD3(0, 0, 0.025), 1)
        guard rim.w > 0 else { return nil }
        let sill = rim.y / rim.w
        guard crown.isFinite, sill.isFinite, crown > sill else { return nil }
        let top = crown + 0.05 * (crown - sill)
        let scale = 2 / (top - sill)
        var crop = matrix_identity_float4x4
        crop[0].x = scale
        crop[1].y = scale
        crop[3].y = -(top + sill) * scale / 2
        var matrix = crop * portrait
        packet["notchHeadVertexCount"] = firstBody
        packet["notchActionVertices"] = actionVertices.withUnsafeBytes { Data($0) }
        packet["notchArmSkinColor"] = skinColor.map { withUnsafeBytes(of: SIMD4($0, 1)) { Data($0) } }
        packet["notchLipPoint"] = withUnsafeBytes(of: SIMD4(lipPoint, 1)) { Data($0) }
        packet["vertices"] = vertices
        packet["matrix"] = withUnsafeBytes(of: &matrix) { Data($0) }
        return try? PropertyListSerialization.data(fromPropertyList: packet, format: .binary, options: 0)
    }

    private static func bodySkin(in packet: [String: Any], firstBody: Int, count: Int) -> [Bool] {
        var skin = [Bool](repeating: false, count: count)
        if let length = packet["bodySkinVertexCount"] as? Int, (1...(count - firstBody)).contains(length) {
            for index in firstBody..<(firstBody + length) { skin[index] = true }
        } else if let vertices = packet["bodySkinVertices"] as? Data, vertices.count.isMultiple(of: 4) {
            vertices.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: 4) {
                    let index = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    if (firstBody..<count).contains(index) { skin[index] = true }
                }
            }
        }
        return skin
    }

    static func lipVertices(sourceIDs: Data?, headCount: Int) -> [Int] {
        guard let sourceIDs, headCount > 0, sourceIDs.count.isMultiple(of: 4) else { return [] }
        return sourceIDs.withUnsafeBytes { ids in
            (0..<min(headCount, ids.count / 4)).filter { index in
                lipSourceIDs.contains(ids.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
            }
        }
    }

    private static func lipPoint(in vertices: Data, sourceIDs: Data?, headCount: Int) -> SIMD3<Float> {
        // These skin samples bracket the lip seam on both sides of the face.
        let indices = lipVertices(sourceIDs: sourceIDs, headCount: headCount)
        let samples = vertices.withUnsafeBytes { points in
            indices.map { index in
                let p = points.loadUnaligned(fromByteOffset: index * 16, as: SIMD4<Float>.self)
                return SIMD3(p.x, p.y, p.z)
            }
        }
        guard samples.count >= 4 else { return defaultLipPoint }
        func median(_ axis: Int) -> Float {
            let coordinates = samples.map { $0[axis] }.sorted()
            return (coordinates[(coordinates.count - 1) / 2] + coordinates[coordinates.count / 2]) * 0.5
        }
        return SIMD3(median(0), median(1), median(2))
    }

    private static func actionNormals(vertices: Data, indices: Data, head: Int, opaque: Int, firstBody: Int,
                                      skinVertices: [Bool]) -> (skin: [SIMD3<Float>: SIMD3<Float>], material: [SIMD3<Float>: SIMD3<Float>]) {
        // UV seams can duplicate vertices at the same position. Accumulate
        // area-weighted normals across those seams within each material layer.
        var skin: [SIMD3<Float>: SIMD3<Float>] = [:]
        var material: [SIMD3<Float>: SIMD3<Float>] = [:]
        vertices.withUnsafeBytes { positions in
            indices.withUnsafeBytes { triangles in
                func point(_ index: Int) -> SIMD3<Float> {
                    let p = positions.loadUnaligned(fromByteOffset: index * 16, as: SIMD4<Float>.self)
                    return SIMD3(p.x, p.y, p.z)
                }
                for offset in stride(from: head * 4, to: opaque * 4, by: 12) {
                    let a = Int(triangles.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    let b = Int(triangles.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))
                    let c = Int(triangles.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self))
                    let count = positions.count / 16
                    guard a >= firstBody, b >= firstBody, c >= firstBody, a < count, b < count, c < count else { continue }
                    let pa = point(a), pb = point(b), pc = point(c)
                    guard min(pa.x, pb.x, pc.x) < -0.17 || max(pa.x, pb.x, pc.x) > 0.17 else { continue }
                    let normal = simd_cross(pb - pa, pc - pa)
                    if skinVertices[a] {
                        skin[pa, default: .zero] += normal
                        skin[pb, default: .zero] += normal
                        skin[pc, default: .zero] += normal
                    } else {
                        material[pa, default: .zero] += normal
                        material[pb, default: .zero] += normal
                        material[pc, default: .zero] += normal
                    }
                }
            }
        }
        return (skin, material)
    }

    private static func actionSkinColor(vertices: Data, colors: Data?, indices: Range<Int>,
                                        skin: [Bool], normals: [SIMD3<Float>: SIMD3<Float>]) -> SIMD3<Float>? {
        guard let colors, colors.count == vertices.count else { return nil }
        // The fitted skin can change both its hue and contrast. Read actual
        // key-lit arm samples so relighting preserves the selected complexion.
        let samples = vertices.withUnsafeBytes { positions in
            colors.withUnsafeBytes { pigments in
                indices.compactMap { index -> SIMD3<Float>? in
                    guard skin[index] else { return nil }
                    let offset = index * 16
                    let p = positions.loadUnaligned(fromByteOffset: offset, as: SIMD4<Float>.self)
                    guard (-0.49 ... -0.39).contains(p.x), let normal = normals[SIMD3(p.x, p.y, p.z)],
                          simd_dot(normal, sourceKeyLight) > 0.88 * simd_length(normal) else { return nil }
                    let color = pigments.loadUnaligned(fromByteOffset: offset, as: SIMD4<Float>.self)
                    return SIMD3(color.x, color.y, color.z)
                }
            }
        }
        guard !samples.isEmpty else { return nil }
        return samples.sorted { simd_dot($0, SIMD3(0.2126, 0.7152, 0.0722)) < simd_dot($1, SIMD3(0.2126, 0.7152, 0.0722)) }[samples.count / 2]
    }

    private static func actionVertex(at point: SIMD3<Float>, normal: SIMD3<Float>, influence: Float,
                                     skin: Bool, hasSkin: Bool) -> ActionVertex {
        let reflection = actionReflection(side: point.x)
        let p = point * reflection
        let x = -p.x
        let height = abs(p.z - armHeight(x))
        let grip = x >= 0.555 && height < 0.11
        let arm = grip ? 1 : max(influence, smoothstep(0.19, 0.33, x) * (1 - smoothstep(0.09, 0.17, height)))
        guard arm > 0 else { return ActionVertex() }

        let lower = sourceLower.project(p)
        let forearm = smoothstep(0, 0.30, lower.progress) * smoothstep(0.32, 0.405, x)
        let weight = grip ? 1 : arm * forearm
        guard weight > 0 else { return ActionVertex() }

        let trim = smoothstep(0.94, 1.10, lower.progress)
        let lowerCenter = restingLower.start + min(1, lower.progress) * (restingLower.end - restingLower.start)
        let lowerRadius = simd_length(lower.radial)
        let trimHand = skin || !hasSkin
        let wristRadius: Float = trimHand ? 0.024 : 0.044
        let limit = min(1, wristRadius / max(0.001, lowerRadius))
        let retainRadius = 1 + (limit - 1) * smoothstep(0.60, 1, lower.progress)
        let radial = lowerCrossSection.act(lower.radial) * (0.91 * retainRadius * (trimHand ? 1 - trim : 1))
        // The RealityKit hand supplies the moving palm. Collapse the authored
        // fingers beyond the skin's wrist plane, while retaining the sleeve cuff.
        let lowerPoint = trimHand && grip ? restingLower.end : lowerCenter + radial
        let normalLength = simd_length(normal)
        let sourceNormal = normalLength > 1e-9 ? normal / normalLength : SIMD3<Float>(0, -1, 0)
        let sourceLight = simd_dot(sourceNormal, sourceKeyLight)
        // Author both forearms in the same coordinates, then reflect right-side
        // positions and normals back onto the fitted chest mesh.
        let posedNormal = lowerCrossSection.act(sourceNormal * reflection) * reflection
        return ActionVertex(bind: SIMD4(lowerPoint * reflection, weight),
                            normal: SIMD4(posedNormal, sourceLight), skin: skin ? 1 : 0,
                            armMask: point.x < 0 ? 1 : 2)
    }

    private static func armHeight(_ x: Float) -> Float {
        -0.30 - 0.93 * (x - 0.18)
    }

    private static func armInfluence(_ p: SIMD3<Float>) -> Float {
        let x = abs(p.x)
        return smoothstep(0.17, 0.35, x) * (1 - smoothstep(0.08, 0.17, abs(p.z - armHeight(x))))
    }

    private static func putArmAtSide(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let x = abs(p.x)
        let weight = armInfluence(p)
        let angle = 0.60 * weight
        let dx = x - 0.18, dz = p.z + 0.30
        let direction: Float = p.x < 0 ? -1 : 1
        let px = 0.18 + dx * cos(angle) + dz * sin(angle)
        let pz = -0.30 - dx * sin(angle) + dz * cos(angle)
        return SIMD3(direction * px, p.y - 0.035 * weight, pz)
    }

    private static func reachingArm(_ p: SIMD3<Float>, resting: SIMD3<Float>, influence: Float) -> SIMD3<Float> {
        let x = abs(p.x)
        let side: Float = p.x < 0 ? -1 : 1
        let wrist = reachWrist(side: side)
        if x >= 0.555, abs(p.z - armHeight(x)) < 0.11 { return wrist }
        let shoulder = shoulder(side: side)
        let elbow = elbow(side: side)
        let t = min(1, max(0, (x - 0.18) / (0.555 - 0.18)))
        let center: SIMD3<Float>
        if t < 0.56 {
            center = shoulder + (elbow - shoulder) * (t / 0.56)
        } else {
            center = elbow + (wrist - elbow) * ((t - 0.56) / 0.44)
        }
        let oldCenter = putArmAtSide(SIMD3(side * x, -0.105, armHeight(x)))
        let target = center + (resting - oldCenter) * (1 - smoothstep(0.82, 1, t) * 0.65)
        return resting + (target - resting) * influence
    }

    private static func shoulder(side: Float) -> SIMD3<Float> {
        SIMD3(side * 0.18, -0.06, -0.30)
    }

    private static func elbow(side: Float) -> SIMD3<Float> {
        side < 0 ? neck + (actionElbow - neck) / bodyScale : SIMD3(side * 0.31, -0.095, -0.52)
    }

    private static func reachWrist(side: Float) -> SIMD3<Float> {
        // The cuff meets the sill in front of the upper chest.
        SIMD3(side * 0.24, -0.12, -0.355)
    }

    private static func stature(_ p: SIMD3<Float>) -> SIMD3<Float> {
        neck + (p - neck) * bodyScale
    }

    private static func smoothstep(_ low: Float, _ high: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }
}
