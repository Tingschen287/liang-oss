import AppKit
import LiangUI
import SwiftUI

/// Draws Liang's own views from synthetic rows, light and dark, for checking that a
/// change to how they are built leaves them looking the same.
/// `LIANG_RENDER_SYNTHETIC=<folder>` writes the pictures there and quits. Reads no
/// provider, credential or network: the rows are made up.
@MainActor
enum SynthRender {
    static func runIfAsked() async -> Bool {
        guard let folder = ProcessInfo.processInfo.environment["LIANG_RENDER_SYNTHETIC"] else { return false }
        let base = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let model = AppModel.synthetic(rows: SyntheticRows.make())
        // The VPS ring is this app's own and its figures are private: every
        // picture of it uses invented bytes and anonymous accounts.
        let vps = VPSPreview.monitor()
        let vpsFailed = VPSPreview.failed()
        let state = FloatState()
        let kept = (state.numbers, state.edge, state.visible)
        defer { (state.numbers, state.edge, state.visible) = kept }
        let controller = FloatController.shared
        for dark in [false, true] {
            let tail = dark ? "-dark" : ""
            func file(_ name: String) -> URL { base.appendingPathComponent("\(name)\(tail).png") }
            for (edge, numbers, name) in [(FloatState.Edge.top, true, "capsule-across"), (.left, true, "capsule-upright-numbers"),
                                          (.left, false, "capsule-upright")] {
                state.edge = edge
                state.numbers = numbers
                state.open = nil
                state.hover = nil
                await snap(CapsuleView(model: model, state: state, controller: controller, vps: .monitor(vps)),
                           dark: dark, to: file(name))
            }
            state.edge = .left
            state.numbers = true
            state.open = nil
            state.hover = nil
            await snap(CapsuleView(model: model, state: state, controller: controller, vps: .monitor(vpsFailed)),
                       dark: dark, to: file("capsule-vps-failed"))
            state.numbers = false
            for id in ["claude", "kimi", "opencode-go", "other", "antigravity", "vps"] {
                state.open = nil
                state.hover = id
                await snap(DetailView(model: model, state: state, controller: controller, vps: .monitor(vps)),
                           dark: dark, to: file("hover-\(id)"))
            }
            state.hover = nil
            for id in model.shownPersonal.map(\.id) + ["other", "vps"] {
                state.open = id
                await snap(DetailView(model: model, state: state, controller: controller, vps: .monitor(vps)),
                           dark: dark, to: file("card-\(id)"))
            }
            state.open = "vps"
            await snap(DetailView(model: model, state: state, controller: controller, vps: .monitor(vpsFailed)),
                       dark: dark, to: file("card-vps-noread"))
            // The capsule and the open VPS card together, as they appear on screen.
            state.edge = .left
            state.numbers = true
            state.open = "vps"
            state.hover = nil
            func shownTogether() -> some View {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 14) {
                        CapsuleView(model: model, state: state, controller: controller, vps: .monitor(vps))
                        DetailView(model: model, state: state, controller: controller, vps: .monitor(vps))
                    }
                    Text("合成数据 · VPS 账户为匿名样例").font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
                .padding(20).background(Theme.bg)
            }
            await snap(shownTogether(), dark: dark, to: file("vps-capsule-detail"))
            setenv("LIANG_HOVER", "vps:2", 1)
            await snap(shownTogether(), dark: dark, to: file("vps-capsule-detail-hover"))
            unsetenv("LIANG_HOVER")
            state.open = nil
            await snap(PanelView(model: model), width: 420, dark: dark, to: file("panel"))
            await snap(FullWindowView(model: model), size: CGSize(width: 1280, height: 820), dark: dark, to: file("full"))
            setenv("LIANG_HOVER", "claude:3", 1)
            await snap(FullWindowView(model: model), size: CGSize(width: 1280, height: 820), dark: dark, to: file("full-hover"))
            unsetenv("LIANG_HOVER")
            await snap(FullWindowView(model: model), size: CGSize(width: 2000, height: 1100), dark: dark, to: file("full-wide"))
        }
        return true
    }

    private static func snap<V: View>(_ view: V, width: CGFloat? = nil, size: CGSize? = nil, dark: Bool, to url: URL) async {
        let host = NSHostingView(rootView: view.environment(\.displayScale, PromoRender.scale))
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
        try? await Task.sleep(for: .milliseconds(400))
        PromoRender.write(host, to: url)
    }
}
