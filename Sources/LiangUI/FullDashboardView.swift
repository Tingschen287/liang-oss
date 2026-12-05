import AppKit
import Quotas
import SwiftUI

/// A card an app adds under the rankings, such as Liang's VPS traffic.
public struct BoardSlot: Identifiable {
    public let id: String
    public let content: AnyView

    public init(id: String, content: AnyView) {
        self.id = id
        self.content = content
    }
}

/// The full dashboard: a range's figures, a heatmap per source and the
/// rankings by model, project or source, drawn from the year each row holds.
///
/// It fills whatever room it is given, down to `minimumSize`, so an app can
/// put it in a window of its own or in place of a view. `showsBrandMark`
/// turns the 量 mark in its header off for an app with a mark of its own.
///
/// An app that shows the board in place of its own views passes `onClose`:
/// the header then starts with a back button (Esc does the same), clear of the
/// range tabs, the data time and refresh on the right. `headerHeight` sets the
/// header's own height, flush with the top, so its line meets the app's bars.
public struct FullDashboardView: View {
    let model: any QuotaDataSource
    let slots: [BoardSlot]
    let showsBrandMark: Bool
    let minimumSize: CGSize?
    let onClose: (() -> Void)?
    let headerHeight: CGFloat?
    @AppStorage("full.range") private var range = Dashboard.Range.half
    @State private var dashboardSize: CGSize = .zero
    @State private var windowBox: WindowDayBox?
    @State private var pinBubble = false

    public init(model: any QuotaDataSource, slots: [BoardSlot] = [], showsBrandMark: Bool = true,
                minimumSize: CGSize? = CGSize(width: 1100, height: 720), onClose: (() -> Void)? = nil,
                headerHeight: CGFloat? = nil) {
        self.model = model
        self.slots = slots
        self.showsBrandMark = showsBrandMark
        self.minimumSize = minimumSize
        self.onClose = onClose
        self.headerHeight = headerHeight
    }

    public var body: some View {
        let board = model.wantsYear && model.rows.contains { !$0.year.isEmpty }
            ? Dashboard(rows: model.rows, range: range) : nil
        VStack(spacing: 14) {
            header(board)
                .frame(height: headerHeight)
            if let board {
                SummaryStrip(totals: board.totals)
                HStack(alignment: .top, spacing: 16) {
                    HeatmapCard(board: board, model: model,
                                windowSize: dashboardSize, pinBubble: $pinBubble)
                        .frame(maxWidth: .infinity)
                        .layoutPriority(62)
                    VStack(spacing: 16) {
                        RankingCard(board: board)
                        ForEach(slots) { slot in slot.content }
                    }
                    .frame(width: 430)
                }
                .frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在读取近一年的记录…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 20).padding(.top, headerHeight == nil ? 14 : 0).padding(.bottom, 18)
        .frame(minWidth: minimumSize?.width, minHeight: minimumSize?.height)
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
        .coordinateSpace(name: DashboardSpace.name)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { dashboardSize = $0 }
        .onPreferenceChange(WindowDayBoxKey.self) { box in
            windowBox = box
            // A box that does not scroll must not keep a pin from an older one.
            if box?.reveal.scrolls != true { pinBubble = false }
        }
        .overlay(alignment: .topLeading) { windowBubble }
        .task { await model.showYear() }
    }

    /// A day box the card cannot hold. Drawn here, above both columns, so the
    /// card's clip and the ranking column cannot cover it. The frame stays
    /// inside this dashboard, which is the window's content.
    @ViewBuilder private var windowBubble: some View {
        if let windowBox {
            let reveal = windowBox.reveal
            Group {
                if reveal.scrolls {
                    ScrollView([.horizontal, .vertical]) {
                        DayBubble(date: windowBox.date, name: windowBox.name, day: windowBox.day,
                                  width: reveal.contentSize.width)
                            .frame(width: reveal.contentSize.width, height: reveal.contentSize.height, alignment: .topLeading)
                    }
                    .frame(width: reveal.frame.width, height: reveal.frame.height)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .onHover { pinBubble = $0 }
                } else {
                    DayBubble(date: windowBox.date, name: windowBox.name, day: windowBox.day,
                              width: reveal.contentSize.width)
                        .frame(width: reveal.frame.width, height: reveal.frame.height, alignment: .topLeading)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .offset(x: reveal.frame.minX, y: reveal.frame.minY)
        }
    }

    private func header(_ board: Dashboard?) -> some View {
        HStack(spacing: 12) {
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "chevron.backward").font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(QuietStyle(boxed: true))
                .keyboardShortcut(.cancelAction)
                .help("返回")
                .accessibilityLabel("关闭完整看板")
                .accessibilityIdentifier("board-close")
            }
            if showsBrandMark {
                LiangMark(left: model.tightest?.percentRemaining).frame(width: 30 * LiangMark.aspect, height: 30)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("用量历史").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(subtitle(board)).font(.system(size: 11)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.tail)
            }
            // The title gives way first: the controls on the right never squeeze or overlap.
            .layoutPriority(-1)
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                RangeTabs(range: $range)
                    .accessibilityIdentifier("board-range")
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    HStack(spacing: 3) {
                        if model.anyShownStale {
                            Image(systemName: "clock.badge.exclamationmark")
                                .font(.system(size: 10)).foregroundStyle(Theme.warn)
                        }
                        Text(model.isRefreshing ? "刷新中…" : "数据 " + Format.ago(model.lastRefresh, now: context.date))
                            .font(.system(size: 11)).foregroundStyle(Theme.muted).monospacedDigit()
                            .lineLimit(1)
                    }
                    .fixedSize()
                    .help(model.shownStaleHelp ?? "")
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("board-freshness")
                }
                Button { Task { await model.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13)).frame(width: 30, height: 30)
                }
                .buttonStyle(QuietStyle(boxed: true))
                .help("刷新")
                .accessibilityLabel("刷新")
                .accessibilityIdentifier("board-refresh")
            }
            .fixedSize()
        }
    }

    private func subtitle(_ board: Dashboard?) -> String {
        guard let board, let first = board.first, let last = board.dates.last else { return "全部来源" }
        return FullText.day(first) + " – " + FullText.day(last) + " · 全部来源"
    }
}

