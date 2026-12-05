import Quotas
import SwiftUI

/// The rings' measures, shared by the views that draw them and the panels that hold them.
public enum QuotaRingMetrics {
    /// One ring's slot across the column when rings stand alone.
    public static let row: CGFloat = 44

    /// One ring's slot along the column or row.
    public static func slot(numbers: Bool, vertical: Bool) -> CGFloat {
        vertical ? row : (numbers ? 100 : row)
    }
}

/// One ring per source, then the Other group's under a thin rule, with each
/// ring's number beside it when `state.numbers` is on. No frame, no
/// background, no brand mark: place it in a `VStack` or an `HStack` of your own
/// (or inside a bar's), vertical or not as `state.vertical` says.
///
/// Its children join the container's own layout, so rings sit in a bar next to
/// other buttons at the bar's spacing. Hover and press go to `actions`.
public struct QuotaRings: View {
    let model: any QuotaDataSource
    let state: any QuotaRingState
    let actions: any QuotaRingActions

    public init(model: any QuotaDataSource, state: any QuotaRingState, actions: any QuotaRingActions) {
        self.model = model
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        ForEach(model.shownPersonal) { row in
            RingButton(row: row, plan: model.displayPlan(for: row), state: state, actions: actions)
        }
        if model.showsOther {
            OtherButton(model: model, state: state, actions: actions)
        }
    }
}

/// The rings alone, as a column or a row: `QuotaRings` in its own stack.
public struct QuotaRingStack: View {
    let model: any QuotaDataSource
    let state: any QuotaRingState
    let actions: any QuotaRingActions

    public init(model: any QuotaDataSource, state: any QuotaRingState, actions: any QuotaRingActions) {
        self.model = model
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        let layout = state.vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            QuotaRings(model: model, state: state, actions: actions)
        }
        .foregroundStyle(Theme.text)
    }
}

/// Both the floating ring and the dashboard badge use the same value and placeholder.
struct SourceRingReading {
    let quota: UsageQuota?
    let stale: Bool
    let help: String?

    init(row: QuotaRow, plan: QuotaPlan?) {
        let usesPlan = QuotaText.ringUsesPlan(row: row, plan: plan)
        quota = usesPlan ? plan?.quota : row.tightest
        stale = usesPlan ? plan?.isStale == true : row.isStale
        help = usesPlan ? (plan?.staleHelp ?? plan?.hover) : QuotaText.staleHelp(of: row)
    }

    var value: String? { quota.map { "\(Int($0.percentRemaining.rounded()))%" } }
}

/// One source in the rings.
private struct RingButton: View {
    let row: QuotaRow
    /// The plan this source spends, when it has one: its ring draws the plan's share.
    let plan: QuotaPlan?
    let state: any QuotaRingState
    let actions: any QuotaRingActions

    var body: some View {
        let vertical = state.vertical
        let slot = QuotaRingMetrics.slot(numbers: state.numbers, vertical: vertical)
        let reading = SourceRingReading(row: row, plan: plan)
        let left = reading.quota?.percentRemaining
        Button {
            actions.toggle(row.id)
        } label: {
            HStack(spacing: 8) {
                QuotaRing(id: row.id, left: left, available: row.available || reading.value != nil,
                          size: 32, stale: reading.stale)
                if state.numbers {
                    Text(reading.value ?? QuotaText.value(of: row))
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(left.map { Theme.tone(left: $0) } ?? QuotaText.valueColor(of: row))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .opacity(reading.stale ? 0.6 : 1)
                }
            }
            .padding(.horizontal, state.numbers ? 8 : 0)
            .frame(width: vertical ? nil : slot, height: vertical ? slot : nil)
            .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
            .background(RoundedRectangle(cornerRadius: 14)
                .fill(state.open == row.id || state.hover == row.id ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { actions.hover(row.id, $0) }
        .help(reading.help ?? "")
        .accessibilityLabel(QuotaText.ringLabel(row: row, plan: plan))
    }
}

/// A quota's share left as a ring, its source's mark inside.
public struct QuotaRing: View {
    let id: String
    /// The share left, 0–100; `nil` draws the track alone.
    let left: Double?
    let available: Bool
    let size: CGFloat
    /// Old figures draw faint, like an unavailable source but less so.
    var stale = false
    /// The ring's stroke. A small ring in a sidebar wants a thinner one.
    var lineWidth: CGFloat = 3

    public init(row: QuotaRow, size: CGFloat) {
        self.init(id: row.id, left: row.tightest?.percentRemaining, available: row.available, size: size)
        stale = row.isStale
    }

    public init(id: String, left: Double?, available: Bool, size: CGFloat, stale: Bool = false, lineWidth: CGFloat = 3) {
        self.id = id
        self.left = left
        self.available = available
        self.size = size
        self.stale = stale
        self.lineWidth = lineWidth
    }

    public var body: some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: lineWidth)
            if let left, left > 0 {
                Circle()
                    .trim(from: 0, to: max(0.02, min(1, left / 100)))
                    .stroke(Theme.tone(left: left), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            SourceLogo(id: id, size: size / 2)
        }
        .padding(lineWidth / 2)
        .frame(width: size, height: size)
        .opacity(available ? (stale ? 0.6 : 1) : 0.45)
    }
}

/// The Other group's ring: its tightest share quota, under a thin rule.
private struct OtherButton: View {
    let model: any QuotaDataSource
    let state: any QuotaRingState
    let actions: any QuotaRingActions

    var body: some View {
        let vertical = state.vertical
        let slot = QuotaRingMetrics.slot(numbers: state.numbers, vertical: vertical)
        let left = model.otherTightest?.percentRemaining
        let stale = model.otherIsStale
        let staleHelp = QuotaText.staleHelp(staleness: model.otherStaleness, capturedAt: model.otherCapturedAt)
        Button {
            actions.toggle("other")
        } label: {
            HStack(spacing: 8) {
                QuotaRing(id: "other", left: left, available: true, size: 32, stale: stale)
                if state.numbers {
                    Text(left.map { "\(Int($0.rounded()))%" } ?? "其他")
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(left.map { Theme.tone(left: $0) } ?? Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .opacity(stale ? 0.6 : 1)
                }
            }
            .padding(.horizontal, state.numbers ? 8 : 0)
            .frame(width: vertical ? nil : slot, height: vertical ? slot : nil)
            .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
            .background(RoundedRectangle(cornerRadius: 14)
                .fill(state.open == "other" || state.hover == "other" ? Theme.hover : .clear))
            .overlay(alignment: vertical ? .top : .leading) {
                // The rule between the person's sources and the Other group's.
                Rectangle().fill(Theme.border)
                    .frame(width: vertical ? 24 : 1, height: vertical ? 1 : 24)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { actions.hover("other", $0) }
        .help(staleHelp ?? "")
        .accessibilityLabel(left.map { "其他，剩余 \(Int($0.rounded()))%" } ?? "其他")
    }
}
