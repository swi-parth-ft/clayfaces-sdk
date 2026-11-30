import Foundation
import Observation

@MainActor
@Observable
final class NotchPanelModel {
    var messageText = ""
    var messageMediaData: Data?
    var boardArtwork: LumaMessageBoardArtwork?
    var boardStart: ContinuousClock.Instant?
    var boardRetractStart: ContinuousClock.Instant?
    var boardHand = LumaHandSide.left
    var messageCardHeight: CGFloat { boardArtwork?.size.height ?? (messageMediaData == nil ? 92 : 164) }
    var hasBoardContent: Bool { !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || messageMediaData != nil }
    var avatarDescription = String(localized: "Clayfaces character")
    var phase: PresentationPhase = .idle
    var effect: PresentationEffect = .gentlePop
    var mode: NotchPanelMode = .floatingCapsule
    var collapsedSize = CGSize(width: 180, height: 32)
    var expandedSize = CGSize(width: 380, height: 160)
    var topInset: CGFloat = 32
    var progress: Double = 0
    var lumaLook = StudioLook()
    var lumaAvatar: StudioNotchAvatarView.Prepared?
    var lumaMotionStart: ContinuousClock.Instant?
    var lumaAction: LumaNotchGesture.Playback?
    var lumaMotionVariation: UInt8 = 0
    var tuningAction: LumaNotchPreviewAction?
    var holdTuningPose = false
    var reservesParticleFlight = false
    var availableSideMargin: CGFloat = 0
    var availableBottomMargin: CGFloat = 116
    var availableTopMargin: CGFloat = 0
    private(set) var lumaLayout = LumaNotchLayout.headAndHands
    let lumaHands = LumaNotchHandScene(layout: .headAndHands)

    func configureLuma(look: StudioLook, layout: LumaNotchLayout) {
        if lumaLook != look || lumaLayout != layout { lumaAvatar = nil }
        lumaLook = look
        lumaLayout = layout
    }
    var previewWeights: [String: Float]?
    var isCustomPose = false
    var isAvatarPreview = false

    var pose: NotchPullPose { NotchPullPose(progress: progress) }
    var lumaReveal: LumaNotchReveal { LumaNotchReveal(progress: progress) }
    var usesDetachedHands: Bool { lumaLayout == .headAndHands }
    var activePose: LumaNotchPreviewAction?
    var poseValues: LumaNotchTuning.Values { LumaNotchTuning.shared.values.resolved(for: activePose) }
    var tuning: LumaNotchTuning.Values? { usesDetachedHands ? poseValues : nil }
    var headDepthAdjustment: CGFloat { poseValues.headZ }
    var maximumBodyHeight: CGFloat { topInset + (tuning?.windowHeight ?? 162) }
    struct VisualOverflow: Equatable {
        let side, bottom, top: CGFloat
    }

    private func overflow(for tuning: LumaNotchTuning.Values) -> VisualOverflow {
        let detached = usesDetachedHands
        guard detached || tuning.headZ != 0 || reservesParticleFlight || !tuning.tracks.isEmpty else {
            return VisualOverflow(side: 0,
                                  bottom: min(availableBottomMargin, max(116, boardArtwork.map { $0.size.height + 24 } ?? 0)),
                                  top: 0)
        }
        let height = detached ? tuning.windowHeight : 162
        let headX = detached ? tuning.headX : 0
        let headY = detached ? tuning.headY : 0
        let scale = detached ? tuning.headScale : 1
        var handSide: CGFloat = 0, handBottom: CGFloat = 0
        if detached {
            let reach = height * 0.75 * tuning.handsScale * max(tuning.leftHandScale, tuning.rightHandScale)
            handSide = reach
            handBottom = reach + max(0, headY) - 100
            for pose in tuning.handPoses.values {
                let scaledReach = max(0, pose.scale - 1) * reach
                handSide = max(handSide, reach + abs(pose.x) + scaledReach)
                handBottom = max(handBottom, reach + max(0, headY) - 100 + max(0, pose.y) + scaledReach)
            }
        }
        // The stage camera's distance is at least 320 points. Reserve that
        // worst-case magnification without moving the logical notch center.
        let magnification = 320 / (320 - max(0, tuning.headZ))
        let headRadius = min(expandedSize.width, height) * scale * magnification * 0.5
        let headCenter = topInset + height * 0.5 + headY
        let reachForKeys = height * 0.75
        let bounds = tuning.keyframeExtent
        let extra = (bounds.w - 1) * max(reachForKeys, headRadius) + bounds.z
        let side = max(handSide, headRadius - expandedSize.width * 0.5) + abs(headX) + bounds.x + extra
        let bottom = max(handBottom, headCenter + headRadius - expandedSize.height) + bounds.y + extra
        // Group small edits into the same drawable size while a slider moves.
        func reserve(_ points: CGFloat, upTo available: CGFloat, minimum: CGFloat = 0) -> CGFloat {
            min(available, minimum + ceil(max(0, points - minimum) / 32) * 32)
        }
        let flightSide = activePose?.kind?.stickerID == "face_with_party_horn" ? max(180, headRadius * 3 + abs(headX)) : 160
        return VisualOverflow(side: reserve(max(side, reservesParticleFlight ? flightSide : 0), upTo: availableSideMargin),
                              bottom: reserve(bottom, upTo: availableBottomMargin, minimum: max(reservesParticleFlight ? 180 : 116, boardArtwork.map { $0.size.height + 24 } ?? 0)),
                              top: reserve(headRadius - headCenter + bounds.y + extra, upTo: availableTopMargin))
    }

    var visualOverflow: VisualOverflow {
        overflow(for: poseValues)
    }
    var overflowTop: CGFloat { visualOverflow.top }

    func windowGeometryChanged(from previous: LumaNotchTuning.Values, to next: LumaNotchTuning.Values) -> Bool {
        (usesDetachedHands && (previous.windowWidth != next.windowWidth || previous.windowHeight != next.windowHeight))
            || overflow(for: previous) != overflow(for: next)
    }

    var visualSize: CGSize {
        let overflow = visualOverflow
        return CGSize(width: expandedSize.width + 2 * overflow.side,
                      height: expandedSize.height + overflow.bottom + overflow.top)
    }
    var bodyWidth: CGFloat {
        if usesDetachedHands { return expandedSize.width }
        return lumaReveal.width(collapsed: collapsedSize.width, expanded: expandedSize.width)
    }
    var bodyHeight: CGFloat {
        lumaReveal.edge(collapsed: collapsedSize.height, expanded: maximumBodyHeight)
    }
}
