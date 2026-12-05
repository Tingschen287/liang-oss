import AppKit
import LiangUI
import SwiftUI

/// `LIANG_UI_DEMO_RENDER=<folder>` draws the demo's screens there, light and
/// dark, and quits. Offscreen, so no screen capture is needed.
@MainActor
enum Render {
    static func runIfAsked() async -> Bool {
        guard let folder = ProcessInfo.processInfo.environment["LIANG_UI_DEMO_RENDER"] else { return false }
        let base = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let model = SyntheticQuotaModel()
        for dark in [false, true] {
            let tail = dark ? "-dark" : ""
            let shots: [(String, String?, String?, Bool, Bool)] = [
                // name, hover, open, numbers, board
                ("rings", nil, nil, false, false),
                ("rings-numbers", nil, nil, true, false),
                ("hover", "claude", nil, false, false),
                ("hover-opencode", "opencode-go", nil, false, false),
                ("hover-other", "other", nil, false, false),
                ("card-claude", nil, "claude", false, false),
                ("card-opencode", nil, "opencode-go", false, false),
                ("card-other", nil, "other", false, false),
                ("board", nil, nil, false, true),
            ]
            for (name, hover, open, numbers, board) in shots {
                let state = SyntheticRingState(numbers: numbers)
                state.hover = hover
                state.open = open
                let actions = SyntheticRingActions(state: state)
                let size = board ? CGSize(width: 1440, height: 900) : CGSize(width: 520, height: 900)
                await snap(DemoShell(model: model, state: state, actions: actions, showsBoard: .constant(board)),
                           size: size, dark: dark, to: base.appendingPathComponent("\(name)\(tail).png"))
            }
        }
        return true
    }

    private static func snap<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) async {
        let scale: CGFloat = 2
        let host = NSHostingView(rootView: view.environment(\.displayScale, scale))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(400))
        let window = ScaledWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.scale = scale
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.display()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                            pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return }
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// A window that reports its own backing scale, for drawing sharper than the screen.
private final class ScaledWindow: NSWindow {
    var scale: CGFloat = 2
    override var backingScaleFactor: CGFloat { scale }
}
