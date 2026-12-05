import AppKit
import Quotas
import SwiftUI

/// What the detail panel shows: the open ring's card (a source's or the
/// Other group's), or the hovered ring's one-line capsule. Nothing when neither is set.
///
/// `menu` fills the card's ⋯ menu: the app's own items (show numbers, hide, quit).
public struct QuotaDetailView: View {
    let model: any QuotaDataSource
    let state: any QuotaRingState
    let actions: any QuotaRingActions
    let otherMaxHeight: CGFloat?
    let menu: () -> AnyView

    public init(model: any QuotaDataSource, state: any QuotaRingState, actions: any QuotaRingActions,
                otherMaxHeight: CGFloat? = nil,
                menu: @escaping () -> AnyView = { AnyView(EmptyView()) }) {
        self.model = model
        self.state = state
        self.actions = actions
        self.otherMaxHeight = otherMaxHeight
        self.menu = menu
    }

    public var body: some View {
        Group {
            if state.open == "other" {
                OtherCard(model: model, actions: actions, maxHeight: otherMaxHeight, menu: menu)
            } else if let id = state.open, let row = model.rows.first(where: { $0.id == id }) {
                SourceCard(row: row, plan: model.displayPlan(for: row), maxHeight: otherMaxHeight, actions: actions, menu: menu)
            } else if state.hover == "other" {
                OtherLine(model: model)
            } else if let id = state.hover, let row = model.rows.first(where: { $0.id == id }) {
                HoverLine(row: row, plan: model.displayPlan(for: row))
            }
        }
        .foregroundStyle(Theme.text)
        .fixedSize()
    }
}

/// A hovered ring's quotas on one line. When the source has a plan beside
/// its own quotas, the plan's figures follow on the line — and so does the
/// staleness the icon and the tooltip explain.
private struct HoverLine: View {
    let row: QuotaRow
    var plan: QuotaPlan? = nil

    private var stale: Bool { QuotaText.hoverIsStale(row: row, plan: plan) }

    private var staleHelp: String? { QuotaText.hoverStaleHelp(row: row, plan: plan) }

    var body: some View {
        HStack(spacing: 10) {
            Text(Theme.source(row.id).name).font(.system(size: 12, weight: .semibold))
            if stale {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 10)).foregroundStyle(Theme.warn)
            }
            let quotas = QuotaText.quotas(of: row)
            if quotas.isEmpty, plan == nil {
                Text(QuotaText.summary(of: row)).font(.system(size: 12)).foregroundStyle(Theme.muted)
            } else {
                ForEach(Array(quotas.enumerated()), id: \.offset) { _, quota in
                    HStack(spacing: 4) {
                        Text(Format.quotaLabel(quota)).foregroundStyle(Theme.muted)
                        Text("\(Int(quota.percentRemaining.rounded()))%").fontWeight(.semibold)
                            .foregroundStyle(Theme.tone(left: quota.percentRemaining))
                    }
                    .font(.system(size: 12)).monospacedDigit()
                    .opacity(row.isStale ? 0.6 : 1)
                }
            }
            if let plan {
                Text(plan.hover).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .lineLimit(row.id == "opencode-go" || quotas.isEmpty ? 1 : nil)
                    .truncationMode(.middle)
                    .opacity(plan.isStale ? 0.6 : 1)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: row.id == "opencode-go" ? 560 : nil)
        .frame(height: 30)
        .background(Capsule().fill(Theme.bg))
        .overlay(Capsule().strokeBorder(Theme.border))
        .help(row.id == "opencode-go" ? QuotaText.hoverText(row: row, plan: plan) : staleHelp ?? "")
    }
}

