import AppKit
import LiangUI
import Quotas
import SwiftUI

/// Menu bar option ③: the 量 mark alone, in one ink like the system's own icons.
struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: mark)
            .task {
                if await SynthRender.runIfAsked() { exit(0) }
                model.start()
                SystemMonitor.shared.start()
                LoginItem.askOnFirstLaunch()
                LoginItem.followMoves()
                VPSMonitor.shared.start()
                FloatController.shared.start(model: model) {
                    openWindow(id: "full")
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                await PromoRender.run(model: model)
                // `LIANG_RENDER_FULL=<png path>` draws the full window there once the
                // year is read, for checking its look without a screen to capture.
                if let path = ProcessInfo.processInfo.environment["LIANG_RENDER_FULL"] {
                    // Promo already waited for this refresh. Fetching again at once
                    // can hit a rate limit and wipe the figures off the card.
                    if model.lastRefresh == nil { await model.refreshAutomatically() }
                    await model.showYear()
                    if VPSMonitor.isConfigured { await VPSMonitor.shared.refresh() }
                    for dark in [false, true] {
                        let view = NSHostingView(rootView: FullWindowView(model: model)
                            .environment(\.displayScale, PromoRender.scale))
                        view.frame = NSRect(x: 0, y: 0, width: 1280, height: 820)
                        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        view.layoutSubtreeIfNeeded()
                        try? await Task.sleep(for: .milliseconds(500))
                        let file = dark ? path.replacingOccurrences(of: ".png", with: "-dark.png") : path
                        PromoRender.write(view, to: URL(fileURLWithPath: file))
                    }
                    if let asked = ProcessInfo.processInfo.environment["LIANG_FLOAT_OPEN"] {
                        let id = asked == "opencode" ? "opencode-go" : asked
                        let state = FloatState()
                        state.open = id
                        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
                        for dark in [false, true] {
                            let host = NSHostingView(rootView: DetailView(model: model, state: state, controller: FloatController.shared)
                                .environment(\.displayScale, PromoRender.scale))
                            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                            host.frame = NSRect(x: 0, y: 0, width: 400, height: 720)
                            host.layoutSubtreeIfNeeded()
                            let fit = host.fittingSize
                            host.frame = NSRect(x: 0, y: 0, width: max(340, fit.width), height: max(1, fit.height))
                            host.layoutSubtreeIfNeeded()
                            try? await Task.sleep(for: .milliseconds(500))
                            let name = dark ? "card-dark.png" : "card.png"
                            PromoRender.write(host, to: folder.appendingPathComponent(name))
                        }
                    }
                }
            }
    }

    /// The mark drawn as a template bitmap: a menu bar label only shows text and
    /// images, and a template takes the menu bar's own ink, light or dark.
    private var mark: NSImage {
        let view = LiangMark(ink: .black)
            .frame(width: 14 * LiangMark.aspect, height: 14)
            .padding(.vertical, 2)
        let renderer = ImageRenderer(content: view)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}
