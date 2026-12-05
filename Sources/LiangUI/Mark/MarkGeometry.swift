import CoreGraphics

/// The 量 mark: the character's skeleton written with one round pen — Apple's
/// weight, Claude's hand. 日's middle stroke stops short of the right side,
/// each 横折 runs a little past its floor, and the long strokes rise to the
/// right. The menu bar fills it to the tightest quota; the app icon draws it
/// at seven tenths. Plain CoreGraphics, so `scripts/make-icon.sh` draws the
/// icon from the same strokes.
enum MarkGeometry {
    /// The glyph's ink from top to bottom on the 100-unit grid, before fitting.
    private static let inkTop: CGFloat = 9
    private static let inkBottom: CGFloat = 95

    /// The strokes' centre lines in a `side` × `side` square, y down, the glyph
    /// scaled by `scale` about its centre.
    static func path(side: CGFloat, scale: CGFloat) -> CGPath {
        var fit = CGAffineTransform(scaleX: side / 100, y: side / 100)
            .translatedBy(x: 50, y: 50)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -50, y: -52.5)
        return skeleton.copy(using: &fit) ?? skeleton
    }

    /// The pen's width for `weight` grid units at that size.
    static func lineWidth(side: CGFloat, scale: CGFloat, weight: CGFloat) -> CGFloat {
        weight * scale * side / 100
    }

    /// Where the fill stops, y down: `level` 0 is the glyph's foot, 1 its top.
    static func waterline(level: Double, side: CGFloat, scale: CGFloat) -> CGFloat {
        let fitted = { (y: CGFloat) in (50 + scale * (y - 52.5)) * side / 100 }
        let level = CGFloat(min(max(level, 0), 1))
        return fitted(inkBottom) - level * (fitted(inkBottom) - fitted(inkTop))
    }

    /// The ink's bounds on the 100 grid for a pen `weight` wide.
    static func ink(weight: CGFloat) -> CGRect {
        CGRect(x: 20, y: 13.3, width: 60, height: 78.4).insetBy(dx: -weight / 2, dy: -weight / 2)
    }

    /// The strokes fitted so their ink fills `rect` edge to edge, with the
    /// pen's width at that size — for small places, where every point counts.
    static func fitted(into rect: CGRect, weight: CGFloat) -> (path: CGPath, lineWidth: CGFloat, ink: CGRect) {
        let ink = ink(weight: weight)
        let k = min(rect.width / ink.width, rect.height / ink.height)
        var fit = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: k, y: k)
            .translatedBy(x: -ink.midX, y: -ink.midY)
        let placed = CGRect(x: rect.midX - ink.width * k / 2, y: rect.midY - ink.height * k / 2,
                            width: ink.width * k, height: ink.height * k)
        return (skeleton.copy(using: &fit) ?? skeleton, weight * k, placed)
    }

    /// Immutable once built, so it is safe to share.
    nonisolated(unsafe) private static let skeleton: CGPath = {
        let path = CGMutablePath()
        func line(_ points: (CGFloat, CGFloat)...) {
            path.move(to: CGPoint(x: points[0].0, y: points[0].1))
            for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
        }
        func curve(_ from: (CGFloat, CGFloat), _ control: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) {
            path.move(to: CGPoint(x: from.0, y: from.1))
            path.addQuadCurve(to: CGPoint(x: to.0, y: to.1), control: CGPoint(x: control.0, y: control.1))
        }
        /// A box written as 量 writes it: the left stroke, the 横折, the middle, the floor.
        func box(x1: CGFloat, x2: CGFloat, y1: CGFloat, y2: CGFloat, mid: CGFloat, openRight: Bool) {
            line((x1, y1 + 0.4), (x1 + 0.3, y2))
            line((x1, y1), (x2, y1 - 0.5), (x2 - 0.3, y2 + 1.4))
            line((x1, mid), (openRight ? x2 - 5.5 : x2, mid - 0.3))
            line((x1, y2), (x2, y2 - 0.3))
        }
        box(x1: 34.8, x2: 65.2, y1: 13.8, y2: 33.2, mid: 23.5, openRight: true) // 日
        curve((20, 44.2), (50, 41.5), (80, 41.2))                                // 一
        box(x1: 32.8, x2: 67.2, y1: 52.4, y2: 71.8, mid: 62.1, openRight: false) // 里
        line((50, 52.4), (50.3, 91.2))                                           // its stem
        curve((38, 81.8), (50, 80.8), (62, 81.2))                                // 土
        curve((22, 91.7), (50, 89.7), (78, 90.5))
        return path
    }()
}