/// An open ring's card: its quotas, left or burn rate, and today by the hour.
private struct SourceCard: View {
    let row: QuotaRow
    /// An additional plan this source spends, alongside its own quota bars.
    let plan: QuotaPlan?
    let maxHeight: CGFloat?
    let actions: any QuotaRingActions
    let menu: () -> AnyView
    @State private var hoveredHour: Int?
    /// Height of the peak hour's bar.
    private static let chartHeight: CGFloat = 96
    private static let columnSpacing: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            cardContent
            footer
        }
        .frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border))
        .coordinateSpace(.named("sourceCard"))
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            quotaBlock
            Divider().overlay(Theme.border)
            hours
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SourceLogo(id: row.id, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(Theme.source(row.id).name).font(.system(size: 14, weight: .semibold))
                if row.id != "opencode-go" {
                    HStack(spacing: 4) {
                        Text(headerTitle)
                            .font(.system(size: 11)).foregroundStyle(headerStale ? Theme.warn : Theme.muted)
                            .lineLimit(plan != nil ? 2 : 1)
                        if let staleHelp {
                            Image(systemName: "clock.badge.exclamationmark")
                                .font(.system(size: 10)).foregroundStyle(Theme.warn)
                                .help(staleHelp)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            Button(action: actions.close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26)
            }
            .buttonStyle(QuietStyle(radius: 7))
            .accessibilityLabel("关闭")
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.top, 14).padding(.bottom, 10)
    }

    /// A history-only source names its shared plan here.
    private var headerTitle: String {
        if let plan, row.isUsageOnly {
            guard plan.quota != nil else { return plan.unknown }
            var text = plan.title
            if plan.isStale, let at = plan.capturedAt {
                text += " · " + Format.dataTime(at)
            }
            return text
        }
        return QuotaText.plan(of: row) + (row.isStale ? row.snapshot.map { " · " + Format.dataTime($0.capturedAt) } ?? "" : "")
    }

    private var headerStale: Bool {
        if let plan, row.isUsageOnly { return plan.quota != nil && plan.isStale }
        return row.isStale
    }

    private var staleHelp: String? {
        if let plan, row.isUsageOnly {
            guard plan.quota != nil else { return nil }
            return plan.staleHelp
        }
        return QuotaText.staleHelp(of: row)
    }

    private var quotaBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            let quotas = QuotaText.quotas(of: row)
            if row.id == "opencode-go" {
                HStack(spacing: 4) {
                    Text("Go").font(.system(size: 12, weight: .semibold))
                    if row.isStale {
                        Image(systemName: "clock.badge.exclamationmark")
                            .font(.system(size: 10)).foregroundStyle(Theme.warn)
                    }
                }
                .help(QuotaText.staleHelp(of: row) ?? "")
            }
            VStack(alignment: .leading, spacing: 8) {
                if let plan, row.isUsageOnly {
                    if let quota = plan.quota {
                        quotaLine(quota)
                            .opacity(plan.isStale ? 0.6 : 1)
                    }
                } else if quotas.isEmpty {
                    Text(QuotaText.summary(of: row)).font(.system(size: 12)).foregroundStyle(Theme.muted)
                } else {
                    ForEach(Array(quotas.enumerated()), id: \.offset) { _, quota in
                        if row.id == "opencode-go" {
                            VStack(alignment: .trailing, spacing: 3) {
                                quotaLine(quota, showsReset: false)
                                    .help("已用 \(Int(quota.percentUsed.rounded()))%")
                                HStack {
                                    Text("已用 \(Int(quota.percentUsed.rounded()))%")
                                    Spacer()
                                    if let at = quota.resetsAt { Text(Format.planReset(at)) }
                                }
                                .font(.system(size: 11)).foregroundStyle(Theme.muted).monospacedDigit()
                            }
                        } else {
                            quotaLine(quota)
                        }
                    }
                }
            }
            .opacity(row.isStale ? 0.6 : 1)
            .help(staleHelp ?? "")
            if let plan, !row.isUsageOnly {
                Divider().overlay(Theme.border)
                HStack(spacing: 4) {
                    Text(plan.title).font(.system(size: 12, weight: .semibold))
                    if plan.quota != nil && plan.isStale {
                        Image(systemName: "clock.badge.exclamationmark")
                            .font(.system(size: 10)).foregroundStyle(Theme.warn)
                    }
                }
                .help(plan.staleHelp ?? "")
                if let quota = plan.quota {
                    planMeter(quota, plan: plan).opacity(plan.isStale ? 0.6 : 1)
                } else {
                    Text(plan.unknown).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 12)
    }

    /// The shared plan on the same bar as the other cards. The fill is what
    /// is left. The amount and the full reset sit under the bar:
    /// the shared row's reset column only fits a short date.
    private func planMeter(_ quota: UsageQuota, plan: QuotaPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            quotaLine(quota, label: plan.title, showsReset: false)
            HStack(spacing: 8) {
                if let money = plan.spent {
                    Text(money).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
                Spacer(minLength: 8)
                if let at = quota.resetsAt {
                    Text(Format.planReset(at))
                        .font(.system(size: 11)).foregroundStyle(Theme.muted).monospacedDigit()
                }
            }
        }
    }

    private var hours: some View {
        let hours = row.hours
        let chart = HourChartData(hours: hours)
        return VStack(alignment: .leading, spacing: 10) {
            DayStats(hours: hours)
            GeometryReader { geo in
                let step = (geo.size.width + Self.columnSpacing) / CGFloat(max(1, hours.count))
                HStack(alignment: .bottom, spacing: Self.columnSpacing) {
                    ForEach(chart.segments.indices, id: \.self) { index in
                        let segments = chart.segments[index]
                        let bar = chart.barLayout(at: index, chartHeight: Self.chartHeight)
                        VStack(spacing: bar.gap) {
                            ForEach(Array(segments.indices.reversed()), id: \.self) { segmentIndex in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(segments[segmentIndex].color)
                                    .frame(height: bar.segmentHeights[segmentIndex])
                            }
                        }
                        .frame(height: bar.height, alignment: .bottom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .opacity(hoveredHour == nil || hoveredHour == index ? 1 : 0.45)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        guard !hours.isEmpty else { return }
                        hoveredHour = min(hours.count - 1, max(0, Int((point.x + Self.columnSpacing / 2) / step)))
                    case .ended: hoveredHour = nil
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let hour = hoveredHour, hours.indices.contains(hour) {
                        HourTip(hour: hours[hour], models: chart.segments[hour])
                            .offset(x: min(max(0, (CGFloat(hour) + 0.5) * step - HourTip.width / 2),
                                           geo.size.width - HourTip.width))
                            .visualEffect { tip, geometry in
                                let top = geometry.frame(in: .named("sourceCard")).minY
                                return tip.offset(y: max(8 - top, -geometry.size.height - 6))
                            }
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: Self.chartHeight)
            HStack {
                Text(hours.first.map { QuotaText.hourLabel($0.start) } ?? "")
                Spacer()
                Text("24:00")
            }
            .font(.system(size: 10)).foregroundStyle(Theme.muted)
            if !chart.legend.isEmpty {
                HourModelList(models: chart.legend)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .zIndex(1)
    }

    private var footer: some View {
        HStack {
            SettingsMenu { menu() }
            Spacer()
            Button("完整看板", action: actions.showFull)
                .buttonStyle(PillStyle(filled: true))
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
    }
}

/// The Other group on one line: each plan's tightest share or its money.
private struct OtherLine: View {
    let model: any QuotaDataSource

    var body: some View {
        HStack(spacing: 10) {
            Text("其他").font(.system(size: 12, weight: .semibold))
            if model.otherIsStale {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 10)).foregroundStyle(Theme.warn)
            }
            ForEach(model.otherRows) { row in
                HStack(spacing: 4) {
                    Text(Theme.source(row.id).name).foregroundStyle(Theme.muted)
                    if let tight = row.tightest {
                        Text("\(Int(tight.percentRemaining.rounded()))%").fontWeight(.semibold)
                            .foregroundStyle(Theme.tone(left: tight.percentRemaining))
                    } else if let money = row.balance?.formattedDollarRemaining {
                        Text(money).fontWeight(.semibold)
                    } else {
                        Text("—").foregroundStyle(Theme.muted)
                    }
                }
                .font(.system(size: 12)).monospacedDigit()
                .opacity(row.isStale ? 0.6 : 1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Capsule().fill(Theme.bg))
        .overlay(Capsule().strokeBorder(Theme.border))
        .help(model.otherIsStale
              ? QuotaText.staleHelp(staleness: model.otherStaleness, capturedAt: model.otherCapturedAt) ?? "数据过时" : "")
    }
}

/// One quota: its name, a bar of what is left, the percent, and a short reset.
/// `label` replaces the type name. `showsReset` is false when the caller
/// draws a longer reset itself.
private func quotaLine(_ quota: UsageQuota, label: String? = nil, showsReset: Bool = true) -> some View {
    let left = quota.percentRemaining
    let tone = Theme.tone(left: left)
    return HStack(spacing: 8) {
        Text(label ?? Format.quotaLabel(quota)).foregroundStyle(Theme.muted)
            .lineLimit(label == nil ? 1 : nil).fixedSize(horizontal: false, vertical: true)
            .frame(width: 84, alignment: .leading)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule().fill(tone).frame(width: geo.size.width * max(0, min(1, left / 100)))
            }
        }
        .frame(height: 6)
        Text("\(Int(left.rounded()))%").fontWeight(.semibold).foregroundStyle(tone).frame(width: 40, alignment: .trailing)
        if showsReset {
            Text(Format.reset(quota)).foregroundStyle(Theme.muted).frame(width: 44, alignment: .trailing).lineLimit(1)
        }
    }
    .font(.system(size: 12)).monospacedDigit()
}

/// The Other group's plans together: each one's quotas used, or the money it holds or spent.
private struct OtherCard: View {
    let model: any QuotaDataSource
    let actions: any QuotaRingActions
    let maxHeight: CGFloat?
    let menu: () -> AnyView

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SourceLogo(id: "other", size: 18)
                Text("其他").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 8)
                Button(action: actions.close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26)
                }
                .buttonStyle(QuietStyle(radius: 7))
                .accessibilityLabel("关闭")
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.top, 14).padding(.bottom, 8)
            if maxHeight != nil {
                ViewThatFits(in: .vertical) {
                    plans
                    ScrollView { plans }
                }
            } else {
                plans
            }
            HStack {
                SettingsMenu { menu() }
                Spacer()
                Button("完整看板", action: actions.showFull)
                    .buttonStyle(PillStyle(filled: true))
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 12)
        }
        .frame(width: 340)
        .frame(maxHeight: maxHeight)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border))
    }

    private var plans: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.otherRows) { row in
                PlanSection(row: row)
            }
        }
    }
}

