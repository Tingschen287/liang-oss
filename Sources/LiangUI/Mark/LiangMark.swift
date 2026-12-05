import SwiftUI

/// Liang's mark, filled like a battery: solid in the quota's color up to the
/// share left, faint above it. With no quota it is drawn solid. Its ink fills
/// the frame's height, so size it by height.
public struct LiangMark: View {
    /// Share of the tightest quota left, 0…100.
    public var left: Double?
    public var ink: Color = .primary

    public init(left: Double? = nil, ink: Color = .primary) {
        self.left = left
        self.ink = ink
    }

    private static let weight: CGFloat = 6.2
    /// Width over height of the ink, for laying the mark out.
    public static let aspect: CGFloat = {
        let ink = MarkGeometry.ink(weight: weight)
        return ink.width / ink.height
    }()

    public var body: some View {
        Canvas { context, size in
            let mark = MarkGeometry.fitted(into: CGRect(origin: .zero, size: size), weight: Self.weight)
            let path = Path(mark.path)
            let style = StrokeStyle(lineWidth: mark.lineWidth, lineCap: .round, lineJoin: .round)
            guard let left else {
                context.stroke(path, with: .color(ink), style: style)
                return
            }
            context.stroke(path, with: .color(ink.opacity(0.45)), style: style)
            let line = mark.ink.maxY - CGFloat(min(max(left / 100, 0), 1)) * mark.ink.height
            context.clip(to: Path(CGRect(x: 0, y: line, width: size.width, height: size.height - line)))
            context.stroke(path, with: .color(Theme.tone(left: left)), style: style)
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityLabel(left.map { "量，最紧的额度剩余 \(Int($0.rounded()))%" } ?? "量")
    }
}
