import AppKit
import LiangUI
import Quotas
import SwiftUI

/// The capsule on the screen edge: the 量 mark, then one ring per source with its mark
/// inside, and its number beside it when numbers are on. Dragged anywhere, it
/// sticks to the nearest edge.
struct CapsuleView: View {
    let model: AppModel
    @Bindable var state: FloatState
    let controller: FloatController
    /// The person's VPS ring, when this Mac has one. The offscreen renderer
    /// hands in made-up figures; the app leaves it automatic.
    var vps: VPSRingSource = .automatic
    @State private var headHover = false

    var body: some View {
        let vertical = state.vertical
        let rings = vps.vps
        let rows = model.capsule.count + (rings == nil ? 0 : 1)
        let size = FloatGeometry.size(rows: rows, numbers: state.numbers, vertical: vertical)
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            Button {
                state.numbers.toggle()
            } label: {
                HStack(spacing: 6) {
                    LiangMark(left: model.tightest?.percentRemaining).frame(width: 26 * LiangMark.aspect, height: 26)
                    if state.numbers {
                        Text(Format.tokens(model.todayTotal)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    }
                }
                .frame(width: vertical ? nil : FloatGeometry.headLength(numbers: state.numbers, vertical: false),
                       height: vertical ? FloatGeometry.head : nil)
                .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(headHover ? Theme.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hovering($headHover)
            .help(state.numbers ? "只显示圆环" : "显示数字")
            .accessibilityLabel(state.numbers ? "只显示圆环" : "显示数字")

            // The rings join this stack's layout: the capsule only adds its head, frame and drag.
            QuotaRings(model: model, state: state, actions: controller)
            // The person's own VPS, after every source and the Other group.
            if let rings {
                VPSRingButton(vps: rings, state: state, actions: controller)
            }
        }
        .padding(FloatGeometry.padding)
        .frame(width: size.width, height: size.height)
        .background(RoundedRectangle(cornerRadius: 22).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.border))
        .foregroundStyle(Theme.text)
        .simultaneousGesture(DragGesture(minimumDistance: 4)
            .onChanged { _ in controller.dragChanged() }
            .onEnded { _ in controller.dragEnded() })
    }
}

/// What the detail panel shows: LiangUI's card or hover capsule, with Liang's
/// own items in the card's ⋯ menu.
struct DetailView: View {
    let model: AppModel
    @Bindable var state: FloatState
    let controller: FloatController
    /// The screen's height cap, for the Other-group card and the VPS card.
    var maxCardHeight: CGFloat? = nil
    var vps: VPSRingSource = .automatic

    var body: some View {
        Group {
            if state.open == "vps", let vps = vps.vps {
                VPSCard(vps: vps, style: .detail, maxHeight: maxCardHeight, actions: controller,
                        pinned: state.pinnedVPSDay, onPin: { state.pinnedVPSDay = $0 })
            } else if state.open == nil, state.hover == "vps", let vps = vps.vps {
                VPSHoverLine(vps: vps)
            } else {
                QuotaDetailView(model: model, state: state, actions: controller, otherMaxHeight: maxCardHeight) {
                    AnyView(Group {
                        Button(state.numbers ? "只显示圆环" : "显示数字") { state.numbers.toggle() }
                        Button("隐藏悬浮窗") { state.visible = false }
                        Divider()
                        Button("退出 Liang") { NSApplication.shared.terminate(nil) }
                    })
                }
            }
        }
        .foregroundStyle(Theme.text)
        .fixedSize()
    }
}