/// One Other-group plan in the card.
private struct PlanSection: View {
    let row: QuotaRow

    var body: some View {
        let quotas = QuotaText.quotas(of: row)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SourceLogo(id: row.id, size: 16)
                Text(Theme.source(row.id).name).font(.system(size: 12, weight: .semibold))
                if let plan = row.snapshot?.accountTier.map(\.displayName) {
                    Text(plan).font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                if let staleHelp = QuotaText.staleHelp(of: row) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 10)).foregroundStyle(Theme.warn).help(staleHelp)
                }
                Spacer()
                if let balance = row.balance, let money = balance.formattedDollarRemaining {
                    Text("\(Format.quotaLabel(balance)) \(money)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
            }
            if let note = row.balance?.resetText {
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            ForEach(Array(quotas.enumerated()), id: \.offset) { _, quota in
                let left = quota.percentRemaining
                let tone = Theme.tone(left: left)
                HStack(spacing: 8) {
                    Text(Format.quotaLabel(quota)).foregroundStyle(Theme.muted).frame(width: 64, alignment: .leading).lineLimit(1)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.track)
                            Capsule().fill(tone).frame(width: geo.size.width * max(0, min(1, left / 100)))
                        }
                    }
                    .frame(height: 6)
                    Text("\(Int(left.rounded()))%").fontWeight(.semibold).foregroundStyle(tone).frame(width: 40, alignment: .trailing)
                    Text(Format.reset(quota)).foregroundStyle(Theme.muted).frame(width: 44, alignment: .trailing)
                }
                .font(.system(size: 12)).monospacedDigit()
            }
            if quotas.isEmpty && row.balance == nil {
                Text(row.available ? QuotaText.summary(of: row) : "未配置 key").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// Today in figures: input and output, the total, the cache's
/// writes, reads and hit rate, and what it would cost at list price.
public struct DayStats: View {
    let totals: UsageTotals
    var title = "今天"
    var costNote = "按各家 API 标价估算，并非实际扣费"
    /// The panel's size, a step up from the floating card's.
    var large = false

    public init(totals: UsageTotals, title: String, costNote: String, large: Bool = false) {
        self.totals = totals
        self.title = title
        self.costNote = costNote
        self.large = large
    }

    public init(hours: [HourlyUsage]) {
        var totals = UsageTotals()
        for hour in hours { totals.add(hour) }
        self.totals = totals
    }

    public var body: some View {
        let input = totals.input
        let output = totals.output
        let written = totals.cacheWrite
        let read = totals.cacheRead
        // The prompt is everything sent: fresh input, cache writes and cache reads.
        let prompt = input + written + read
        let costs = totals.cost.map { [$0] } ?? []
        let heading = Font.system(size: large ? 13.5 : 12, weight: .semibold)
        VStack(alignment: .leading, spacing: large ? 12 : 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(heading)
                Spacer()
                if !costs.isEmpty {
                    let guessed = totals.guessedModels.sorted().map { $0.isEmpty ? "未标明的模型" : $0 }
                    HStack(spacing: 4) {
                        if !guessed.isEmpty {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: large ? 11.5 : 10.5)).foregroundStyle(Theme.warn)
                        }
                        Text((totals.isEstimate ? "≈ " : "") + Format.money(costs.reduce(0, +)))
                            .font(heading).monospacedDigit()
                    }
                    .help(!totals.isEstimate ? ""
                          : guessed.isEmpty ? costNote
                          : costNote + "\n" + guessed.joined(separator: "、") + " 还不在价格表里，暂按默认价估算")
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: large ? 12 : 8) {
                GridRow {
                    Stat(symbol: "arrow.up", label: "输入", large: large, value: Format.tokens(input))
                    Stat(symbol: "arrow.down", label: "输出", large: large, value: Format.tokens(output))
                    Stat(symbol: "sum", label: "总计", large: large, value: Format.tokens(input + output + written + read))
                }
                GridRow {
                    Stat(symbol: "tray.and.arrow.down", label: "缓存写", large: large, value: Format.tokens(written))
                    Stat(symbol: "tray.and.arrow.up", label: "缓存读", large: large, value: Format.tokens(read))
                    Stat(symbol: "scope", label: "命中率", large: large,
                         value: prompt > 0 ? String(format: "%.0f%%", Double(read) / Double(prompt) * 100) : "—")
                }
            }
        }
    }
}