/// 3 月 · 半年 · 一年 · 全部, drawn like the panel's tabs.
private struct RangeTabs: View {
    @Binding var range: Dashboard.Range
    @State private var hovered: Dashboard.Range?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Dashboard.Range.allCases, id: \.self) { item in
                let chosen = range == item, lit = hovered == item
                Button { range = item } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: chosen ? .semibold : .regular))
                        .frame(width: 64).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(chosen ? Theme.bg : lit ? Theme.track : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(chosen || lit ? Theme.text : Theme.muted)
                .onHover { inside in
                    if inside { hovered = item } else if hovered == item { hovered = nil }
                }
                .animation(.easeOut(duration: 0.12), value: lit)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
    }
}

/// The range in seven figures, as the panel's day card writes them.
private struct SummaryStrip: View {
    let totals: UsageTotals

    var body: some View {
        let prompt = totals.input + totals.cacheWrite + totals.cacheRead
        let guessed = totals.guessedModels.sorted().map { $0.isEmpty ? "未标明的模型" : $0 }
        HStack(spacing: 0) {
            cell("arrow.up", Format.tokens(totals.input), "输入", first: true)
            cell("arrow.down", Format.tokens(totals.output), "输出")
            cell("sum", Format.tokens(totals.input + totals.output + totals.cacheWrite + totals.cacheRead), "总计")
            cell("tray.and.arrow.down", Format.tokens(totals.cacheWrite), "缓存写")
            cell("tray.and.arrow.up", Format.tokens(totals.cacheRead), "缓存读")
            cell("scope", prompt > 0 ? String(format: "%.0f%%", Double(totals.cacheRead) / Double(prompt) * 100) : "—", "命中率")
            cell("dollarsign", totals.cost.map { (totals.isEstimate ? "≈ " : "") + Format.money($0) } ?? "—",
                 totals.isEstimate ? "按标价估算" : "实际花费", flag: !guessed.isEmpty)
                .help(!totals.isEstimate ? ""
                      : guessed.isEmpty ? "按各家 API 标价估算，并非实际扣费"
                      : "按各家 API 标价估算，并非实际扣费\n" + guessed.joined(separator: "、") + " 还不在价格表里，暂按默认价估算")
        }
        .padding(.vertical, 12).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
    }

