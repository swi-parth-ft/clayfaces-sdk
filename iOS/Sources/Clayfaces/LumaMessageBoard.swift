#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ImageIO
import MetalKit
import simd

@MainActor
final class LumaMessageBoardArtwork {
    let size: CGSize
    let isAnimated: Bool

    private struct Frame: Sendable {
        let image: CGImage
        let duration: Double
    }

    private let paper: CGImage?
    private let mediaRect: CGRect
    private var mediaFrames: [Frame] = []
    private var frameEnds: [Double] = []
    private var decode: Task<[Frame], Never>?
    private var paperTexture: MTLTexture?
    private var mediaTextures: [Int: MTLTexture] = [:]

    init(text: String, data: Data?, width: CGFloat, textScale: CGFloat = 1) {
        let paperWidth = max(84, ceil(width))
        let inset: CGFloat = 16 * textScale
        let textWidth = paperWidth - 2 * inset
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        let poster = source.flatMap { Self.mediaFrame($0, at: 0) }
        isAnimated = poster != nil && (source.map(CGImageSourceGetCount) ?? 0) > 1

        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasText = !content.isEmpty
        #if os(macOS)
        let ink = NSColor(white: 0.12, alpha: 1)
        let font = NSFont.systemFont(ofSize: (poster == nil ? 15 : 13) * textScale, weight: .medium)
        #else
        let ink = UIColor(white: 0.12, alpha: 1)
        let font = UIFont.systemFont(ofSize: (poster == nil ? 15 : 13) * textScale, weight: .medium)
        #endif
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: ink, .paragraphStyle: paragraph
        ]
        #if os(macOS)
        let layout: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        #else
        let layout: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        #endif
        func height(of label: NSAttributedString) -> CGFloat {
            ceil(label.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                                    options: layout, context: nil).height) + 2
        }
        var label = NSAttributedString(string: content, attributes: attributes)
        var textHeight = hasText ? height(of: label) : 0
        if textHeight > 240, content.contains(where: \.isNewline) {
            // Reflow extreme manual breaks so a short message still fits on the card.
            label = NSAttributedString(string: content.split(whereSeparator: \.isNewline).joined(separator: " "),
                                       attributes: attributes)
            textHeight = height(of: label)
        }

        let mediaHeight: CGFloat = poster == nil ? 0 : (hasText ? 112 : 140)
        let gap: CGFloat = poster == nil || !hasText ? 0 : 8
        size = CGSize(width: paperWidth, height: max(poster == nil ? 92 : 164,
                                                     2 * inset + textHeight + mediaHeight + gap))
        let layoutTop = (size.height - textHeight - mediaHeight - gap) / 2
        if let poster {
            let scale = min(textWidth / CGFloat(poster.image.width), mediaHeight / CGFloat(poster.image.height))
            let imageSize = CGSize(width: CGFloat(poster.image.width) * scale, height: CGFloat(poster.image.height) * scale)
            mediaRect = CGRect(x: (paperWidth - imageSize.width) / 2,
                               y: layoutTop + (mediaHeight - imageSize.height) / 2,
                               width: imageSize.width, height: imageSize.height)
            mediaFrames = [poster]
            frameEnds = [poster.duration]
        } else {
            mediaRect = .zero
        }

        let pixelScale: CGFloat = 2
        let pixelWidth = Int(size.width * pixelScale), pixelHeight = Int(size.height * pixelScale)
        if let context = Self.bitmap(width: pixelWidth, height: pixelHeight) {
            context.scaleBy(x: pixelScale, y: pixelScale)
            context.setFillColor(red: 0.997, green: 0.993, blue: 0.985, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            if hasText {
                let textRect = CGRect(x: inset, y: layoutTop, width: textWidth, height: textHeight)
                #if os(macOS)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                label.draw(with: textRect, options: layout)
                NSGraphicsContext.restoreGraphicsState()
                #else
                context.saveGState()
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                UIGraphicsPushContext(context)
                label.draw(with: textRect, options: layout, context: nil)
                UIGraphicsPopContext()
                context.restoreGState()
                #endif
            }
            paper = context.makeImage()
        } else {
            paper = nil
        }

        if isAnimated, let data {
            let task = Task.detached(priority: .utility) { Self.animationFrames(from: data) }
            decode = task
            Task { [weak self] in
                let frames = await task.value
                guard let self else { return }
                for frame in frames {
                    self.mediaFrames.append(frame)
                    self.frameEnds.append((self.frameEnds.last ?? 0) + frame.duration)
                }
                self.decode = nil
            }
        }
    }

    deinit { decode?.cancel() }

    fileprivate func textures(device: MTLDevice, at elapsed: Double)
        -> (paper: MTLTexture, media: MTLTexture, mediaRect: SIMD4<Float>)? {
        if paperTexture?.device.registryID != device.registryID {
            paperTexture = paper.flatMap { Self.texture($0, device: device) }
            mediaTextures.removeAll()
        }
        guard let paperTexture else { return nil }
        guard !mediaFrames.isEmpty else { return (paperTexture, paperTexture, .zero) }

        var index = 0
        if elapsed.isFinite, elapsed > 0, frameEnds.count > 1, let duration = frameEnds.last {
            let playhead = elapsed.truncatingRemainder(dividingBy: duration)
            index = frameEnds.firstIndex { playhead < $0 } ?? 0
        }
        if mediaTextures[index] == nil {
            mediaTextures[index] = Self.texture(mediaFrames[index].image, device: device)
        }
        guard let media = mediaTextures[index] else { return (paperTexture, paperTexture, .zero) }
        return (paperTexture, media, SIMD4(Float(mediaRect.minX / size.width), Float(mediaRect.minY / size.height),
                                          Float(mediaRect.width / size.width), Float(mediaRect.height / size.height)))
    }

    private static func texture(_ image: CGImage, device: MTLDevice) -> MTLTexture? {
        try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
            .SRGB: true,
            .origin: MTKTextureLoader.Origin.topLeft.rawValue,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue
        ])
    }

    private nonisolated static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    private nonisolated static func animationFrames(from data: Data) -> [Frame] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        let count = min(120, CGImageSourceGetCount(source))
        guard count > 1 else { return [] }
        var frames: [Frame] = []
        for index in 1..<count {
            if Task.isCancelled { return [] }
            if let frame = mediaFrame(source, at: index) { frames.append(frame) }
        }
        return frames
    }

    private nonisolated static func mediaFrame(_ source: CGImageSource, at index: Int) -> Frame? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                      kCGImageSourceThumbnailMaxPixelSize: 320,
                                      kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              let context = bitmap(width: image.width, height: image.height) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(red: 0.997, green: 0.993, blue: 0.985, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return Frame(image: flattened, duration: delay.isFinite ? min(10, max(0.02, delay)) : 0.1)
    }
}

