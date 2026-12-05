import LiangUI
import SwiftUI

/// The smallest app that embeds LiangUI: a toolbar strip with the rings in it, no
/// 量 mark and no frame; the hover capsule and the detail card beside it; the full
/// board in place of the content. All of it from `SyntheticQuotaModel`'s made-up rows.
struct DemoShell: View {
    let model: SyntheticQuotaModel
    let state: SyntheticRingState
    let actions: SyntheticRingActions
    @Binding var showsBoard: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                // The rings join the strip like any other buttons: no head, no frame.
                QuotaRingStack(model: model, state: state, actions: actions)
                Rectangle().fill(Theme.border).frame(width: 24, height: 1).padding(.vertical, 6)
                Image(systemName: "gearshape").foregroundStyle(Theme.muted).frame(height: 36)
                Image(systemName: "circle.lefthalf.filled").foregroundStyle(Theme.muted).frame(height: 36)
            }
            .padding(.bottom, 10)
            .frame(width: 64)
            .background(Theme.panel)
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }

            ZStack(alignment: .bottomLeading) {
                if showsBoard {
                    FullDashboardView(model: model, showsBrandMark: false, minimumSize: nil)
                } else {
                    Theme.bg
                    Text("LiangUI demo · synthetic rows").font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !showsBoard {
                    QuotaDetailView(model: model, state: state, actions: actions) {
                        AnyView(Button(state.numbers ? "只显示圆环" : "显示数字") { state.numbers.toggle() })
                    }
                    .padding(8)
                }
            }
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
    }
}