    private func cell(_ symbol: String, _ value: String, _ label: String, first: Bool = false, flag: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Theme.muted).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1)
                    if flag {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Theme.warn)
                    }
                }
                Text(label).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            if !first { Rectangle().fill(Theme.border).frame(width: 1).padding(.vertical, 2) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The card's coordinate space. A hovered cell is measured here, and a box
/// the card can hold is drawn in the same space, outside the scrolling grid.
private enum HeatmapSpace {
    static let name = "liang.heatmap.card"
}

/// The dashboard's coordinate space. A box the card cannot hold is drawn in
/// this space, on the dashboard overlay, so nothing inside the card clips it.
private enum DashboardSpace {
    static let name = "liang.dashboard"
}

/// A hovered day: which lane, which day, and the cell's frame in `HeatmapSpace`.
private struct DayTip: Equatable {
    var laneID: String
    var index: Int
    var anchor: CGRect
}

/// Every source's days, one heatmap each. Squares are sized from the
/// "全部" range's (about 12pt): as many heatmaps share a row as fit with
/// squares of 11pt or more, and the squares then grow to fill the row. A
/// heatmap alone in its row puts its title to the left when there is room.
private struct HeatmapCard: View {
    let board: Dashboard
    let model: any QuotaDataSource
    /// The dashboard's size, in `DashboardSpace`. The window clips to this.
    let windowSize: CGSize
    /// True while the pointer is on a scrolling day box. That box accepts
    /// hits, so leaving the cell must not dismiss it out from under the pointer.
    @Binding var pinBubble: Bool
    @State private var width: CGFloat = 0
    @State private var tip: DayTip?
    @State private var naturalSize: CGSize = .zero
    @State private var fittedSize: CGSize = .zero
    @State private var cardSize: CGSize = .zero
    @State private var cardFrame: CGRect = .zero
    @State private var clearEpoch = 0

    private static let spacing: CGFloat = 24
    /// The detail box stays this far inside the card, clear of the stroke.
    private static let bubbleMargin: CGFloat = 8

    var body: some View {
        let plan = Plan(width: width, weeks: HeatGrid.weeks(board.dates))
        let scrolls = tip.flatMap { liveReveal(for: $0)?.scrolls } ?? false
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("每天用了多少").font(.system(size: 13.5, weight: .semibold))
                Text("每格一天 · 颜色越深用得越多（各来源分别分档）").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            // Measured here, not on the scroll view: its width follows the squares.
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: Self.spacing, verticalSpacing: 18) {
                    ForEach(Array(stride(from: 0, to: board.lanes.count, by: plan.columns)), id: \.self) { start in
                        GridRow {
                            ForEach(board.lanes[start..<min(start + plan.columns, board.lanes.count)]) { lane in
                                let row = model.rows.first { $0.id == lane.id }
                                let reading = row.map { SourceRingReading(row: $0, plan: model.displayPlan(for: $0)) }
                                LaneView(lane: lane, dates: board.dates, reading: reading,
                                         cell: plan.cell, side: plan.side) { index, anchor in
                                    guard let index, let anchor else {
                                        guard tip?.laneID == lane.id else { return }
                                        // A scrolling box sits above the cell and takes the hit.
                                        // Wait one beat so entering that box can pin the tip first.
                                        if scrolls {
                                            clearEpoch += 1
                                            let epoch = clearEpoch
                                            let pin = $pinBubble
                                            let laneID = lane.id
                                            Task { @MainActor in
                                                try? await Task.sleep(nanoseconds: 50_000_000)
                                                guard clearEpoch == epoch, !pin.wrappedValue else { return }
                                                if tip?.laneID == laneID { tip = nil }
                                            }
                                        } else {
                                            tip = nil
                                        }
                                        return
                                    }
                                    clearEpoch += 1
                                    let next = DayTip(laneID: lane.id, index: index, anchor: anchor)
                                    if tip != next { tip = next }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .frame(minWidth: 0, maxWidth: .infinity)
            HStack(spacing: 4) {
                Text("少")
                RoundedRectangle(cornerRadius: 3).fill(HeatmapPalette.empty).frame(width: 11, height: 11)
                ForEach(1...HeatmapPalette.shades.count, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(HeatmapPalette.color(sourceID: tip?.laneID ?? "all", level: level))
                        .frame(width: 11, height: 11)
                }
                Text("多")
                Spacer()
                Text("悬停格子看当天的明细")
            }
            .font(.system(size: 10)).foregroundStyle(Theme.muted)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        .coordinateSpace(name: HeatmapSpace.name)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DashboardSpace.name)) } action: { cardFrame = $0 }
        .overlay(alignment: .topLeading) { bubbleLayer }
        .preference(key: WindowDayBoxKey.self, value: windowPreference())
        .onChange(of: pinBubble) { _, held in
            // The pointer left the scrolling box. The cell is not under it anymore.
            if !held, tip.flatMap({ liveReveal(for: $0)?.scrolls }) == true { tip = nil }
        }
        // A box the card holds is already inside. Clip so its shadow cannot paint
        // into the ranking column. A box the card cannot hold is drawn on the
        // dashboard overlay, outside this clip.
        .clipped()
    }

    /// Width of the box at its natural 280pt, capped to the window. A card
    /// narrower than that reflows only when the shorter box still fits the card.
    private func widths() -> (natural: CGFloat, fitted: CGFloat, reflow: Bool) {
        let natural = windowSize.width > 0 ? min(DayBubble.preferredWidth, windowSize.width) : DayBubble.preferredWidth
        let fitted = min(natural, cardSize.width > 0 ? cardSize.width : natural)
        let naturalReady = naturalSize.height > 0 && abs(naturalSize.width - natural) < 2
        let heightFits = naturalReady && naturalSize.height <= cardSize.height
        let reflow = fitted + 0.5 < natural && heightFits
        return (natural, fitted, reflow)
    }

    /// Where this hover's box goes. Nil until the box and both containers have been measured.
    private func liveReveal(for tip: DayTip) -> DayBubbleLayout.Reveal? {
        let width = widths()
        let naturalReady = naturalSize.height > 0 && abs(naturalSize.width - width.natural) < 2
        let fittedReady = !width.reflow || (fittedSize.height > 0 && abs(fittedSize.width - width.fitted) < 2)
        guard naturalReady, fittedReady, cardSize.width > 0, cardSize.height > 0,
              windowSize.width > 0, windowSize.height > 0, cardFrame.width > 0 else { return nil }
        return DayBubbleLayout.reveal(
            anchorInCard: tip.anchor,
            natural: naturalSize,
            fitted: width.reflow ? fittedSize : naturalSize,
            card: cardSize,
            cardOriginInWindow: cardFrame.origin,
            window: windowSize,
            margin: Self.bubbleMargin)
    }

    /// The day's box when the card can hold it. A box the card would clip is not
    /// drawn here: the dashboard overlay draws that one, outside this clip.
    /// The measurer stays here either way, hidden, so the size is known.
    @ViewBuilder private var bubbleLayer: some View {
        if let tip, let lane = board.lanes.first(where: { $0.id == tip.laneID }),
           board.dates.indices.contains(tip.index), lane.days.indices.contains(tip.index) {
            let name = lane.id == "all" ? "全部" : Theme.source(lane.id).name
            let date = board.dates[tip.index]
            let day = lane.days[tip.index]
            let width = widths()
            let reveal = liveReveal(for: tip)
            ZStack(alignment: .topLeading) {
                if width.natural > 0 {
                    DayBubble(date: date, name: name, day: day, width: width.natural)
                        .fixedSize(horizontal: true, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { naturalSize = $0 }
                }
                if width.reflow, width.fitted > 0 {
                    DayBubble(date: date, name: name, day: day, width: width.fitted)
                        .fixedSize(horizontal: true, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { fittedSize = $0 }
                }
                if let reveal, reveal.host == .card {
                    DayBubble(date: date, name: name, day: day, width: reveal.contentSize.width)
                        .frame(width: reveal.frame.width, height: reveal.frame.height, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                        .offset(x: reveal.frame.minX, y: reveal.frame.minY)
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// The box the dashboard overlay draws. Nil when the card can hold it, so
    /// this card's clip is the only box on screen.
    private func windowPreference() -> WindowDayBox? {
        guard let tip, let reveal = liveReveal(for: tip), reveal.host == .window,
              let lane = board.lanes.first(where: { $0.id == tip.laneID }),
              board.dates.indices.contains(tip.index), lane.days.indices.contains(tip.index) else { return nil }
        let name = lane.id == "all" ? "全部" : Theme.source(lane.id).name
        return WindowDayBox(date: board.dates[tip.index], name: name, day: lane.days[tip.index], reveal: reveal)
    }

    /// How many heatmaps share a row, their squares' size, and whether a
    /// lone heatmap's title goes to its left.
    struct Plan {
        var columns = 1
        var cell: CGFloat = 12
        var side = false

        static let smallest: CGFloat = 11
        static let largest: CGFloat = 16
        /// The room a title needs beside its heatmap.
        static let title: CGFloat = 170

        init(width: CGFloat, weeks: Int) {
            guard width > 0, weeks > 0 else { return }
            func cell(_ columns: Int, room: CGFloat) -> CGFloat {
                let lane = (room - HeatmapCard.spacing * CGFloat(columns - 1)) / CGFloat(columns)
                return (lane + HeatGrid.gap) / CGFloat(weeks) - HeatGrid.gap
            }
            columns = (1...8).last { cell($0, room: width) >= Self.smallest } ?? 1
            if columns == 1, HeatGrid.width(weeks: weeks, cell: Self.largest) + Self.title + 16 <= width {
                side = true
                self.cell = min(Self.largest, cell(1, room: width - Self.title - 16))
            } else {
                self.cell = max(5, min(Self.largest, cell(columns, room: width)))
            }
        }
    }
}

/// One heatmap with its name, its range's total and, where it has quotas,
/// the share left — above the squares, or beside them when `side`.
private struct LaneView: View {
    let lane: Dashboard.Lane
    let dates: [Date]
    let reading: SourceRingReading?
    let cell: CGFloat
    let side: Bool
    /// Hovered day, and that cell's frame in `HeatmapSpace`. Nil clears this lane's tip.
    let onHoverAnchor: (Int?, CGRect?) -> Void
    @State private var hovered: Int?

    init(lane: Dashboard.Lane, dates: [Date], reading: SourceRingReading?, cell: CGFloat, side: Bool,
         onHoverAnchor: @escaping (Int?, CGRect?) -> Void) {
        self.lane = lane
        self.dates = dates
        self.reading = reading
        self.cell = cell
        self.side = side
        self.onHoverAnchor = onHoverAnchor
        _hovered = State(initialValue: Debug.hover(lane.id).map { dates.count - 1 - $0 })
    }

    /// Below this width the title takes two lines.
    private static let oneLine: CGFloat = 400

    private var all: Bool { lane.id == "all" }
    private var name: String { all ? "全部" : Theme.source(lane.id).name }

    var body: some View {
        let grid = HeatGrid(levels: lane.levels, dates: dates, sourceID: lane.id, cell: cell, hovered: $hovered,
                            onHoverAnchor: onHoverAnchor)
        Group {
            if side {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            mark
                            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        }
                        Text(Format.tokens(lane.total)).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                        Text(summary).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
                        ring
                    }
                    .padding(.top, 14)
                    .frame(width: HeatmapCard.Plan.title, alignment: .leading)
                    grid
                }
            } else {
                let width = HeatGrid.width(weeks: HeatGrid.weeks(dates), cell: cell)
                VStack(alignment: .leading, spacing: 6) {
                    if width < Self.oneLine {
                        // Narrow: the name and ring above, the figures below.
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                mark
                                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 4)
                                ring
                            }
                            .frame(height: 20)
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Format.tokens(lane.total)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                Text(summary).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                        }
                    } else {
                        HStack(spacing: 8) {
                            mark
                            Text(name).font(.system(size: 13, weight: .semibold))
                            Text(Format.tokens(lane.total)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                            Text(summary).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                            Spacer(minLength: 4)
                            ring
                        }
                        .frame(height: 22)
                    }
                    grid
                }
                .frame(width: width)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var mark: some View {
        if all {
            LiangMark(left: nil, ink: Theme.accent).frame(width: 16 * LiangMark.aspect, height: 16)
        } else {
            SourceLogo(id: lane.id, size: 16)
        }
    }

    @ViewBuilder private var ring: some View {
        if let reading, let value = reading.value {
            let left = reading.quota?.percentRemaining
            let tone = left.map { Theme.tone(left: $0) } ?? Theme.muted
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Theme.track, lineWidth: 2.5)
                    if let left {
                        Circle().trim(from: 0, to: max(0.02, min(1, left / 100)))
                            .stroke(tone, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
                .frame(width: 15, height: 15)
                Text(value).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(tone)
                if reading.stale {
                    Image(systemName: "clock.badge.exclamationmark").font(.system(size: 10)).foregroundStyle(Theme.warn)
                }
            }
            .opacity(reading.stale ? 0.6 : 1)
            .help(reading.help ?? reading.quota.map { "额度剩余（\(Format.quotaLabel($0))）" } ?? "")
            .accessibilityElement(children: .combine)
        }
    }

    private var summary: String {
        var parts = ["\(lane.activeDays) 天在用"]
        if lane.id != "all" {
            parts.append(lane.cost.map { (lane.estimated ? "≈ " : "") + Format.money($0) } ?? "无标价")
        } else if let cost = lane.cost {
            parts.append((lane.estimated ? "≈ " : "") + Format.money(cost))
        }
        return parts.joined(separator: " · ")
    }
}

/// The original per-source heatmap colors and opacity steps. The legend uses
/// this same mapping, following the hovered lane and defaulting to "all".
enum HeatmapPalette {
    static let shades: [Double] = [0.28, 0.52, 0.76, 1]
    static let empty = Theme.Swatch(light: 0xEBE7DE, dark: 0x2F2C28).color

    static func color(sourceID: String, level: Int) -> Color {
        let step = min(max(level, 0), shades.count)
        guard step > 0 else { return empty }
        let base = sourceID == "all" ? Color(hex: 0xC96A4A) : Theme.source(sourceID).color
        return base.opacity(shades[step - 1])
    }
}

/// Weeks as columns, Monday on top; month names above the week a month
/// starts in. A hovered day reports its cell so the card can show the box.
private struct HeatGrid: View {
    let levels: [Int]
    let dates: [Date]
    let sourceID: String
    let cell: CGFloat
    @Binding var hovered: Int?
    let onHoverAnchor: (Int?, CGRect?) -> Void
    @State private var gridFrame: CGRect = .zero

    static let gap: CGFloat = 3
    private static let label: CGFloat = 14

    /// The cell's frame in the same coordinates as `grid` (the grid view's frame).
    static func cellFrame(index: Int, cell: CGFloat, dates: [Date], grid: CGRect) -> CGRect? {
        guard index >= 0, index < dates.count, grid.width > 0, cell > 0 else { return nil }
        let slot = leading(dates) + index
        let pitch = cell + gap
        return CGRect(x: grid.minX + CGFloat(slot / 7) * pitch,
                      y: grid.minY + label + CGFloat(slot % 7) * pitch,
                      width: cell, height: cell)
    }

    /// Columns for `dates`, the first starting on the Monday before them.
    static func weeks(_ dates: [Date]) -> Int { (leading(dates) + dates.count + 6) / 7 }

    static func width(weeks: Int, cell: CGFloat) -> CGFloat { CGFloat(weeks) * (cell + gap) - gap }

    /// Empty slots before the first date, so each column starts on a Monday.
    static func leading(_ dates: [Date]) -> Int {
        guard let first = dates.first else { return 0 }
        return (Dashboard.calendar.component(.weekday, from: first) + 5) % 7
    }

    var body: some View {
        let lead = Self.leading(dates)
        let pitch = cell + Self.gap
        let size = CGSize(width: Self.width(weeks: Self.weeks(dates), cell: cell), height: Self.label + 7 * cell + 6 * Self.gap)
        Canvas { context, _ in
            for (index, level) in levels.enumerated() {
                let slot = lead + index
                let rect = CGRect(x: CGFloat(slot / 7) * pitch, y: Self.label + CGFloat(slot % 7) * pitch, width: cell, height: cell)
                let shape = Path(roundedRect: rect, cornerRadius: min(3, cell / 4))
                let step = min(max(level, 0), HeatmapPalette.shades.count)
                context.fill(shape, with: .color(HeatmapPalette.color(sourceID: sourceID, level: step)))
                if hovered == index {
                    context.stroke(shape, with: .color(step >= HeatmapPalette.shades.count - 1 ? Theme.bg : Theme.text), lineWidth: 1.2)
                }
            }
            for (week, month) in months(lead: lead) {
                context.draw(Text(month).font(.system(size: 10)).foregroundColor(Theme.muted),
                             at: CGPoint(x: CGFloat(week) * pitch, y: 0), anchor: .topLeading)
            }
        }
        .frame(width: size.width, height: size.height)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let week = Int(point.x / pitch), weekday = Int((point.y - Self.label) / pitch)
                let index = week * 7 + weekday - lead
                let next = point.y >= Self.label && weekday < 7 && index >= 0 && index < levels.count ? index : nil
                hovered = next
                report(next, in: gridFrame)
            case .ended:
                hovered = nil
                report(nil, in: gridFrame)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HeatmapSpace.name)) } action: { rect in
            gridFrame = rect
            // A lane that is not hovered must not publish: nil here would race a
            // neighbor that just took the hover.
            guard hovered != nil else { return }
            report(hovered, in: rect)
        }
        .onDisappear { onHoverAnchor(nil, nil) }
        .accessibilityLabel("每天的用量热力图，共 \(levels.filter { $0 > 0 }.count) 天有用量")
    }

    /// Tells the card which cell is hovered. A lane that is not hovered says nothing,
    /// so it cannot clear another lane's tip.
    private func report(_ index: Int?, in grid: CGRect) {
        guard let index, let rect = Self.cellFrame(index: index, cell: cell, dates: dates, grid: grid) else {
            if index == nil { onHoverAnchor(nil, nil) }
            return
        }
        onHoverAnchor(index, rect)
    }

    private func months(lead: Int) -> [(Int, String)] {
        var out: [(Int, String)] = []
        for (index, date) in dates.enumerated() where Dashboard.calendar.component(.day, from: date) == 1 {
            let week = (lead + index) / 7
            // A month needs three columns of room before the next label.
            if let last = out.last, week - last.0 < 3 { continue }
            out.append((week, "\(Dashboard.calendar.component(.month, from: date))月"))
        }
        return out
    }
}

/// Where the day's detail box sits so the whole box stays inside the container.
///
/// `anchor` is the hovered cell. `size` is the box. `container` is the visible
/// area, origin at zero, same coordinates as `anchor`. The box opens to the
/// right of the cell and downward from the cell's top. A right edge that cannot
/// hold it opens the box to the left; a bottom edge that cannot hold it opens
/// the box upward. A box that still crosses the left or the top shifts inward.
///
/// `origin` only picks a point. It does not shrink the box: a box larger than
/// the container is pinned to the origin and still sticks out. `bubbleOrigin`
/// is what the card draws when the box fits. It keeps an 8pt margin when that
/// fits, shrinks the margin when it does not, shrinks the box down to the
/// container, then clamps the final rectangle so all four edges lie inside.
///
/// `reveal` is what the dashboard follows. A box the card can show whole stays
/// on the card. A box the card would squash moves to the window, still whole.
/// Only a box the window itself cannot hold is scrolled, and then every detail
/// can be scrolled into view.
enum DayBubbleLayout {
    /// The lines a day box shows, top to bottom. Bands of these fill the box.
    static let details = ["来源", "费用", "输入", "输出", "总计", "缓存写", "缓存读", "命中率", "主要模型", "会话"]

    /// Where the day box is drawn, and whether its text is clipped.
    struct Reveal: Equatable {
        enum Host: Equatable {
            /// Inside the card. The card clips its own shadow, not this box.
            case card
            /// On the dashboard overlay, above the card and the ranking column.
            case window
        }

        var host: Host
        /// The box's frame in the host's coordinates. For `.window` this is the
        /// dashboard, origin at the dashboard's top left.
        var frame: CGRect
        /// The laid-out text. Details occupy this rectangle. When it matches
        /// `frame.size`, nothing is clipped.
        var contentSize: CGSize
        /// The window is smaller than the text, so the frame is a viewport.
        /// The pointer must be able to scroll it.
        var scrolls: Bool

        /// True when `band` (in content coordinates) is on screen, or a scroll
        /// offset inside the content puts its top-left in the viewport.
        func shows(_ band: CGRect) -> Bool {
            let slack = CGFloat(0.5)
            guard band.width >= 0, band.height >= 0, frame.width > 0, frame.height > 0,
                  band.minX >= -slack, band.minY >= -slack,
                  band.maxX <= contentSize.width + slack, band.maxY <= contentSize.height + slack else { return false }
            if !scrolls {
                return frame.width + slack >= contentSize.width && frame.height + slack >= contentSize.height
            }
            let maxY = max(0, contentSize.height - frame.height)
            let maxX = max(0, contentSize.width - frame.width)
            let offsetY = min(max(0, band.minY), maxY)
            let offsetX = min(max(0, band.minX), maxX)
            let visible = CGRect(x: offsetX, y: offsetY, width: frame.width, height: frame.height)
            return visible.contains(CGPoint(x: band.minX, y: band.minY))
        }
    }

    /// One band per detail, stacked so together they are the whole box.
    static func detailBands(in content: CGSize) -> [(String, CGRect)] {
        let count = CGFloat(details.count)
        guard content.width > 0, content.height > 0, count > 0 else { return [] }
        let height = content.height / count
        return details.enumerated().map { index, name in
            (name, CGRect(x: 0, y: CGFloat(index) * height, width: content.width, height: height))
        }
    }

    static func origin(anchor: CGRect, size: CGSize, container: CGSize, gap: CGFloat = 8) -> CGPoint {
        let width = container.width
        let height = container.height

        var x = anchor.maxX + gap
        if x + size.width > width {
            x = anchor.minX - gap - size.width
        }
        if x < 0 { x = 0 }
        if x + size.width > width { x = max(0, width - size.width) }

        var y = anchor.minY
        if y + size.height > height {
            y = anchor.maxY - size.height
        }
        if y < 0 { y = 0 }
        if y + size.height > height { y = max(0, height - size.height) }

        return CGPoint(x: x, y: y)
    }

    /// The width the box lays out at. Never wider than the card, so the text
    /// wraps or truncates instead of drawing into the next column.
    static func offeredWidth(preferred: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let limit = max(0, containerWidth)
        guard limit > 0 else { return 0 }
        return min(max(0, preferred), limit)
    }

    /// Final frame of the detail box, in the same coordinates as `anchor` and
    /// `container`. All four edges lie inside `container`.
    static func bubbleOrigin(anchor: CGRect, bubble: CGSize, container: CGSize, margin: CGFloat = 8, gap: CGFloat = 8) -> CGRect {
        let boundsW = max(0, container.width)
        let boundsH = max(0, container.height)
        let fitted = CGSize(width: min(max(0, bubble.width), boundsW),
                            height: min(max(0, bubble.height), boundsH))
        let insetX = sideInset(margin, span: fitted.width, limit: boundsW)
        let insetY = sideInset(margin, span: fitted.height, limit: boundsH)
        let safe = CGSize(width: boundsW - insetX * 2, height: boundsH - insetY * 2)
        let raw = origin(anchor: anchor.offsetBy(dx: -insetX, dy: -insetY), size: fitted, container: safe, gap: gap)
        let x = clamp(raw.x + insetX, low: 0, high: boundsW - fitted.width)
        let y = clamp(raw.y + insetY, low: 0, high: boundsH - fitted.height)
        return CGRect(x: x, y: y, width: fitted.width, height: fitted.height)
    }

    /// Margin on one side. Both sides need `2 * margin` of slack. Less slack
    /// shrinks the margin; no slack drops it to zero.
    private static func sideInset(_ margin: CGFloat, span: CGFloat, limit: CGFloat) -> CGFloat {
        let room = limit - span
        guard room > 0, margin > 0 else { return 0 }
        return min(margin, room / 2)
    }

    private static func clamp(_ value: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
        min(max(value, low), max(low, high))
    }

    /// The box the dashboard draws for this hover.
    ///
    /// `natural` is the box at its preferred width. `fitted` is that box reflowed
    /// to the card's width. The card keeps the box when the whole text fits there,
    /// including a width-only reflow. Otherwise the natural box moves to the window.
    /// `cardOriginInWindow` converts the cell into window coordinates.
    static func reveal(anchorInCard: CGRect, natural: CGSize, fitted: CGSize, card: CGSize,
                       cardOriginInWindow: CGPoint, window: CGSize, margin: CGFloat = 8, gap: CGFloat = 8) -> Reveal {
        if contains(natural, in: card) {
            return onCard(anchorInCard, size: natural, card: card, margin: margin, gap: gap)
        }
        // Narrow card, but tall enough: keep today's reflow. The text wraps
        // instead of covering the ranking column.
        if natural.height <= card.height, contains(fitted, in: card) {
            return onCard(anchorInCard, size: fitted, card: card, margin: margin, gap: gap)
        }
        let anchor = anchorInCard.offsetBy(dx: cardOriginInWindow.x, dy: cardOriginInWindow.y)
        let placed = bubbleOrigin(anchor: anchor, bubble: natural, container: window, margin: margin, gap: gap)
        let whole = placed.width + 0.5 >= natural.width && placed.height + 0.5 >= natural.height
        return Reveal(host: .window, frame: placed, contentSize: natural, scrolls: !whole)
    }

    private static func onCard(_ anchor: CGRect, size: CGSize, card: CGSize, margin: CGFloat, gap: CGFloat) -> Reveal {
        let placed = bubbleOrigin(anchor: anchor, bubble: size, container: card, margin: margin, gap: gap)
        return Reveal(host: .card, frame: placed, contentSize: size, scrolls: false)
    }

    /// Both edges of `size` sit inside `container`, so `bubbleOrigin` will not squash it.
    private static func contains(_ size: CGSize, in container: CGSize) -> Bool {
        container.width > 0 && container.height > 0 && size.width >= 0 && size.height >= 0
            && size.width <= container.width && size.height <= container.height
    }
}

/// A day box the card cannot hold. The dashboard draws it on its own overlay.
private struct WindowDayBox: Equatable {
    var date: Date
    var name: String
    var day: DailyUsageStat?
    var reveal: DayBubbleLayout.Reveal
}

private struct WindowDayBoxKey: PreferenceKey {
    static var defaultValue: WindowDayBox? { nil }
    static func reduce(value: inout WindowDayBox?, nextValue: () -> WindowDayBox?) {
        value = nextValue() ?? value
    }
}

/// One day of one heatmap, laid out like the panel's day card: the cost by
/// the date, six figures in two rows, then the sessions and the model used most.
private struct DayBubble: View {
    /// The width the box wants when the card has room for it.
    static let preferredWidth: CGFloat = 280

    let date: Date
    let name: String
    let day: DailyUsageStat?
    /// Layout width. The card passes a width no greater than itself, so a
    /// narrow column wraps and truncates instead of spilling sideways.
    var width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(FullText.weekday(date)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(name).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 4)
                if let day, day.totalCost > 0 {
                    Text((day.estimatedModels.isEmpty ? "" : "≈ ") + Format.money(day.totalCost))
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1)
                }
            }
            if let day, Dashboard.increment(day) > 0 || day.cacheReadTokens > 0 {
                let prompt = day.inputTokens + day.cacheCreationTokens + day.cacheReadTokens
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Stat(symbol: "arrow.up", label: "输入", value: Format.tokens(day.inputTokens))
                        Stat(symbol: "arrow.down", label: "输出", value: Format.tokens(day.outputTokens))
                        Stat(symbol: "sum", label: "总计", value: Format.tokens(prompt + day.outputTokens))
                    }
                    GridRow {
                        Stat(symbol: "tray.and.arrow.down", label: "缓存写", value: Format.tokens(day.cacheCreationTokens))
                        Stat(symbol: "tray.and.arrow.up", label: "缓存读", value: Format.tokens(day.cacheReadTokens))
                        Stat(symbol: "scope", label: "命中率",
                             value: prompt > 0 ? String(format: "%.0f%%", Double(day.cacheReadTokens) / Double(prompt) * 100) : "—")
                    }
                }
                let top = day.lines.max { Dashboard.increment($0.spend) < Dashboard.increment($1.spend) }
                if day.sessionCount > 0 || top.map({ !$0.model.isEmpty }) == true {
                    Rectangle().fill(Theme.border).frame(height: 1)
                    HStack(spacing: 5) {
                        if let top, !top.model.isEmpty {
                            ModelLogo(model: top.model, size: 12)
                            Text("主要是 " + top.model).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        if day.sessionCount > 0 { Text("\(day.sessionCount) 个会话").monospacedDigit().lineLimit(1) }
                    }
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            } else {
                Text(date > Date() ? "还没到" : "没有用量").font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: width, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
    }
}

/// The range ranked by model, by project or by source.
private struct RankingCard: View {
    let board: Dashboard
    @AppStorage("full.rank") private var by = "model"
    @State private var hovered: String?
    @State private var headerHeight: CGFloat = 0
    @State private var columnsHeight: CGFloat = 0
    @State private var noteHeight: CGFloat = 0

    /// Room left for the rows. A max height does not stop this scroll view: it
    /// keeps its content height and paints the last row through the note. Only
    /// an exact height does, so the note — a sibling under the list — stays clear.
    private func listHeight(in card: CGFloat) -> CGFloat {
        // Fallbacks cover the first pass, before each piece has been measured.
        // Vertical padding is 14 + 14. Three 10pt gaps separate title, labels, list and note.
        let header = headerHeight > 0 ? headerHeight : 32
        let columns = columnsHeight > 0 ? columnsHeight : 14
        let note = noteHeight > 0 ? noteHeight : 32
        return max(0, card - 28 - header - columns - note - 30)
    }

    var body: some View {
        let entries = by == "project" ? board.projects : by == "source" ? board.sources : board.models
        let top = entries.first { $0.id != "\u{0}rest" }?.tokens ?? 1
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("排行").font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach([("model", "模型"), ("project", "项目"), ("source", "来源")], id: \.0) { key, title in
                            let chosen = by == key, lit = hovered == key
                            Button { by = key } label: {
                                Text(title).font(.system(size: 12, weight: chosen ? .semibold : .regular))
                                    .frame(width: 56).padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 7).fill(chosen ? Theme.panel : lit ? Theme.hover : .clear))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(chosen || lit ? Theme.text : Theme.muted)
                            .onHover { inside in
                                if inside { hovered = key } else if hovered == key { hovered = nil }
                            }
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.bg))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                HStack {
                    Text(by == "project" ? "项目（工作目录）" : by == "source" ? "来源" : "模型")
                    Spacer()
                    Text("用量").frame(width: 64, alignment: .trailing)
                    Text("费用").frame(width: 64, alignment: .trailing)
                }
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { columnsHeight = $0 }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(entries) { entry in
                            EntryRow(entry: entry, share: Double(entry.tokens) / Double(max(1, top)), by: by)
                        }
                    }
                    .padding(.bottom, 2)
                }
                .scrollIndicators(.never)
                .frame(height: listHeight(in: proxy.size.height))
                .clipped()
                Text(note).font(.system(size: 11)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noteHeight = $0 }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var note: String {
        let unpriced = board.sources.filter { $0.cost == nil }.map(\.name)
        var parts = board.totals.isEstimate ? ["费用按 API 标价估算，并非实际扣费"] : []
        if by == "project", board.unnamed > 0 {
            parts.insert("另有 \(Format.tokens(board.unnamed)) 没有记录工作目录，不计入", at: 0)
        } else if !unpriced.isEmpty {
            parts.append(unpriced.joined(separator: "、") + " 没有标价，显示为 —")
        }
        return parts.isEmpty ? "" : parts.joined(separator: "；") + "。"
    }
}