/// One figure with its icon and name.
public struct Stat: View {
    let symbol: String
    let label: String
    var large = false
    let value: String

    public init(symbol: String, label: String, large: Bool = false, value: String) {
        self.symbol = symbol
        self.label = label
        self.large = large
        self.value = value
    }

    public var body: some View {
        HStack(spacing: large ? 8 : 6) {
            Image(systemName: symbol).font(.system(size: large ? 13 : 11, weight: .medium)).foregroundStyle(Theme.muted)
                .frame(width: large ? 16 : 14)
            VStack(alignment: .leading, spacing: large ? 2 : 1) {
                Text(value).font(.system(size: large ? 16 : 13, weight: .semibold)).monospacedDigit()
                Text(label).font(.system(size: large ? 11.5 : 10)).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The shared breakdown for a card's bars, hour tip and legend.
struct HourChartData {
    struct ModelUsage: Identifiable, Equatable {
        let id: String
        let tokens: Int
        var name: String { id.isEmpty ? "未标明的模型" : id }
        @MainActor var color: Color { ModelColors.color(for: id) }
    }

    struct BarLayout {
        let height: CGFloat
        let gap: CGFloat
        let segmentHeights: [CGFloat]
    }

    let legend: [ModelUsage]
    let segments: [[ModelUsage]]
    private let hourlyTotals: [Int]
    private let peak: Int

    init(hours: [HourlyUsage]) {
        hourlyTotals = hours.map(\.total)
        peak = hourlyTotals.max() ?? 0
        var totals: [String: Int] = [:]
        let byHour = hours.map { hour in
            var models: [String: Int] = [:]
            for (model, tokens) in hour.byModel {
                let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
                models[name, default: 0] += tokens
                totals[name, default: 0] += tokens
            }
            return models
        }
        let order = totals.keys.sorted {
            let first = totals[$0, default: 0], second = totals[$1, default: 0]
            return first == second ? $0 < $1 : first > second
        }
        legend = Self.usage(in: totals, orderedBy: order)
        segments = byHour.map { Self.usage(in: $0, orderedBy: order) }
    }

    func barLayout(at index: Int, chartHeight: CGFloat) -> BarLayout {
        let models = segments[index]
        let total = hourlyTotals[index]
        guard total > 0, !models.isEmpty else {
            return BarLayout(height: 0, gap: 0, segmentHeights: [])
        }

        let height = chartHeight * (CGFloat(total) / CGFloat(peak))
        let count = CGFloat(models.count)
        // Shrink both the segment minimum and the gaps to fit this hour's bar.
        let minimum = min(1.5, height / (2.5 * count))
        let gap = count > 1 ? min(1, minimum) : 0
        let remaining = height - count * minimum - (count - 1) * gap
        let segmentTotal = models.reduce(CGFloat.zero) { $0 + CGFloat($1.tokens) }
        let segmentHeights = models.map { minimum + remaining * (CGFloat($0.tokens) / segmentTotal) }
        return BarLayout(height: height, gap: gap, segmentHeights: segmentHeights)
    }

    private static func usage(in counts: [String: Int], orderedBy order: [String]) -> [ModelUsage] {
        order.compactMap { model in
            guard let tokens = counts[model], tokens > 0 else { return nil }
            return ModelUsage(id: model, tokens: tokens)
        }
    }
}

/// One hour's spend, by model, above the bar it belongs to.
private struct HourTip: View {
    static let width: CGFloat = 192
    let hour: HourlyUsage
    let models: [HourChartData.ModelUsage]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(QuotaText.hourRange(hour.start)).foregroundStyle(Theme.muted)
            Text("\(Format.tokens(hour.total)) tokens").font(.system(size: 13, weight: .semibold))
            if !models.isEmpty {
                HourModelList(models: models)
            }
        }
        .font(.system(size: 11)).monospacedDigit()
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
    }
}

/// Per-model tokens, in the same colors as the stacked bars.
private struct HourModelList: View {
    let models: [HourChartData.ModelUsage]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(models) { model in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(model.color)
                        .frame(width: 8, height: 8)
                    Text(model.name)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(Format.tokens(model.tokens)).fixedSize()
                }
            }
        }
        .font(.system(size: 11)).monospacedDigit()
    }
}

