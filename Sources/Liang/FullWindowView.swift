import LiangUI
import SwiftUI

/// The full dashboard window: LiangUI's board, with Liang's own slots under the rankings.
struct FullWindowView: View {
    let model: AppModel

    var body: some View {
        FullDashboardView(model: model, slots: DashboardSlot.all.map { BoardSlot(id: $0.id, content: $0.content()) })
    }
}
