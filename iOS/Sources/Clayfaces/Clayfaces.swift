import SwiftUI
import simd

/// Replace the event to replay an action, including the same action twice.
public struct ClayfacesPerformance: Equatable, Sendable {
    public static let actions = CoupleExpression.all
    public let id: String
    private let token = UUID()
    public init?(_ id: String) {
        guard CoupleExpression.all.contains(where: { $0.id == id }) else { return nil }
        self.id = id
    }
}

public struct ClayfacesEditor: View {
    @Binding private var appearance: AvatarRecipe
    @Environment(\.dismiss) private var dismiss
    public init(appearance: Binding<AvatarRecipe>) { _appearance = appearance }
    public var body: some View {
        if let catalog = StudioCatalog.bundled {
            IOSAvatarEditor(catalog: catalog, saved: catalog.compatible(appearance),
                            save: { appearance = $0 }, finish: { dismiss() })
        } else { Text("Clayfaces could not load the appearance catalog.") }
    }
}

public struct ClayfacesView: View {
    public let appearance: AvatarRecipe
    public let performance: ClayfacesPerformance?
    public init(appearance: AvatarRecipe, performance: ClayfacesPerformance? = nil) {
        self.appearance = appearance
        self.performance = performance
    }
    /// Prepare the neutral head and shared hand geometry and store a preview for this appearance.
    /// Call when the recipe is available, for example on the screen before the avatar.
    public static func preload(appearance: AvatarRecipe) async throws {
        let look = StudioCatalog.bundled?.compatible(appearance) ?? appearance
        let avatar = try await StudioNotchAvatarView.prepareForPlayback(look: look)
        try await ClayfacesPosterCache.shared.prepare(for: look, surface: avatar.surface, gpu: avatar.device)
        try Task.checkCancellation()
    }

    public var body: some View {
        let look = StudioCatalog.bundled?.compatible(appearance) ?? appearance
        ClayfacesStage(appearance: look, performance: performance).id(look)
    }
}

private struct ClayfacesStage: View {
    let appearance: AvatarRecipe
    let performance: ClayfacesPerformance?
    @State private var firstFramePresented = false
    @State private var model = NotchPanelModel()
    @State private var error: String?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private struct Input: Equatable {
        let look: AvatarRecipe
        let action: ClayfacesPerformance?
    }
    var body: some View {
        GeometryReader { bounds in
            let side: CGFloat = 520
            let placement = NotchStageView.IslandPlacement(width: side, height: 345, radius: 0,
                cornerProfile: [0], actorOffset: 0, canvasBody: CGSize(width: side, height: side))
            ZStack {
                if let avatar = model.lumaAvatar {
                    TimelineView(.animation(minimumInterval: 1/30, paused: reduced && performance == nil)) { _ in
                        let view = NotchStageView(model: model, island: placement)
                        let frame = view.composition(at: .now, paused: reduced, reduceMotion: reduced,
                                                     includeRestingHands: false)
                        StudioMeshView(gpu: avatar.device, surface: avatar.surface, orientation: StudioTrackball.forward,
                                       zoom: 1, weights: frame.weights, upperBody: frame.body, stage: frame.stage, expressionCrop: true,
                                       onFirstFrame: { firstFramePresented = true })
                    }.aspectRatio(1, contentMode: .fit)
                    .task {
                        try? await ClayfacesPosterCache.shared.prepare(for: appearance, surface: avatar.surface, gpu: avatar.device)
                    }
                }
                if !firstFramePresented {
                    ClayfacesPosterView(appearance: appearance, stageFraming: true)
                }
                if let error { Text(error).padding().background(.regularMaterial) }
            }.frame(width: bounds.size.width, height: bounds.size.height)
        }
        .task(id: Input(look: appearance, action: performance)) {
            let layout = LumaNotchLayout.headAndHands
            model.configureLuma(look: appearance, layout: layout)
            model.topInset = 0
            model.progress = 1
            model.phase = .presenting
            model.availableBottomMargin = 0
            model.expandedSize = CGSize(width: 230, height: 210)
            model.effect = .noteOnly
            model.activePose = nil
            model.lumaAction = nil
            error = nil
            do {
                let avatar = try await StudioNotchAvatarView.prepareForPlayback(look: appearance)
                await model.lumaHands.loadRestingHands(reusing: StudioNotchAvatarView.restingHands)
                try Task.checkCancellation()
                model.lumaAvatar = avatar
                model.lumaMotionStart = .now
                if let performance, let kind = LumaNotchPreviewAction(stickerID: performance.id).kind {
                    model.lumaHands.retainAnimations(for: [kind.stickerID])
                    if model.lumaHands.hasActionHand(for: kind) { await model.lumaHands.loadAnimation(for: kind.stickerID) }
                    try Task.checkCancellation()
                    model.activePose = kind.previewAction
                    let tuning = model.poseValues
                    let origin = ContinuousClock.now
                    model.lumaMotionStart = origin
                    model.lumaAction = .init(kind: kind, start: origin, speed: 1, timing: tuning.timing(for: kind))
                }
            } catch where Task.isCancelled { }
            catch { self.error = error.localizedDescription }
        }
    }
}