/// What the capsule and its detail say about a source.
public enum QuotaText {
    /// Quotas worth a bar — the short window first, then the long one, then the rest.
    public static func quotas(of row: QuotaRow) -> [UsageQuota] {
        let rank: (UsageQuota) -> Int = { quota in
            switch quota.quotaType {
            case .session: 0
            case .weekly: 1
            default: 2
            }
        }
        return row.meteredQuotas().sorted { rank($0) < rank($1) }
    }

    /// The number beside a ring: the tightest quota's share left, else money left, else today's tokens.
    public static func value(of row: QuotaRow) -> String {
        if let tight = row.tightest { return "\(Int(tight.percentRemaining.rounded()))%" }
        if let balance = row.balance, let money = balance.formattedDollarRemaining { return money }
        return row.today.map(Format.tokens) ?? "—"
    }

    public static func valueColor(of row: QuotaRow) -> Color {
        row.tightest.map { Theme.tone(left: $0.percentRemaining) } ?? Theme.muted
    }

    public static func label(of row: QuotaRow) -> String {
        let name = Theme.source(row.id).name
        if let tight = row.tightest { return "\(name)，剩余 \(Int(tight.percentRemaining.rounded()))%" }
        return "\(name)，\(summary(of: row))"
    }

    static func ringLabel(row: QuotaRow, plan: QuotaPlan?) -> String {
        guard let plan else { return label(of: row) }
        var text = row.isUsageOnly ? Theme.source(row.id).name : label(of: row)
        if ringUsesPlan(row: row, plan: plan), let quota = plan.quota {
            if row.id == "opencode-go", let go = row.tightest {
                text = "\(Theme.source(row.id).name)，Go 剩余 \(Int(go.percentRemaining.rounded()))%"
            }
            text += "，圆环剩余 \(Int(quota.percentRemaining.rounded()))%"
        }
        return text + "，\(plan.hover)"
    }

