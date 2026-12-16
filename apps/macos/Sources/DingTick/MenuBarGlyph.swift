import AppKit
import SwiftUI
import DingTickCore

enum MenuBarGlyph {
    enum Kind {
        case morning
        case evening
        case overtime
    }

    private static let morningImage = renderTemplateImage(drawMorning)
    private static let eveningImage = renderTemplateImage(drawEvening)
    private static let overtimeImage = renderTemplateImage(drawOvertime)

    static func customKind(for timer: AttendanceTimer) -> Kind? {
        switch timer {
        case .beforeStart:
            .morning
        case .beforeEnd(_, .dingtalk), .beforeEnd(_, .manual):
            .evening
        case .overtime:
            .overtime
        default:
            nil
        }
    }

    @ViewBuilder
    static func menuBarIcon(for timer: AttendanceTimer) -> some View {
        if let kind = customKind(for: timer) {
            Image(nsImage: image(for: kind))
        } else {
            Image(systemName: timer.symbol)
        }
    }

    @ViewBuilder
    static func panelIcon(for timer: AttendanceTimer, size: CGFloat) -> some View {
        if let kind = customKind(for: timer) {
            Image(nsImage: image(for: kind))
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: timer.symbol)
                .font(.system(size: size, weight: .semibold))
        }
    }

    private static func image(for kind: Kind) -> NSImage {
        switch kind {
        case .morning: morningImage
        case .evening: eveningImage
        case .overtime: overtimeImage
        }
    }

    private static func renderTemplateImage(_ draw: @escaping @Sendable () -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            draw()
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Native Linear Glyphs (18x18pt, flipped top-left origin)

    nonisolated private static func drawMorning() {
        let horizonY: CGFloat = 13.0
        let center = CGPoint(x: 9.0, y: horizonY)
        let sunRadius: CGFloat = 3.7

        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        // Horizon line
        path.move(to: CGPoint(x: 2.2, y: horizonY))
        path.line(to: CGPoint(x: 15.8, y: horizonY))

        // Rising semicircle above horizon (180° -> 360° counter-clockwise reaches -y top)
        path.move(to: CGPoint(x: center.x - sunRadius, y: center.y))
        path.appendArc(withCenter: center, radius: sunRadius, startAngle: 180, endAngle: 360, clockwise: false)

        // Five balanced rays above horizon
        let rayAngles: [Double] = [-160, -125, -90, -55, -20]
        for deg in rayAngles {
            let rad = deg * .pi / 180
            path.move(to: CGPoint(x: center.x + 5.6 * cos(rad), y: center.y + 5.6 * sin(rad)))
            path.line(to: CGPoint(x: center.x + 7.1 * cos(rad), y: center.y + 7.1 * sin(rad)))
        }

        path.stroke()
    }

    nonisolated private static func drawEvening() {
        let horizonY: CGFloat = 13.8
        let center = CGPoint(x: 9.0, y: horizonY)
        let sunRadius: CGFloat = 3.6

        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        // Horizon line
        path.move(to: CGPoint(x: 2.2, y: horizonY))
        path.line(to: CGPoint(x: 15.8, y: horizonY))

        // Setting semicircle above horizon
        path.move(to: CGPoint(x: center.x - sunRadius, y: center.y))
        path.appendArc(withCenter: center, radius: sunRadius, startAngle: 180, endAngle: 360, clockwise: false)

        // Symmetrical flanking rays leaving center clear for downward arrow
        let rayAngles: [Double] = [-160, -134, -46, -20]
        for deg in rayAngles {
            let rad = deg * .pi / 180
            path.move(to: CGPoint(x: center.x + 5.5 * cos(rad), y: center.y + 5.5 * sin(rad)))
            path.line(to: CGPoint(x: center.x + 6.9 * cos(rad), y: center.y + 6.9 * sin(rad)))
        }

        // Centered downward arrow above setting sun
        path.move(to: CGPoint(x: 9.0, y: 3.1))
        path.line(to: CGPoint(x: 9.0, y: 8.1))
        path.move(to: CGPoint(x: 7.0, y: 6.2))
        path.line(to: CGPoint(x: 9.0, y: 8.1))
        path.line(to: CGPoint(x: 11.0, y: 6.2))

        path.stroke()
    }

    nonisolated private static func drawOvertime() {
        // Two-circle exact intersection for crisp crescent moon
        let c1 = CGPoint(x: 7.8, y: 9.6)
        let r1: CGFloat = 5.3
        let c2 = CGPoint(x: 10.5, y: 7.6)
        let r2: CGFloat = 4.15

        let dx = c2.x - c1.x
        let dy = c2.y - c1.y
        let d = hypot(dx, dy)
        let a = (r1 * r1 - r2 * r2 + d * d) / (2 * d)
        let h = sqrt(max(0, r1 * r1 - a * a))

        let ux = dx / d
        let uy = dy / d
        let px = -uy
        let py = ux

        let p1 = CGPoint(x: c1.x + a * ux + h * px, y: c1.y + a * uy + h * py)
        let p2 = CGPoint(x: c1.x + a * ux - h * px, y: c1.y + a * uy - h * py)

        let outerStart = atan2(p1.y - c1.y, p1.x - c1.x) * 180 / .pi
        let outerEnd = atan2(p2.y - c1.y, p2.x - c1.x) * 180 / .pi
        let innerStart = atan2(p2.y - c2.y, p2.x - c2.x) * 180 / .pi
        let innerEnd = atan2(p1.y - c2.y, p1.x - c2.x) * 180 / .pi

        let moon = NSBezierPath()
        moon.lineWidth = 1.45
        moon.lineCapStyle = .round
        moon.lineJoinStyle = .round
        moon.move(to: p1)
        moon.appendArc(withCenter: c1, radius: r1, startAngle: outerStart, endAngle: outerEnd, clockwise: false)
        moon.appendArc(withCenter: c2, radius: r2, startAngle: innerStart, endAngle: innerEnd, clockwise: true)
        moon.close()
        moon.stroke()

        // Two 4-point sparkle stars in upper-right crescent bay
        fourPointStar(center: CGPoint(x: 14.2, y: 4.8), radius: 2.15).fill()
        fourPointStar(center: CGPoint(x: 12.2, y: 7.9), radius: 1.4).fill()
    }

    nonisolated private static func fourPointStar(center: CGPoint, radius: CGFloat) -> NSBezierPath {
        let star = NSBezierPath()
        let top = CGPoint(x: center.x, y: center.y - radius)
        let right = CGPoint(x: center.x + radius, y: center.y)
        let bottom = CGPoint(x: center.x, y: center.y + radius)
        let left = CGPoint(x: center.x - radius, y: center.y)

        star.move(to: top)
        star.curve(to: right, controlPoint1: center, controlPoint2: center)
        star.curve(to: bottom, controlPoint1: center, controlPoint2: center)
        star.curve(to: left, controlPoint1: center, controlPoint2: center)
        star.curve(to: top, controlPoint1: center, controlPoint2: center)
        star.close()
        return star
    }
}
