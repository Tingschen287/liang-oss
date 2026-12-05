import AppKit
import LiangUI
import SwiftUI

struct DemoApp: App {
    @State private var model = SyntheticQuotaModel()
    @State private var state = SyntheticRingState()
    @State private var showsBoard = false

    var body: some Scene {
        WindowGroup("LiangUI demo") {
            DemoShell(model: model, state: state, actions: actions, showsBoard: $showsBoard)
                .frame(minWidth: 760, minHeight: 600)
                .task {
                    if await Render.runIfAsked() { exit(0) }
                }
        }
    }

    private var actions: SyntheticRingActions {
        let actions = SyntheticRingActions(state: state)
        actions.onShowFull = { showsBoard.toggle() }
        return actions
    }
}

DemoApp.main()