nonisolated struct LumaMessageBoardPlacement {
    let artwork: LumaMessageBoardArtwork
    let rect: CGRect
    let depth: Float
    let openingVisibility: Float
    var gesturingHandIndex: Int? = nil
    var opacity: Float = 1
    var playbackTime: Double = 0
}

nonisolated struct LumaMessageBoardRenderer {
    private struct Quad {
        var projection: simd_float4x4
        var topLeft: SIMD4<Float>
        var extent: SIMD4<Float>
    }

    private struct Artwork {
        var opening: SIMD4<Float>
        var mediaRect: SIMD4<Float>
        var layout: SIMD4<Float>
    }

    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice, library: MTLLibrary, sampleCount: Int) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "lumaMessageBoardVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lumaMessageBoardColor")
        descriptor.rasterSampleCount = sampleCount
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = StudioGPU.colorPixelFormat
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .sourceAlpha
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.sourceAlphaBlendFactor = .one
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    @MainActor
    func draw(_ board: LumaMessageBoardPlacement, in stage: LumaStageFrame, pointsPerPixel: Float,
              depthState: MTLDepthStencilState, into encoder: MTLRenderCommandEncoder) -> Bool {
        guard board.opacity > 0, !board.rect.isEmpty,
              let textures = board.artwork.textures(device: pipeline.device, at: board.playbackTime) else { return false }
        let rect = board.rect
        let camera = stage.camera
        let topLeft = camera.point(CGPoint(x: rect.minX, y: rect.minY), at: board.depth)
        let bottomRight = camera.point(CGPoint(x: rect.maxX, y: rect.maxY), at: board.depth)
        let extent = bottomRight - topLeft
        var quad = Quad(projection: camera.projection, topLeft: SIMD4(topLeft, 1), extent: SIMD4(extent, 0))
        let clip = stage.openingMask(pointsPerPixel: pointsPerPixel, visibility: board.openingVisibility, forAvatar: false)
        var artwork = Artwork(opening: clip.window, mediaRect: textures.mediaRect,
                              layout: SIMD4(Float(board.artwork.size.width), Float(board.artwork.size.height),
                                            clip.top, min(1, board.opacity)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
        encoder.setFragmentBytes(&artwork, length: MemoryLayout<Artwork>.stride, index: 0)
        encoder.setFragmentTexture(textures.paper, index: 0)
        encoder.setFragmentTexture(textures.media, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        return true
    }
}