    public static func staleHelp(of row: QuotaRow) -> String? {
        return staleHelp(staleness: row.staleness, capturedAt: row.snapshot?.capturedAt)
    }

    /// Both displayed sets of figures keep their own freshness.
    public static func hoverIsStale(row: QuotaRow, plan: QuotaPlan?) -> Bool {
        guard let plan else { return row.isStale }
        return (row.tightest != nil && row.isStale) || plan.isStale
    }

    /// What a hovered line's tooltip explains. `nil` while the plan it shows
    /// is unknown: there are no figures to be old.
    public static func hoverStaleHelp(row: QuotaRow, plan: QuotaPlan?) -> String? {
        guard plan != nil else { return staleHelp(of: row) }
        var parts: [String] = []
        if row.tightest != nil, let help = staleHelp(of: row) {
            parts.append((row.id == "opencode-go" ? "Go：" : "") + help)
        }
        if let help = plan?.staleHelp {
            parts.append("\(plan?.title ?? "套餐")：" + help)
        }
        if !parts.isEmpty { return parts.joined(separator: "\n") }
        return nil
    }

    /// The ring follows the tightest quota across Go and the additional plan.
    public static func ringUsesPlan(row: QuotaRow, plan: QuotaPlan?) -> Bool {
        guard let quota = plan?.quota else { return false }
        return row.tightest.map { quota.percentRemaining <= $0.percentRemaining } ?? true
    }