private struct EntryRow: View {
    let entry: Dashboard.Entry
    let share: Double
    /// "model", "project" or "source".
    let by: String

    private var project: Bool { by == "project" }

    private var barColor: Color {
        RankingPalette.color(by: by, id: entry.id, source: entry.source)
    }

    var body: some View {
        let color = barColor
        HStack(spacing: 10) {
            Group {
                if by == "model", entry.id != "\u{0}rest" {
                    ModelLogo(model: entry.id, source: entry.source, size: 16)
                } else if let source = entry.source {
                    SourceLogo(id: source, size: 16)
                } else {
                    Image(systemName: project ? "folder" : "ellipsis").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(entry.name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                    if entry.guessed {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(Theme.warn)
                            .help(entry.name + " 还不在价格表里，费用暂按默认价估算")
                    }
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(RankingPalette.track)
                        Capsule().fill(color).frame(width: max(3, proxy.size.width * min(1, share)))
                    }
                }
                .frame(height: 4)
            }
            Text(Format.tokens(entry.tokens)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                .frame(width: 64, alignment: .trailing)
            Text(entry.cost.map { (entry.estimated ? "≈ " : "") + Format.money($0) } ?? "—").font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(Theme.muted)
                .frame(width: 64, alignment: .trailing)
        }
        .frame(minHeight: 36)
        .help(entry.name)
        .accessibilityElement(children: .combine)
    }
}

/// Restore the original model, source and project ranking colors.
enum RankingPalette {
    static let track = Theme.Swatch(light: 0xE7E3DA, dark: 0x37332D).color

    @MainActor static func color(by: String, id: String, source: String?) -> Color {
        if by == "model", id != "\u{0}rest" { return ModelColors.color(for: id) }
        return source.map { Theme.source($0).color }
            ?? (by == "project" ? Color(hex: 0xC96A4A) : Theme.Swatch(light: 0x6B6A64, dark: 0xA3A097).color)
    }
}

public enum FullText {
    /// The calendar the board's weeks use: Monday first.
    public static var calendar: Calendar { Dashboard.calendar }

    public static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }

    public static func weekday(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d EEE"
        return formatter.string(from: date)
    }
}

/// `LIANG_HOVER=<lane id>:<days back>` starts with that day hovered, for
/// checking a bubble in `LIANG_RENDER_FULL`'s picture.
public enum Debug {
    public static func hover(_ id: String) -> Int? {
        guard let value = ProcessInfo.processInfo.environment["LIANG_HOVER"] else { return nil }
        let parts = value.split(separator: ":")
        guard parts.count == 2, parts[0] == id else { return nil }
        return Int(parts[1])
    }
}
