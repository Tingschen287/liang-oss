import AppKit
import LiangUI
import SwiftUI

/// Pictures for promo posts, drawn offscreen.
///
/// `LIANG_RENDER_PROMO=<folder>` draws the panel, the capsule (across and
/// upright), the Claude and Codex cards and the full window there, light and
/// dark. `LIANG_PROMO` leaves out what belongs to this Mac alone — the VPS and
/// the Other group's plans — on screen as in the pictures.
@MainActor
enum PromoRender {
    static var hidesPrivate: Bool { ProcessInfo.processInfo.environment["LIANG_PROMO"] != nil }

    static func run(model: AppModel) async {
        guard let folder = ProcessInfo.processInfo.environment["LIANG_RENDER_PROMO"] else { return }
        let base = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        await model.refresh()
        await model.showYear()
        // The capsule's state writes through to the user's settings: put them back after.
        let state = FloatState()
        let kept = (state.numbers, state.edge, state.visible)
        defer { (state.numbers, state.edge, state.visible) = kept }
        for dark in [false, true] {
            let tail = dark ? "-dark" : ""
            await snap(PanelView(model: model), width: 420, dark: dark, to: base.appendingPathComponent("panel\(tail).png"))
            for (edge, name) in [(FloatState.Edge.top, "capsule-across"), (.left, "capsule-upright")] {
                state.edge = edge
                state.numbers = true
                state.open = nil
                await snap(CapsuleView(model: model, state: state, controller: FloatController.shared),
                           dark: dark, to: base.appendingPathComponent("\(name)\(tail).png"))
            }
            for id in ["claude", "codex"] {
                state.open = id
                await snap(DetailView(model: model, state: state, controller: FloatController.shared),
                           dark: dark, to: base.appendingPathComponent("card-\(id)\(tail).png"))
            }
            state.open = nil
            await snap(HStack(spacing: 56) {
                ForEach([100.0, 70, 35, 10], id: \.self) { left in
                    VStack(spacing: 18) {
                        LiangMark(left: left).frame(width: 120 * LiangMark.aspect, height: 120)
                        Text("剩 \(Int(left))%").font(.system(size: 22, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Theme.tone(left: left))
                    }
                }
            }
            .padding(40).background(Theme.bg), dark: dark, to: base.appendingPathComponent("marks\(tail).png"))
            await snap(FullWindowView(model: model), size: CGSize(width: 1280, height: 820), dark: dark,
                       to: base.appendingPathComponent("full\(tail).png"))
        }
    }

    /// Draws `view` at its own size, or `width` wide and as tall as it needs, or `size`.
    private static func snap<V: View>(_ view: V, width: CGFloat? = nil, size: CGSize? = nil, dark: Bool, to url: URL) async {
        let host = NSHostingView(rootView: view.environment(\.displayScale, scale))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if let size {
            host.frame = NSRect(origin: .zero, size: size)
        } else {
            host.frame = NSRect(x: 0, y: 0, width: width ?? 400, height: 400)
            host.layoutSubtreeIfNeeded()
            let fit = host.fittingSize
            host.frame = NSRect(x: 0, y: 0, width: width ?? fit.width, height: fit.height)
        }
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(500))
        write(host, to: url)
    }

    /// `view` as a PNG at `LIANG_RENDER_SCALE` pixels per point (2 when unset):
    /// a picture cropped and blown up for a post needs more than the screen's.
    static var scale: CGFloat { ProcessInfo.processInfo.environment["LIANG_RENDER_SCALE"].flatMap(Double.init) ?? 2 }

    static func write(_ view: NSView, to url: URL) {
        // Layers draw at their window's backing scale, not the bitmap's: an
        // offscreen window that claims `scale` makes them draw that sharp.
        let window = ScaledWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.scale = scale
        let frame = view.frame
        window.contentView = view
        view.frame = frame
        view.layoutSubtreeIfNeeded()
        view.display()
        let size = view.bounds.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                            pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return }
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// A window that reports its own backing scale, for drawing sharper than the screen.
private final class ScaledWindow: NSWindow {
    var scale: CGFloat = 2
    override var backingScaleFactor: CGFloat { scale }
}