    /// A hovered ring's line as plain text, for a system tooltip: the source,
    /// then each quota's share left — or the plan the source spends — and, on a
    /// line of its own, why the figures are old. The same words as `HoverLine`.
    public static func hoverText(row: QuotaRow, plan: QuotaPlan?) -> String {
        let quotas = quotas(of: row)
        var parts = quotas.map { "\(Format.quotaLabel($0)) \(Int($0.percentRemaining.rounded()))%" }
        if let plan { parts.append(plan.hover) }
        let figures = parts.isEmpty ? summary(of: row) : parts.joined(separator: " · ")
        var lines = [Theme.source(row.id).name + " · " + figures]
        if let help = hoverStaleHelp(row: row, plan: plan) { lines.append(help) }
        return lines.joined(separator: "\n")
    }

    /// The Other-group ring's line the same way: each plan's tightest share, or the money it holds.
    @MainActor
    public static func otherHoverText(_ model: any QuotaDataSource) -> String {
        let plans = model.otherRows.map { row -> String in
            let name = Theme.source(row.id).name
            if let tight = row.tightest { return "\(name) \(Int(tight.percentRemaining.rounded()))%" }
            if let money = row.balance?.formattedDollarRemaining { return "\(name) \(money)" }
            return "\(name) —"
        }
        let line = (["其他"] + plans).joined(separator: " · ")
        guard model.otherIsStale else { return line }
        return line + "\n" + (staleHelp(staleness: model.otherStaleness, capturedAt: model.otherCapturedAt) ?? "数据过时")
    }

