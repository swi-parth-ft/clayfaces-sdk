import ImageIO
import Metal
import simd

/// Sticker props are camera-facing image planes. Their transforms use the square
/// sticker frame, while depth orders the artwork against the live avatar.
nonisolated final class LumaStageStickerRenderer: @unchecked Sendable {
    fileprivate struct Axes: Decodable, Sendable {
        let x, y, z: Float?

        private enum CodingKeys: String, CodingKey { case x, y, z }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            x = try fields.decodeIfPresent(Double.self, forKey: .x).map(Float.init)
            y = try fields.decodeIfPresent(Double.self, forKey: .y).map(Float.init)
            z = try fields.decodeIfPresent(Double.self, forKey: .z).map(Float.init)
        }

        func xy(default value: Float) -> SIMD2<Float> {
            SIMD2(x ?? value, y ?? value)
        }
    }

    private struct Transform: Decodable {
        var scalar: Float?
        var axes: Axes?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let scalar = try? value.decode(Double.self) { self.scalar = Float(scalar) }
            else { axes = try value.decode(Axes.self) }
        }
    }

    private struct Config: Decodable {
        struct Shader: Decodable {
            let file: String
        }

        struct Prop: Decodable {
            let image, trail: String?
            let position, scale, rotation: Transform?
            let shaders: [Shader]?
            let adjustments: [String: [Adjustment]]?
        }

        let props: [Prop]?
    }

    fileprivate struct Adjustment: Decodable, Sendable {
        let options: [String]
        let position, scale: Axes?

        private enum CodingKeys: String, CodingKey { case value, position, scale }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if let value = try? fields.decode(String.self, forKey: .value) { options = [value] }
            else { options = try fields.decode([String].self, forKey: .value) }
            position = try fields.decodeIfPresent(Axes.self, forKey: .position)
            scale = try fields.decodeIfPresent(Axes.self, forKey: .scale)
        }
    }

    private struct Artwork: Decodable {
        let styles: [String: Config]
        let textures: [String: Data]
    }

    // The texture is populated once before sharing and is read only by draws.
    fileprivate struct Layer: @unchecked Sendable {
        let element: LumaStickerEffectMotion.Element
        let texture: MTLTexture
        let offset, scale: SIMD2<Float>
        let angle, z: Float
        let tintedCloud: Bool
        let adjustments: [String: [Adjustment]]
    }

    struct Style: Sendable {
        fileprivate let layers: [Layer]
    }

    private struct Quad {
        let clipFromQuad: simd_float4x4
        let region: SIMD4<Float>
        let depthOffset: SIMD2<Float>
        let opacity: Float
        let mask: UInt32
        let wing: SIMD4<Float>
    }

    private struct Draw {
        let layer: Layer
        let quad: Quad
        let sortDepth: Float
    }

    private let pipeline: MTLRenderPipelineState
    private let styles: [String: Style]

    init(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary, samples: Int) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "lumaStickerVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lumaStickerColor")
        descriptor.rasterSampleCount = samples
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = StudioGPU.colorPixelFormat
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.sourceAlphaBlendFactor = .one
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

        guard let url = Bundle.module.url(forResource: "LumaStickerArtwork", withExtension: "lumapack") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let artwork = try PropertyListDecoder().decode(Artwork.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        var textures = [String: MTLTexture]()
        var loaded = [String: Style]()
        for (id, config) in artwork.styles {
            let elements = LumaStickerEffectMotion.elements(for: id)
            var layers = [Layer]()
            for (index, prop) in (config.props ?? []).enumerated() {
                guard let image = prop.image, let data = artwork.textures[image] else { continue }
                guard let texture = textures[image] ?? Self.texture(data, device: device, queue: queue) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                textures[image] = texture
                let position = prop.position?.axes
                let scale = prop.scale?.scalar ?? 1
                let trail = prop.trail.flatMap { artwork.textures[$0] }.flatMap {
                    Self.texture($0, device: device, queue: queue)
                }
                for element in elements where element.kind == .overlay && element.sourceIndex == index {
                    guard let imageTexture = element.mask == .birdTrail ? trail : texture else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    layers.append(Layer(element: element, texture: imageTexture, offset: SIMD2(position?.x ?? 0, position?.y ?? 0),
                        scale: SIMD2(prop.scale?.axes?.x ?? scale, prop.scale?.axes?.y ?? scale),
                        angle: prop.rotation?.axes?.z ?? prop.rotation?.scalar ?? 0,
                        z: position?.z ?? prop.position?.scalar ?? 0,
                        tintedCloud: prop.shaders?.contains { $0.file.hasSuffix("cloud_tint_surface.metal") } ?? false,
                        adjustments: prop.adjustments ?? [:]))
                }
            }
            loaded[id] = Style(layers: layers)
        }
        styles = loaded
    }

    func style(for effect: LumaStageStickerEffect) -> Style? { styles[effect.sticker] }

    func draw(style: Style, effect: LumaStageStickerEffect, camera: LumaStageCamera, projection: simd_float4x4, center: SIMD2<Float>, headHeight: Float,
              lipDepth: Float, skin: SIMD3<Float>, nozzle: (tip: SIMD3<Float>, direction: SIMD2<Float>)? = nil, clip: SIMD4<Float>, openingTop: Float = 0, opening: CGRect = .zero, depth: MTLDepthStencilState,
              into encoder: MTLRenderCommandEncoder) {
        guard !style.layers.isEmpty, center.x.isFinite, center.y.isFinite else { return }
        let frame = Self.referenceHead(for: effect.sticker)
        let measuredHeight = headHeight.isFinite && headHeight > 1 ? headHeight : Float(effect.headHeight)
        let pointsPerSourcePixel = measuredHeight / frame.z
        let halfCanvas = 160 * pointsPerSourcePixel
        let canvasCenter = center + pointsPerSourcePixel * (SIMD2(160, 160) - SIMD2(frame.x, frame.y))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        var window = clip
        if effect.kissFlight != nil || (effect.animates && effect.sticker == "face_with_party_horn") { window.z = 0 }
        encoder.setFragmentBytes(&window, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        var openingTop = openingTop
        encoder.setFragmentBytes(&openingTop, length: MemoryLayout<Float>.stride, index: 2)
        let groupPivot = camera.point(CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)), at: lipDepth)
        let group = effect.groupMatrix(around: groupPivot)
        let draws = style.layers.compactMap { layer -> Draw? in
            let pose = effect.pose(for: layer.element)
            guard pose.opacity > 0.0001 else { return nil }
            let interiorPiece = layer.element.notchConfetti
            if interiorPiece != nil && !effect.animates { return nil }
            if interiorPiece != nil || layer.element.kissHeartIndex != nil || (effect.animates && layer.element.confettiIndex != nil) {
                guard let age = pose.sample.flightProgress, let region = layer.element.region else { return nil }
                let start, destination: SIMD3<Float>
                let diameter: Float
                var flightGroup = matrix_identity_float4x4
                if let index = layer.element.kissHeartIndex, let flight = effect.kissFlight {
                    let heart = LumaKissFlight.hearts[index]
                    start = flight.position(heart, progress: 0, camera: camera)
                    destination = flight.position(heart, progress: age, camera: camera)
                    diameter = heart.diameter
                    flightGroup = effect.groupMatrix(around: start)
                } else if let piece = interiorPiece, !opening.isEmpty {
                    start = piece.position(age: 0, opening: opening, camera: camera)
                    destination = piece.position(age: age, opening: opening, camera: camera)
                    diameter = min(16, max(8, Float(opening.height) * 0.052)) * (0.82 + 0.08 * Float(piece.index % 5))
                    flightGroup = effect.groupMatrix(around: start)
                } else if let index = layer.element.confettiIndex, let emission = effect.hornEmission, let nozzle {
                    start = nozzle.tip
                    destination = emission.position(index: index, age: age, tip: start, direction: nozzle.direction, camera: camera)
                    diameter = min(18, max(8, emission.prop.scale * 0.065)) * (0.85 + 0.05 * Float(index % 5))
                } else { return nil }
                let position = start + (destination - start) * pose.intensity
                let halfExtent = 0.5 * diameter * (1 - position.z / camera.distance)
                var sprite = simd_float4x4(diagonal: SIMD4(halfExtent * region.z / region.w, halfExtent, 1, 1))
                sprite[3] = SIMD4(position, 1)
                let world = flightGroup * pose.matrix(around: position, unit: 1) * sprite
                let quad = Quad(clipFromQuad: projection * world, region: region, depthOffset: .zero,
                                opacity: pose.opacity, mask: 0, wing: .zero)
                return Draw(layer: layer, quad: quad, sortDepth: world[3].z)
            }
            var offset = layer.offset
            var scale = layer.scale
            for category in ["age", "hair", "headwear"] {
                guard let options = layer.adjustments[category],
                      let selector = Self.adjustmentSelector(for: category, appearance: effect.appearance),
                      let selected = options.first(where: { $0.options.contains(selector) }) else { continue }
                offset += selected.position?.xy(default: 0) ?? .zero
                scale *= selected.scale?.xy(default: 1) ?? SIMD2(repeating: 1)
            }
            let region = layer.element.region ?? SIMD4(0, 0, 1, 1)
            let uvMid = SIMD2(region.x + region.z / 2, region.y + region.w / 2)
            let c = cos(layer.angle), s = sin(layer.angle)
            let axisX = SIMD2(c, -s) * (halfCanvas * scale.x)
            let axisY = SIMD2(-s, -c) * (halfCanvas * scale.y)
            let screen = canvasCenter + halfCanvas * SIMD2(offset.x, -offset.y)
                + axisX * (2 * uvMid.x - 1) + axisY * (1 - 2 * uvMid.y)
            let layerZ = Self.stageDepth(pose.depth(from: layer.z), sticker: effect.sticker,
                                         height: measuredHeight, lipDepth: lipDepth)
            // Both halo arcs use one physical pivot and silhouette. The rear arc
            // gets its own depth test so the skull can hide it as the halo tilts.
            let geometryZ = layer.element.group == "halo" ? lipDepth : layerZ
            let pivot = camera.point(CGPoint(x: CGFloat(screen.x), y: CGFloat(screen.y)), at: geometryZ)
            let perspective = 1 - geometryZ / camera.distance
            let axes = simd_float4x4(columns: (
                SIMD4(axisX.x, -axisX.y, 0, 0) * (perspective * region.z),
                SIMD4(axisY.x, -axisY.y, 0, 0) * (perspective * region.w),
                SIMD4(0,0,1,0), SIMD4(pivot, 1)))
            let motion = pose.matrix(around: pivot, unit: halfCanvas * perspective)
            let world = group * motion * axes
            let mask: UInt32 = layer.element.mask == .bird ? 1 : 0
            let depthShift = layerZ - geometryZ
            let projectedShift = SIMD2(camera.projection[2].z, camera.projection[2].w) * depthShift
            let tip = layer.element.wingTip ?? .zero
            let quad = Quad(clipFromQuad: projection * world, region: region,
                            depthOffset: projectedShift, opacity: pose.opacity, mask: mask,
                            wing: SIMD4(tip.x, tip.y, pose.sample.wingBeat * min(3, pose.intensity), 0))
            return Draw(layer: layer, quad: quad, sortDepth: world[3].z + depthShift)
        }
        for item in draws.sorted(by: { $0.sortDepth < $1.sortDepth }) {
            let layer = item.layer
            var quad = item.quad
            var tint = SIMD4(skin, layer.tintedCloud ? 1 : 0)
            encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
            encoder.setFragmentBytes(&tint, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setFragmentTexture(layer.texture, index: 0)
            if layer.element.mask == .bird {
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 12 * 10 * 6)
            } else {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
    }

    private static func adjustmentSelector(for category: String, appearance: [String: Double]) -> String? {
        switch category {
        case "age":
            guard let value = appearance["Head shape/Age"] else { return nil }
            return [2: "child", 3: "child_75", 4: "child_50", 5: "child_25"][value]
        case "hair":
            guard let value = appearance["Hairstyle/Style"] else { return nil }
            return [77: "tightCurls_long_up_highPuff", 78: "curly_long_upDo_fringe", 100: "tightCurls_long_up_ball"][value]
        case "headwear":
            guard let value = appearance["Headwear/Style"] else { return nil }
            return [41: "chefHat", 54: "topHat", 57: "sombrero", 59: "jesterHat"][value]
        default:
            return nil
        }
    }

    private static func stageDepth(_ z: Float, sticker: String, height: Float, lipDepth: Float) -> Float {
        if sticker == "exploding_head" { return lipDepth + height * (-0.07 + 0.58 * (z - 8) / 15) }
        // Place the orbit around the skull, whose front is near the lips.
        return lipDepth + height * (-0.32 + 0.71 * z / 30)
    }

    /// Skull centers and heights measured in the 320-square original sticker
    /// frames. They align different authoring cameras with the current stage.
    private static func referenceHead(for sticker: String) -> SIMD3<Float> {
        switch sticker {
        case "face_with_tears_of_joy": SIMD3(160, 155.5, 187)
        case "halo": SIMD3(157, 157, 150)
        case "head_in_clouds": SIMD3(168, 173, 189)
        case "person_with_lightbulb": SIMD3(165, 197, 154)
        case "technologist": SIMD3(160, 169, 186)
        case "exploding_head": SIMD3(162, 180, 186)
        default: SIMD3(160, 155, 190)
        }
    }

    private static func texture(_ data: Data, device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.linearSRGB) else { return nil }
        let bytesPerRow = image.width * 4
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width,
                                                                  height: image.height, mipmapped: true)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { return nil }
        // Filter premultiplied alpha in linear space to preserve transparent edges.
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: bytesPerRow)
        if let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            command.commit()
        }
        return texture
    }
}
