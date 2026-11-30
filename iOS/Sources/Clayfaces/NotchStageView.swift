import RealityKit
import SwiftUI

struct NotchStageView: View {
    let model: NotchPanelModel
    var animates = true
    struct IslandPlacement {
        let width, height: CGFloat
        let radius: CGFloat
        let cornerProfile: [Float]
        let actorOffset: CGFloat
        let canvasBody: CGSize
        var extraTop: CGFloat = 0
        var partPadding: CGSize = .zero
        var avatarOffset: CGSize = .zero
        var avatarScale: CGFloat = 1
        var gripConstraint: CGFloat = 0
        var gripCornerInset: CGFloat?
        var gripOnEdge: CGFloat = 0
        var gripTargetShift: CGFloat = 0
        var head = LumaHandTransform(), leftHand = LumaHandTransform(), rightHand = LumaHandTransform()

        func canvasSize(overflow: NotchPanelModel.VisualOverflow) -> CGSize {
            CGSize(width: canvasBody.width + 2 * (overflow.side + partPadding.width),
                   height: canvasBody.height + extraTop + overflow.top + overflow.bottom + 2 * partPadding.height)
        }

        var topInset: CGFloat { extraTop + partPadding.height }
    }
    var island: IslandPlacement?
    private var openingWidth: CGFloat { island?.width ?? model.bodyWidth }
    private var openingHeight: CGFloat { island?.height ?? model.bodyHeight }
    private var openingTop: CGFloat { model.overflowTop + (island?.topInset ?? 0) }
    private var canvasSize: CGSize {
        island?.canvasSize(overflow: model.visualOverflow) ?? model.visualSize
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var silhouette: AnyShape {
        if let island { return AnyShape(RoundedRectangle(cornerRadius: island.radius, style: .continuous)) }
        return model.mode == .attachedToNotch ? AnyShape(NotchSilhouette())
            : AnyShape(RoundedRectangle(cornerRadius: 40))
    }

    var body: some View {
        ZStack(alignment: .top) {
            silhouette.fill(.black)
                .frame(width: openingWidth, height: openingHeight)
                .offset(y: openingTop)
            lumaStage
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isAvatarPreview ? "Avatar pulling open the notch" :
                              (model.messageMediaData == nil ? "Incoming message: \(model.messageText)" : "Incoming image or GIF message: \(model.messageText)"))
    }

    private var lumaStage: some View {
        let paused = reduceMotion || model.lumaMotionStart == nil || model.lumaReveal.expression == 0
        let holding = model.tuningAction != nil && model.holdTuningPose
        return TimelineView(.animation(minimumInterval: 1.0 / 60, paused: paused || holding || !animates)) { _ in
            lumaFrame(at: .now, paused: paused)
        }
    }

    private func lumaFrame(at now: ContinuousClock.Instant, paused: Bool) -> some View {
        let frame = composition(at: now, paused: paused, reduceMotion: reduceMotion)
        return Group {
            if let gpu = model.lumaAvatar?.device ?? model.lumaHands.gpu {
                StudioMeshView(gpu: gpu, surface: model.lumaAvatar?.surface, orientation: StudioTrackball.forward, zoom: 1,
                               weights: frame.weights, upperBody: frame.body, stage: frame.stage)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(false)
    }

    func composition(at now: ContinuousClock.Instant, paused: Bool, reduceMotion: Bool, includeRestingHands: Bool = true)
        -> (weights: [String: Float], body: StudioUpperBodyPose?, stage: LumaStageFrame) {
        let clock = model.lumaReveal
        let top = model.topInset + openingTop + (island.map { $0.height - model.bodyHeight } ?? 0)
        let height = max(1, model.maximumBodyHeight - model.topInset)
        let figure = CGSize(width: model.expandedSize.width, height: height)
        let tuning = model.tuning
        let action = model.tuningAction
        let frozen = model.holdTuningPose || (reduceMotion && model.lumaAction != nil)
        let heldTime: Double? = model.holdTuningPose
            ? (model.lumaAction?.timing.duration ?? 1) * min(0.999999, LumaNotchTuning.shared.previewFraction)
            : reduceMotion ? 1.04 : nil
        let gesture = paused && !frozen ? nil : model.lumaAction?.sample(at: now, strength: Float(clock.pull),
            looping: action != nil, heldTime: heldTime)
        let framing = gesture?.framing ?? .zero
        let headScale = (tuning?.headScale ?? 1) * (1 - CGFloat(framing.x))
        let headViewport = CGSize(width: figure.width * headScale, height: height * headScale)
        let middle = canvasSize.width * 0.5
        var center = middle + (island?.actorOffset ?? 0)
        let surface = model.lumaAvatar?.surface
        let wrist = surface?.projectedPoint(StudioNotchBody.wristPoint(side: 1), in: figure)
        let detached = model.lumaLayout == .headAndHands
        let headHeight = min(figure.width, height) * (surface?.notchHeadHeightFraction ?? 0.78)
        let scale = detached ? LumaNotchHandScene.bzlsScale(forHeadHeight: headHeight) * (tuning?.handsScale ?? 1) : min(1.04, height / 154)
        let rightScale = scale * (tuning?.rightHandScale ?? 1)
        let finalSpan = detached ? figure.width * 0.285 * (tuning?.gripSpread ?? 1) : wrist.map { abs($0.x - figure.width * 0.5) } ?? figure.width * 0.30
        let edge = openingHeight + openingTop
        let shoulder: CGFloat = model.mode == .attachedToNotch ? 12 : 0
        // Pin the grip to the fully opened sill from its first visible frame.
        let hasFinalRim = island?.gripCornerInset != nil
        let corner = min(40, (detached || hasFinalRim ? model.maximumBodyHeight : model.bodyHeight) * 0.5)
        let gripWidth = hasFinalRim ? model.expandedSize.width : model.bodyWidth
        // The face packet can finish loading during a cold reveal. Size the rim's
        // reserved contact area from the final viewport so that neither grip slides.
        let fingerClearance = tuning.map {
            10 * LumaNotchHandScene.bzlsScale(forHeadHeight: min(figure.width, height) * 0.78)
                * $0.handsScale * max($0.leftHandScale, $0.rightHandScale)
        } ?? 10
        var span = min(finalSpan, max(0, gripWidth * 0.5 - shoulder - corner - fingerClearance))
        var gripCenter = center
        if let island, let cornerInset = island.gripCornerInset {
            let room = max(0, openingWidth / 2 - cornerInset - fingerClearance)
            let fittedSpan = min(span, room)
            let travel = room - fittedSpan
            let fittedCenter = middle + max(-travel, min(travel, center - middle))
            span += (fittedSpan - span) * island.gripConstraint
            gripCenter += (fittedCenter - center) * island.gripConstraint

            // An off-center Idle destination can already be reachable from the centered launch lip.
            // Hold its screen X wherever both grips fit, and follow the lip when they reach its ends.
            if island.gripTargetShift != 0 {
                let pivot = center + (tuning?.headX ?? 0)
                let gripX = pivot + (gripCenter - pivot) * island.avatarScale + island.avatarOffset.width
                let available = max(0, openingWidth / 2 - cornerInset - (span + fingerClearance) * island.avatarScale)
                let shift = island.gripTargetShift > 0
                    ? min(island.gripTargetShift, max(0, middle + available - gripX))
                    : max(island.gripTargetShift, min(0, middle - available - gripX))
                center += shift
                gripCenter += shift
            }
        }
        let entrance = max(0, model.collapsedSize.height + 12 - model.topInset) * (1 - clock.pull)
        let headTop = top + entrance + (height - headViewport.height) * 0.5 + (tuning?.headY ?? 0) + CGFloat(framing.y) * headHeight
        let elapsed = model.tuningAction != nil && model.holdTuningPose ? LumaNotchTuning.shared.previewFraction * (model.lumaAction?.timing.duration ?? 2)
            : model.lumaMotionStart.map { LumaNotchGesture.seconds(from: $0, to: now) } ?? 0
        let degrees = Float.pi / 180
        let adjustment = simd_quatf(angle: Float(tuning?.headYaw ?? 0)*degrees, axis: [0,0,1])
            * simd_quatf(angle: Float(tuning?.headPitch ?? 0)*degrees, axis: [1,0,0])
            * simd_quatf(angle: Float(tuning?.headRoll ?? 0)*degrees, axis: [0,1,0])
        let values = model.poseValues
        func frameOffset(_ gesture: LumaNotchGesture?, _ target: LumaFrameTarget) -> LumaHandTransform {
            guard !values.tracks.isEmpty else { return .init() }
            let sequence: LumaNotchPreviewAction
            let fraction: Double
            if let gesture {
                sequence = gesture.kind.previewAction
                fraction = gesture.playbackTime / gesture.timing.duration
            } else if action == .reveal || clock.progress < 1 {
                sequence = .reveal
                fraction = clock.progress
            } else { return .init() }
            return values.transform(for: sequence, target: target, fraction: fraction)
        }
        func visibility(_ target: LumaFrameTarget) -> SIMD2<Float> {
            guard !values.phaseLayers.isEmpty else { return LumaNotchLayer.automatic.visibility }
            if let gesture {
                return values.visibility(for: gesture.kind.previewAction, target: target, authoredFraction: Double(gesture.elapsed) / gesture.timing.original)
            }
            if action == .reveal || clock.progress < 1 { return values.visibility(for: .reveal, target: target, authoredFraction: clock.progress) }
            return LumaNotchLayer.automatic.visibility
        }
        let portraitCenter = CGPoint(x: center + (tuning?.headX ?? 0), y: headTop + headViewport.height / 2)
        let avatarScale = island?.avatarScale ?? 1
        var offset = island?.avatarOffset ?? .zero
        // Scale around the gripped edge on entry, then release into the saved portrait placement.
        offset.height += (island?.gripOnEdge ?? 0) * (1 - avatarScale) * (edge - portraitCenter.y)
        let avatar = LumaAvatarTransform(scale: avatarScale, offset: offset, pivot: portraitCenter)
        let canvas = canvasSize
        func face(_ gesture: LumaNotchGesture?, at time: Double) -> (camera: LumaStageCamera, lip: SIMD3<Float>?,
            body: StudioUpperBodyPose?, weights: [String: Float]) {
            let motion = LumaNotchMotion(seconds: time, strength: paused ? 0 : clock.expression,
                                         variation: model.lumaMotionVariation)
            let idle = simd_quatf(angle: motion.yaw, axis: [0,0,1])
                * simd_quatf(angle: motion.pitch, axis: [1,0,0]) * simd_quatf(angle: motion.roll, axis: [0,1,0])
            let key = frameOffset(gesture, .head)
            let keyRotation = simd_quatf(angle: Float(key.yaw)*degrees, axis: [0,0,1])
                * simd_quatf(angle: Float(key.pitch)*degrees, axis: [1,0,0])
                * simd_quatf(angle: Float(key.roll)*degrees, axis: [0,1,0])
            let rotation = keyRotation * adjustment * (gesture?.rotating(idle) ?? idle)
            let breath = motion.breath + (gesture?.chestLift ?? 0)
            let ambient = motion.weights(over: lumaExpression(reduceMotion: reduceMotion), animatePreset: !model.isCustomPose)
            var weights = gesture?.applying(to: ambient) ?? ambient
            if !values.phaseExpressions.isEmpty {
                let sequence = gesture?.kind.previewAction ?? .reveal
                if gesture != nil || action == .reveal || clock.progress < 1 {
                    let fraction = gesture.map { Double($0.elapsed) / $0.timing.original } ?? clock.progress
                    weights = StudioExpression.phaseWeights(over: weights, choices: values.phaseExpressions[sequence.keyframeAction.rawValue],
                        action: sequence, authoredFraction: fraction, motion: motion)
                }
            }
            let neck = SIMD3<Float>(0, 0, -0.20)
            let lip = surface.map { neck + rotation.act($0.posedLipPoint(weights) - neck) + SIMD3(0,-0.0025,0.0055) * breath }
            let camera = LumaStageCamera(size: canvas, portrait: headViewport, headCenter: portraitCenter,
                                         matrix: surface?.matrix, lip: lip, headDepth: Float(model.headDepthAdjustment), key: key)
            let body = paused && tuning == nil && gesture == nil && model.boardStart == nil ? nil : StudioUpperBodyPose(rotation: rotation, breath: breath)
            return (camera, lip, body, weights)
        }
        let posed = face(gesture, at: elapsed)
        let camera = posed.camera
        // Hand targets, arm IK and the message board use the authored camera, including
        // for mouth-relative gestures. Apply the independent head pose only when drawing the face and its props.
        func headCamera(for camera: LumaStageCamera, body: StudioUpperBodyPose?) -> LumaStageCamera {
            guard let pose = island?.head, pose != .init(), let surface else { return camera }
            return camera.placingHead(pose, around: surface.posedSkullCenter(upperBody: body))
        }
        let displayedFace = headCamera(for: camera, body: posed.body)
        let weights = posed.weights
        var upperBody = posed.body
        func projectedHeadHeight(_ camera: LumaStageCamera) -> CGFloat {
            headHeight * CGFloat(camera.keyedScale * camera.distance / (camera.distance - camera.headDepth))
        }
        let grips = [CGPoint(x: gripCenter - span, y: edge), CGPoint(x: gripCenter + span, y: edge)]
        func bodyPosition(_ point: SIMD3<Float>) -> SIMD3<Float> {
            let world = camera.body * SIMD4(point, 1)
            return SIMD3(world.x, world.y, world.z)
        }
        func placedHands(_ gesture: LumaNotchGesture?, camera: LumaStageCamera, lip: SIMD3<Float>?) -> [LumaStageHand] {
            if !includeRestingHands {
                guard let gesture, gesture.release > 0.01, model.lumaHands.hasActionHand(for: gesture.kind) else { return [] }
            }
            let heightAtDepth = projectedHeadHeight(camera)
            let mouth = lip.map { point -> CGPoint in
                let screen = camera.screen(point)
                return CGPoint(x: CGFloat(screen.x), y: CGFloat(screen.y))
            }
            var target: CGPoint?
            if gesture?.kind.stickerID == "person_waving", let mouth {
                target = CGPoint(x: mouth.x + heightAtDepth*0.82 + CGFloat(gesture?.swing ?? 0)*5*rightScale*(tuning?.waveSwing ?? 1),
                                 y: mouth.y + heightAtDepth*0.10)
            }
            let send = mouth.map { CGPoint(x: $0.x-heightAtDepth*0.70, y: $0.y+heightAtDepth*0.06) }
            var hands = model.lumaHands.placed(in: camera, grips: grips, edge: edge, reveal: clock,
                scale: scale, appearance: model.lumaLook, tuning: tuning, gesture: gesture, waveTarget: target,
                cuff: nil, restingCuff: bodyPosition(StudioNotchBody.wristPoint(side: -1)), mouth: mouth, send: send,
                headHeight: heightAtDepth * headScale, mouthDepth: lip.map { (camera.head * SIMD4($0, 1)).z })
            for index in hands.indices {
                hands[index].applyKeyframe(frameOffset(gesture, index == 0 ? .left : .right))
                if let island {
                    hands[index].adjustPlacement(index == 0 ? island.leftHand : island.rightHand, in: camera)
                }
            }
            return hands
        }
        var hands = placedHands(gesture, camera: camera, lip: posed.lip)
        for index in hands.indices { hands[index].phaseVisibility = visibility(index == 0 ? .left : .right) }
        if !detached, surface != nil, gesture != nil {
            let toMesh = camera.body.inverse
            for i in hands.indices where hands[i].sill.w > 0 {
                let side: Float = i == 0 ? -1 : 1
                let cuff = bodyPosition(StudioNotchBody.wristPoint(side: side))
                let gripOffset = (hands[i].restingWrist - cuff) * (1 - hands[i].sill.w)
                let goal = toMesh * SIMD4(hands[i].wrist - gripOffset, 1)
                let target = SIMD3(goal.x, goal.y, goal.z)
                let wrist = hands[i].followsSticker ? target : StudioNotchBody.actionWrist(toward: target, side: side)
                if !hands[i].followsSticker {
                    let correction = bodyPosition(wrist) + gripOffset - hands[i].wrist
                    hands[i].model.columns.3 += SIMD4(correction, 0)
                }
                if i == 0 { upperBody?.actionWrist = wrist }
                else { upperBody?.otherActionWrist = wrist }
            }
        }
        var messageBoard: LumaMessageBoardPlacement?
        if let artwork = model.boardArtwork, let start = model.boardStart, now >= start {
            let time = LumaNotchGesture.seconds(from: start, to: model.boardRetractStart ?? now)
            let retreat = model.boardRetractStart.map { LumaNotchGesture.seconds(from: $0, to: now) }
            let opening = CGRect(x: (canvas.width - openingWidth) / 2, y: openingTop,
                                 width: openingWidth, height: openingHeight)
            let index = model.boardHand == .left ? 0 : 1
            let resting = gesture == nil ? hands : placedHands(nil, camera: camera, lip: posed.lip)
            let carrying = resting.indices.contains(index) ? resting[index] : nil
            let grip = carrying.map { model.lumaHands.boardGrip(for: $0, side: model.boardHand) }
            let otherIndex = 1 - index
            let otherGrip = resting.indices.contains(otherIndex) ? resting[otherIndex] : nil
            let gesturingHandIndex = otherGrip.flatMap { grip -> Int? in
                guard gesture != nil, hands.indices.contains(otherIndex) else { return nil }
                let posed = hands[otherIndex]
                // Finger-only sticker motion and user-authored wrist keyframes both count.
                let isGesturing = posed.sill.w > 0 || !simd_almost_equal_elements(posed.model, grip.model, 0.0001)
                return isGesturing ? otherIndex : nil
            }
            let actorEdge = avatar.actorPoint(for: CGPoint(x: opening.midX, y: opening.maxY)).y
            let submerged = grip.map { avatar.displayY(for: $0.submergedTop(in: camera, edge: actorEdge)) }
            let clearance = otherGrip.map { $0.boardClearance(in: camera) }
            // The opening already includes the top padding. Exclude the new bottom
            // and side pixels from the space the board can use for its presentation.
            let padding = island?.partPadding ?? .zero
            let boardCanvas = CGSize(width: canvas.width - 2 * padding.width, height: canvas.height - padding.height)
            let frame = LumaMessageBoardMotion.sample(elapsed: time, resting: reduceMotion, retractElapsed: retreat,
                canvas: boardCanvas, opening: opening, boardSize: artwork.size,
                submergedTop: submerged ?? opening.maxY + 24,
                handSide: model.boardHand, otherHand: clearance.map { ($0.depth, avatar.displayY(for: $0.top)) })
            if frame.release > 0, var hand = carrying, let grip {
                hand.phaseVisibility = hands[index].phaseVisibility
                model.lumaHands.holdMessageBoard(frame, grip: grip, edge: actorEdge, in: camera, avatar: avatar, hand: &hand)
                hands[index] = hand
                if !detached {
                    let rest = StudioNotchBody.wristPoint(side: index == 0 ? -1 : 1)
                    let offset = (hand.restingWrist - bodyPosition(rest)) * (1 - frame.reach)
                    let local = camera.body.inverse * SIMD4(hand.wrist - offset, 1)
                    let target = SIMD3(local.x, local.y, local.z)
                    if index == 0 { upperBody?.actionWrist = target }
                    else { upperBody?.otherActionWrist = target }
                }
            }
            messageBoard = LumaMessageBoardPlacement(artwork: artwork, rect: frame.boardRect, depth: frame.boardDepth,
                openingVisibility: frame.clipsBoardToOpening ? 0 : 1, gesturingHandIndex: gesturingHandIndex,
                playbackTime: reduceMotion ? 0 : max(0, time - LumaMessageBoardMotion.presentationDuration))
        }
        let effect = gesture.flatMap { gesture -> LumaStageStickerEffect? in
            let id = gesture.kind.effectStickerID
            let controls = LumaStickerEffectTuning.shared
            var flight: LumaKissFlight?
            if gesture.kind == .kiss {
                guard !reduceMotion, gesture.elapsed >= LumaKissFlight.releaseTimes[0] else { return nil }
                // Reconstruct the launch poses on the gesture clock. Released hearts
                // stay in flight when the live hand turns back or a preview is scrubbed.
                let speed = model.holdTuningPose ? 1 : (model.lumaAction?.speed ?? 1)
                let origins = LumaKissFlight.releaseTimes.compactMap { time -> SIMD3<Float>? in
                    let birthTime = gesture.timing.playbackTime(forAuthored: Double(time))
                    let birth = LumaNotchGesture(kind: .kiss, time: birthTime, timing: gesture.timing, strength: 1)
                    let releaseFace = face(birth, at: elapsed + (birthTime - gesture.playbackTime) / speed)
                    guard let hand = placedHands(birth, camera: releaseFace.camera, lip: releaseFace.lip).first,
                          hand.followsSticker else { return nil }
                    let palm = model.lumaHands.kissPalm(of: hand)
                    let screen = releaseFace.camera.project(SIMD4(palm, 1))
                    return SIMD3(screen.x, screen.y, palm.z)
                }
                guard origins.count == LumaKissFlight.releaseTimes.count else { return nil }
                flight = LumaKissFlight(launches: origins, sill: Float(edge), notchWidth: Float(model.bodyWidth))
            }
            var emission: LumaHornEmission?
            let whole = controls.settings(for: id)
            let overrides = controls.elementSettings(for: id)
            if id == "face_with_party_horn", !reduceMotion, let surface {
                let paper = overrides["spiral"] ?? .identity
                let speed = paper.speed * whole.speed
                let phase = (paper.phase + whole.phase) * gesture.kind.duration
                let release = speed > 0 ? max(0, (Double(LumaHornEmission.time) - phase) / speed) : Double.infinity
                let time = gesture.timing.playbackTime(forAuthored: release)
                if time <= gesture.playbackTime {
                    // Reconstruct the horn at the burst. A later head turn or keyframe
                    // must not drag airborne confetti along with the mouth.
                    let birth = LumaNotchGesture(kind: gesture.kind, time: time, timing: gesture.timing, strength: 1)
                    let speed = model.holdTuningPose ? 1 : (model.lumaAction?.speed ?? 1)
                    let atBirth = face(birth, at: elapsed + (time - gesture.playbackTime) / speed)
                    let camera = headCamera(for: atBirth.camera, body: atBirth.body)
                    let frame = surface.stickerFrame(id, camera: camera, upperBody: atBirth.body, weights: atBirth.weights)
                    let center = CGPoint(x: CGFloat(frame.center.x), y: CGFloat(frame.center.y))
                    let point = frame.lip
                    if let prop = LumaStageStickerProp.placed(id: id, amount: 1, lip: SIMD3(point.x, point.y, point.z),
                        headCenter: center, headHeight: CGFloat(frame.height), skin: .zero, in: camera).first {
                        emission = .init(birthTime: Float(time), authoredTime: Float(release), prop: prop,
                                         groupPivot: camera.point(center, at: point.z), sill: Float(edge))
                    }
                }
            }
            return LumaStageStickerEffect.make(sticker: id, weight: flight == nil ? gesture.release : Float(clock.pull),
                headHeight: projectedHeadHeight(camera) * headScale, appearance: model.lumaLook.values, elapsed: gesture.kind == .kiss ? gesture.elapsed : Float(gesture.playbackTime),
                duration: Float(gesture.kind.duration), animates: !reduceMotion, kissFlight: flight, hornEmission: emission, propTime: gesture.elapsed,
                whole: whole, overrides: overrides)
        }
        var stage = LumaStageFrame(camera: displayedFace, width: openingWidth, edge: edge,
                                   attached: island == nil && model.mode == .attachedToNotch, hands: hands, stickerEffect: effect,
                                   openingTop: openingTop, allowsHeadOverflow: clock.progress >= 1 && model.phase != .collapsing,
                                   messageBoard: messageBoard, avatar: avatar)
        if let island { stage.cornerProfile = island.cornerProfile }
        stage.headVisibility = visibility(.head).x
        return (weights, upperBody, stage)
    }

    private func lumaExpression(reduceMotion: Bool) -> [String: Float] {
        if !reduceMotion, LumaNotchGesture.Kind(effect: model.effect) != nil, !model.isCustomPose { return [:] }
        if reduceMotion, let kind = model.lumaAction?.kind {
            if kind == .kiss { return StudioExpression.weights(for: "Kiss") }
            if kind == .wave { return StudioExpression.weights(for: "Smile") }
        }
        if let custom = model.previewWeights, !custom.isEmpty || model.effect == .noteOnly { return custom }
        let reveal = model.lumaReveal.expression
        let values: [String: Float]
        switch model.effect {
        case .kiss, .heartAccent: values = StudioExpression.weights(for: "Kiss")
        case .laugh: values = StudioExpression.weights(for: "Grin")
        case .curious: values = ["Inner brows up": 0.65, "eyeLookOutLeft": 0.35, "eyeLookInRight": 0.35]
        case .angry: values = ["Left brow down": 0.72, "Right brow down": 0.72, "mouthFrownLeft": 0.4, "mouthFrownRight": 0.4]
        case .wave, .gentlePop, .softBounce: values = StudioExpression.weights(for: "Smile")
        case .noteOnly: values = [:]
        }
        return values.mapValues { $0 * reveal }
    }
}