    public static func staleHelp(staleness: QuotaStaleness?, capturedAt: Date?) -> String? {
        if let staleness {
            return "数据过时 · \(Format.dataTime(staleness.lastSuccessAt)) · \(staleness.reason.title)"
        }
        guard let capturedAt, Date().timeIntervalSince(capturedAt) > 6 * 3600 else { return nil }
        return "数据过时 · \(Format.dataTime(capturedAt))"
    }

    /// A source without quotas, in a few words.
    public static func summary(of row: QuotaRow) -> String {
        if !row.available { return "本机未配置" }
        if row.needsSignIn {
            return row.id == "kimi-other" ? "其他 key 无效" : "登录过期 · 用一次 CLI 即恢复"
        }
        if row.error != nil { return "读取失败" }
        if row.quotaUnavailable { return "本机未配置" }
        // A source read for its history alone asks no quota, so it is never
        // still reading: say what it does keep.
        if row.isUsageOnly { return "只记用量 · 今日 " + (row.today.map(Format.tokens) ?? "0") }
        if row.snapshot == nil { return "读取中…" }
        if let balance = row.balance, let money = balance.formattedDollarRemaining { return "余额 \(money)" }
        return "暂无额度接口 · 今日 \(row.today.map(Format.tokens) ?? "0")"
    }

    /// The plan in a word — Max, Pro, or the source's own tier name.
    public static func plan(of row: QuotaRow) -> String {
        switch row.snapshot?.accountTier {
        case .claudeMax: "Max"
        case .claudePro: "Pro"
        case .claudeApi: "API"
        case .custom(let name): name
        // No plan named: today's tokens, or what a source without quotas says.
        case nil: quotas(of: row).isEmpty ? summary(of: row) : "今日 " + (row.today.map(Format.tokens) ?? "0")
        }
    }

    /// Every raw model key that day, largest first.
    public static func everyModel(in hours: [HourlyUsage]) -> [String] {
        var totals: [String: Int] = [:]
        for hour in hours { for (model, tokens) in hour.byModel { totals[model, default: 0] += tokens } }
        return totals.sorted { $0.value > $1.value }.map(\.key)
    }

    public static func modelTotal(_ model: String, in hours: [HourlyUsage]) -> Int {
        hours.reduce(0) { $0 + ($1.byModel[model] ?? 0) }
    }

    /// Legacy top-two grouping for callers using `tokens(of:in:others:)`.
    public static func models(in hours: [HourlyUsage]) -> [String] {
        let ranked = everyModel(in: hours)
        return ranked.count > 2 ? Array(ranked.prefix(2)) + [""] : ranked
    }

    /// `model`'s tokens in `hour`; the unnamed last entry sums every model not listed.
    public static func tokens(of model: String, in hour: HourlyUsage, others models: [String]) -> Int {
        if model.isEmpty, models.count > 2 {
            return hour.byModel.filter { !models.dropLast().contains($0.key) }.values.reduce(0, +)
        }
        return hour.byModel[model] ?? 0
    }

    public static func shade(_ rank: Int) -> Double { [1, 0.55, 0.3][min(rank, 2)] }

    public static func hourLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "昨天 HH:mm"
        return formatter.string(from: date)
    }

    public static func hourRange(_ start: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let day = Calendar.current.isDateInToday(start) ? "今天" : "昨天"
        return "\(day) \(formatter.string(from: start))–\(formatter.string(from: start.addingTimeInterval(3600)))"
    }
}

