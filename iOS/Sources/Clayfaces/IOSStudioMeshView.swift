import MetalKit
import OSLog
import SwiftUI
import simd

@MainActor enum IOSAvatarOpenTiming {
    static var start: ContinuousClock.Instant?
    nonisolated static let log = Logger(subsystem: "studio.clayfaces", category: "AvatarEditor")
}

struct StudioMeshView: UIViewRepresentable {
    let gpu: StudioGPU
    let surface: StudioSurface?
    let orientation: simd_quatf
    let zoom: Double
    let weights: [String: Float]

    var upperBody: StudioUpperBodyPose?
    var stage: LumaStageFrame?
    var expressionCrop = false
    var onFirstFrame: (@MainActor @Sendable () -> Void)?

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: gpu.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = StudioGPU.colorPixelFormat
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = gpu.liveSampleCount
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.isOpaque = false
        view.backgroundColor = .clear
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.preview = self
        view.setNeedsDisplay()
    }

    func makeCoordinator() -> Renderer { Renderer(preview: self) }

    final class Renderer: NSObject, MTKViewDelegate {
        var preview: StudioMeshView
        private var observedFirstFrame = false
        init(preview: StudioMeshView) { self.preview = preview }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.setNeedsDisplay() }
        func draw(in view: MTKView) {
            guard preview.surface != nil || preview.stage != nil, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let command = preview.gpu.queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
            let aspect = Float(view.drawableSize.width / max(1, view.drawableSize.height))
            var pointsPerPixel = Float(view.bounds.width / max(1, view.drawableSize.width))
            var stage = preview.stage
            if preview.expressionCrop, var frame = stage, let surface = preview.surface {
                frame.hands.removeAll { $0.sill.w <= 0.01 }
                let crop = surface.expressionHeadCrop(camera: frame.camera, upperBody: preview.upperBody, weights: preview.weights)
                let width = Double(view.drawableSize.width) / Double(crop.z)
                let height = Double(view.drawableSize.height) / Double(crop.w)
                let x = Double(crop.x) * width, y = Double(crop.y) * height
                encoder.setViewport(.init(originX: -x, originY: -y, width: width, height: height, znear: 0, zfar: 1))
                frame.rasterOrigin = SIMD2(Float(x), Float(y))
                pointsPerPixel = Float(frame.camera.size.width / width)
                stage = frame
            }
            if let stage, !stage.hands.isEmpty { preview.gpu.drawHands(stage, pointsPerPixel: pointsPerPixel, into: encoder) }
            if let surface = preview.surface {
                preview.gpu.draw(surface, orientation: preview.orientation, zoom: Float(preview.zoom), aspect: aspect,
                                 weights: preview.weights, upperBody: preview.upperBody, into: encoder, sampleCount: view.sampleCount,
                                 scene: stage.map(StudioRenderScene.notch) ?? .editor, pointPerPixel: pointsPerPixel)
            }
            encoder.endEncoding()
            if let start = IOSAvatarOpenTiming.start {
                IOSAvatarOpenTiming.start = nil
                let report: @Sendable () -> Void = {
                    let elapsed = start.duration(to: .now).components
                    let ms = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
                    IOSAvatarOpenTiming.log.info("Editor first drawable in \(ms, privacy: .public) ms")
                    if ProcessInfo.processInfo.arguments.contains("--preview-avatar") {
                        print("Avatar editor first drawable: \(ms) ms")
                    }
                }
                #if targetEnvironment(simulator)
                command.addCompletedHandler { _ in report() }
                #else
                drawable.addPresentedHandler { _ in report() }
                #endif
            }
            if !observedFirstFrame, let notify = preview.onFirstFrame {
                observedFirstFrame = true
                #if targetEnvironment(simulator)
                command.addCompletedHandler { [weak self] buffer in
                    let succeeded = buffer.status == .completed
                    Task { @MainActor in
                        if succeeded { notify() }
                        else { self?.observedFirstFrame = false }
                    }
                }
                #else
                drawable.addPresentedHandler { _ in Task { @MainActor in notify() } }
                #endif
            }
            command.present(drawable)
            command.commit()
        }
    }
}
