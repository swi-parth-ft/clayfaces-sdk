import ImageIO
import MetalKit
import UniformTypeIdentifiers
import simd

enum StudioPortrait {
    @concurrent static func render(_ surface: StudioSurface, gpu: StudioGPU, pose: LumaStickerFaceCatalog.Pose?, size: Int = 384, icon: Bool = false) async throws -> CGImage {
        let color = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: StudioGPU.colorPixelFormat, width: size, height: size, mipmapped: false)
        color.storageMode = .private
        color.usage = .renderTarget
        let depth = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size, height: size, mipmapped: false)
        depth.storageMode = .private
        depth.usage = .renderTarget
        let row = size * 4
        guard let target = gpu.device.makeTexture(descriptor: color), let z = gpu.device.makeTexture(descriptor: depth),
              let pixels = gpu.device.makeBuffer(length: row * size, options: .storageModeShared),
              let command = gpu.queue.makeCommandBuffer() else { throw StudioRenderError.ended }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = z
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw StudioRenderError.ended }
        gpu.draw(surface, orientation: pose?.rotation ?? simd_quatf(angle: 0, axis: [0,1,0]), zoom: 1, aspect: 1,
                 weights: pose?.weights ?? [:], into: encoder)
        encoder.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { throw StudioRenderError.ended }
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: size, height: size, depth: 1), to: pixels,
                  destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * size)
        blit.endEncoding()
        await withCheckedContinuation { (completion: CheckedContinuation<Void, Never>) in
            command.addCompletedHandler { _ in completion.resume() }
            command.commit()
        }
        if let error = command.error { throw error }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes: pixels.contents(), count: row * size) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                  space: space, bitmapInfo: CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw StudioRenderError.ended }
        guard icon else { return image }

        // Fit the visible mesh, including hair and accessories, into the system avatar slot.
        let bytes = pixels.contents().assumingMemoryBound(to: UInt8.self)
        var left = size, top = size, right = -1, bottom = -1
        for y in 0..<size {
            for x in 0..<size where bytes[y * row + x * 4 + 3] > 0 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top,
              let head = image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) else {
            throw StudioRenderError.ended
        }
        let side = 208
        guard let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw StudioRenderError.ended }
        let scale = CGFloat(side) / CGFloat(max(head.width, head.height))
        let width = CGFloat(head.width) * scale, height = CGFloat(head.height) * scale
        canvas.interpolationQuality = .high
        canvas.draw(head, in: CGRect(x: (CGFloat(side) - width) / 2, y: (CGFloat(side) - height) / 2, width: width, height: height))
        guard let portrait = canvas.makeImage() else { throw StudioRenderError.ended }
        return portrait
    }
}

#if os(macOS)
@MainActor final class MacNotificationPortrait {
    static let shared = MacNotificationPortrait()
    private var last: (StudioLook, Data)?

    func image(for look: StudioLook) async -> Data? {
        if let last, last.0 == look { return last.1 }
        guard let catalog = StudioCatalog.bundled else { return nil }
        do {
            let gpu = try await StudioGPU.shared.value
            let surface = try await StudioNativeAppearance.surface(for: catalog.request(for: catalog.compatible(look)), device: gpu)
            let frame = try await StudioPortrait.render(surface, gpu: gpu, pose: nil, size: 512, icon: true)
            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(output, frame, nil)
            guard CGImageDestinationFinalize(output) else { return nil }
            let png = data as Data
            last = (look, png)
            return png
        } catch { return nil }
    }
}
#endif
