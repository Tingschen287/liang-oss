import AppKit
import LiangCore
import SwiftUI

@main
struct LiangApp: App {
    @State private var model = ProcessInfo.processInfo.environment["LIANG_RENDER_SYNTHETIC"] == nil
        ? AppModel() : AppModel.synthetic(rows: [])

    init() {
        // A menu-bar app: no Dock icon, no app menu.
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Liang — 完整看板", id: "full") {
            FullWindowView(model: model)
        }
        .defaultSize(width: 1280, height: 820)
    }
}
