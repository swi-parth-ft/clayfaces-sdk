import CoreGraphics

nonisolated enum LumaMessageBoardMotion {
    private static let releaseDuration = 0.52
    private static let crossDuration = 0.24
    private static let reachStart = releaseDuration + crossDuration
    private static let reachDuration = 0.48
    private static let graspStart = reachStart + reachDuration
    private static let graspDuration = 0.20
    private static let liftStart = graspStart + graspDuration
    private static let liftDuration = 0.95
    private static let crestStart = liftStart + liftDuration
    private static let returnSpeed = 1.5
    private static let depthCrossingDuration = 0.22 * returnSpeed
    private static let offerStart = crestStart + depthCrossingDuration
    private static let offerDuration = 0.85
    static let presentationDuration = crestStart + offerDuration
    static let pickupDepth: Float = -24

    struct Frame {
        let boardRect: CGRect
        let boardDepth: Float
        let gripPoint: CGPoint
        let release, cross, reach, grasp: Float
        let clipsBoardToOpening: Bool
        let handOpeningVisibility: Float
    }

    static func retractionDuration(from elapsed: Double) -> Double {
        pathTime(at: elapsed) / returnSpeed
    }

    private static func pathTime(at elapsed: Double) -> Double {
        let time = min(presentationDuration, max(0, elapsed))
        // Fit the crest crossing into the original outward presentation time.
        // Retraction traverses the same path at its authored return speed.
        return time + depthCrossingDuration * fraction(time, from: liftStart, duration: liftDuration + offerDuration)
    }

    static func sample(elapsed: Double, resting: Bool = false, retractElapsed: Double? = nil,
                       canvas: CGSize, opening: CGRect, boardSize: CGSize, submergedTop: CGFloat,
                       handSide: LumaHandSide, otherHand: (depth: ClosedRange<Float>, top: CGFloat)? = nil) -> Frame {
        let time: Double
        if resting {
            time = retractElapsed == nil ? offerStart + offerDuration : 0
        } else {
            time = max(0, pathTime(at: elapsed) - returnSpeed * max(0, retractElapsed ?? 0))
        }

        let release = Float(ease(fraction(time, from: 0, duration: releaseDuration)))
        let cross = Float(ease(fraction(time, from: releaseDuration, duration: crossDuration)))
        let reach = Float(ease(fraction(time, from: reachStart, duration: reachDuration)))
        let grasp = Float(ease(fraction(time, from: graspStart, duration: graspDuration)))
        let lift = ease(fraction(time, from: liftStart, duration: liftDuration))
        let inFrontOfGrip = Float(ease(fraction(time, from: crestStart, duration: depthCrossingDuration)))
        let offer = CGFloat(ease(fraction(time, from: offerStart, duration: offerDuration)))
        let edge = opening.maxY
        let width = max(1, boardSize.width)
        let height = max(1, boardSize.height)
        let clearance = min(12, max(1, opening.height * 0.10))
        let topPadding = min(32, opening.height * 0.18)
        // The whole board clears the opening's rounded corners before it moves forward.
        let insideScale = min(0.86, max(1, opening.width - 76) / width,
                              max(1, opening.height - clearance - topPadding) / height)
        let outsideGap = min(8, max(0, (canvas.height - edge - 4) * 0.10))
        let outsideScale = min(1, max(1, canvas.width - 16) / width,
                               max(1, canvas.height - edge - outsideGap - 4) / height)
        let scale = insideScale + (outsideScale - insideScale) * offer
        let hiddenTop = max(edge + 24, submergedTop)
        // Cross the resting fingers' depth only while all of the paper is above them.
        let crestBottom = min(edge - clearance, otherHand.map { $0.top - 4 } ?? edge - clearance)
        let raisedTop = crestBottom - height * insideScale
        let liftedTop = hiddenTop + (raisedTop - hiddenTop) * lift
        let top = liftedTop + (edge + outsideGap - liftedTop) * offer
        let rect = CGRect(x: opening.midX - width * scale / 2, y: top, width: width * scale, height: height * scale)
        let gripInset = min(34 * scale, rect.width * 0.25)
        let gripX = handSide == .right ? rect.maxX - gripInset : rect.minX + gripInset
        var depth = pickupDepth + (36 - pickupDepth) * Float(lift) + 22 * Float(offer)
        if let bounds = otherHand?.depth {
            let front = max(depth, bounds.upperBound + 4)
            let back = min(depth, bounds.lowerBound - 4)
            depth += (back + (front - back) * inFrontOfGrip - depth) * grasp
        }
        return Frame(boardRect: rect, boardDepth: depth,
                     gripPoint: CGPoint(x: gripX, y: rect.minY), release: release, cross: cross, reach: reach, grasp: grasp,
                     clipsBoardToOpening: time <= offerStart,
                     handOpeningVisibility: Float(offer))
    }

    private static func fraction(_ time: Double, from start: Double, duration: Double) -> Double {
        min(1, max(0, (time - start) / duration))
    }

    private static func ease(_ t: Double) -> Double {
        t * t * t * (t * (t * 6 - 15) + 10)
    }
}
