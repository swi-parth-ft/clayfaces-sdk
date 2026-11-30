import SwiftUI

/// The shoulders curve inward from the screen edge into the vertical sides.
nonisolated struct NotchSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        let shoulder = min(12, rect.height / 3)
        let bottom = min(40, rect.height / 2)
        let left = rect.minX + shoulder
        let right = rect.maxX - shoulder
        let k = 0.5522847498
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addCurve(
                to: CGPoint(x: right, y: rect.minY + shoulder),
                control1: CGPoint(x: rect.maxX - shoulder * k, y: rect.minY),
                control2: CGPoint(x: right, y: rect.minY + shoulder * (1 - k))
            )
            path.addLine(to: CGPoint(x: right, y: rect.maxY - bottom))
            path.addQuadCurve(to: CGPoint(x: right - bottom, y: rect.maxY),
                              control: CGPoint(x: right, y: rect.maxY))
            path.addLine(to: CGPoint(x: left + bottom, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - bottom),
                              control: CGPoint(x: left, y: rect.maxY))
            path.addLine(to: CGPoint(x: left, y: rect.minY + shoulder))
            path.addCurve(
                to: CGPoint(x: rect.minX, y: rect.minY),
                control1: CGPoint(x: left, y: rect.minY + shoulder * (1 - k)),
                control2: CGPoint(x: rect.minX + shoulder * k, y: rect.minY)
            )
            path.closeSubpath()
        }
    }
}
