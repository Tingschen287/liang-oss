import AppKit
import Foundation
import Quotas
import SwiftUI
import Testing
@testable import LiangUI

@MainActor
private final class SevenRingFixture: QuotaDataSource {
    var rows: [QuotaRow]
    var shownPersonal: [QuotaRow] { Array(rows.dropLast()) }
    var otherRows: [QuotaRow] { Array(rows.suffix(1)) }
    var otherTightest: UsageQuota? { otherRows.first?.tightest }
    let showsOther = true
    let lastRefresh: Date? = nil
    let isRefreshing = false
    let wantsYear = false

    init() {
        let now = Date()
        let quotas: [(String, Double)] = [
            ("claude", 38), ("codex", 64), ("grok", 55), ("kimi", 14),
            ("antigravity", 9), ("opencode-go", 96), ("zai", 23),
        ]
        rows = quotas.map { id, remaining in
            var row = QuotaRow(id: id)
            row.available = true
            row.snapshot = UsageSnapshot(providerId: id, quotas: [
                UsageQuota(percentRemaining: remaining, quotaType: .weekly, providerId: id),
            ], capturedAt: now.addingTimeInterval(id == "kimi" ? -8 * 3600 : -60))
            return row
        }
    }

    func refresh() async {}
    func showYear() async {}
}

@MainActor
struct QuotaRowTests {
    @Test func tightestSkipsBalances() {
        var row = QuotaRow(id: "x")
        row.snapshot = UsageSnapshot(providerId: "x", quotas: [
            UsageQuota(percentRemaining: 70, quotaType: .session, providerId: "x"),
            UsageQuota(percentRemaining: 20, quotaType: .weekly, providerId: "x"),
            UsageQuota(percentRemaining: 100, quotaType: .timeLimit("余额"), providerId: "x", dollarRemaining: 5, currency: "CNY"),
        ], capturedAt: Date())
        #expect(row.tightest?.percentRemaining == 20)
        #expect(row.balance?.isBalance == true)
        #expect(!row.isStale)
    }

    @Test func oldSnapshotIsStale() {
        var row = QuotaRow(id: "x")
        row.snapshot = UsageSnapshot(providerId: "x", quotas: [], capturedAt: Date().addingTimeInterval(-7 * 3600))
        #expect(row.isStale)
    }

    @Test func failedRefreshMakesEvenARecentSnapshotStaleAndExplainsWhy() {
        let at = Date()
        var row = QuotaRow(id: "x")
        row.snapshot = UsageSnapshot(providerId: "x", quotas: [], capturedAt: at)
        row.staleness = QuotaStaleness(reason: .timeout, lastSuccessAt: at)
        #expect(row.isStale)
        #expect(QuotaText.staleHelp(of: row)?.contains("数据过时") == true)
        #expect(QuotaText.staleHelp(of: row)?.contains("请求超时") == true)
    }

    @Test func otherStalenessFollowsThePlanTheRingDraws() {
        let model = SyntheticQuotaModel()
        var rows = model.rows
        // zai is the Other group's tightest plan (23% left); make its figures stale.
        let index = rows.firstIndex { $0.id == "zai" }!
        rows[index].staleness = QuotaStaleness(reason: .timeout, lastSuccessAt: Date().addingTimeInterval(-1800))
        model.rows = rows
        #expect(model.otherTightest?.providerId == "zai")
        #expect(model.otherIsStale)
        #expect(model.otherStaleness?.reason == .timeout)
        #expect(model.anyShownStale)
        #expect(model.shownStaleHelp?.contains("其他") == true)
        // A fresh Other group again: nothing shown is stale.
        rows[index].staleness = nil
        model.rows = rows
        #expect(!model.otherIsStale)
        #expect(!model.anyShownStale)
        #expect(model.shownStaleHelp == nil)
    }

    @Test func anyShownStaleCountsPersonalSourcesToo() {
        let model = SevenRingFixture()
        var rows = model.rows
        let index = rows.firstIndex { $0.id == "claude" }!
        rows[index].staleness = QuotaStaleness(reason: .network, lastSuccessAt: Date())
        model.rows = rows
        #expect(model.anyShownStale)
        #expect(model.shownStaleHelp?.contains("Claude") == true)
        // Kimi is stale by design: the synthetic summary is never fully fresh.
        #expect(model.shownStaleHelp?.contains("Kimi") == true)
    }

    @Test func summaryWaterLevelStalenessCountsTheRowThatDecidesIt() {
        let model = SyntheticQuotaModel()
        var rows = model.rows
        // A plan in the Other group becomes the tightest quota of all and then goes
        // stale — with every other row fresh, the summary water level is
        // old and says so.
        let index = rows.firstIndex { $0.id == "deepseek" }!
        let old = rows[index].snapshot!
        let tight = [UsageQuota(percentRemaining: 5, quotaType: .weekly, providerId: old.providerId,
                                resetsAt: Date().addingTimeInterval(3600))]
        rows[index].snapshot = UsageSnapshot(providerId: old.providerId, quotas: tight,
                                             capturedAt: old.capturedAt, accountTier: old.accountTier)
        rows[index].staleness = QuotaStaleness(reason: .timeout, lastSuccessAt: Date().addingTimeInterval(-1800))
        model.rows = rows
        #expect(model.tightestRow?.id == "deepseek")
        #expect(model.tightest?.percentRemaining == 5)
        #expect(model.anyShownStale)
        #expect(model.shownStaleHelp?.contains("DeepSeek") == true)
        // Fresh again: neither the level nor the hover says anything.
        rows[index].staleness = nil
        rows[index].snapshot = UsageSnapshot(providerId: old.providerId, quotas: tight,
                                             capturedAt: Date().addingTimeInterval(-60), accountTier: old.accountTier)
        model.rows = rows
        #expect(!model.anyShownStale)
        #expect(model.shownStaleHelp == nil)
    }

    @Test(arguments: [0, 1, 2, 3, 4])
    func hourChartKeepsEveryModelAndItsOwnTokens(missingRank: Int) {
        let missingTokens = [350, 250, 150, 75, 25][missingRank]
        let records = [("a", 150), ("a", 100), (" a ", 50), ("b", 200), ("unlisted-model-v9", 100), ("d", 50),
                       ("", missingTokens - 5), (" \t\n", 5), ("zero-only", 0)]
        let start = Date()
        var next = HourlyUsage(start: start.addingTimeInterval(3_600))
        next.add(model: "b", input: 10, output: 20, cacheWrite: 10, cacheRead: 999, cost: nil)
        let empty = HourlyUsage(start: start.addingTimeInterval(7_200))
        var ids = ["a", "b", "unlisted-model-v9", "d"]
        ids.insert("", at: missingRank)
        var counts = [300, 200, 100, 50]
        counts.insert(missingTokens, at: missingRank)

        for ordered in [records, Array(records.reversed())] {
            var hour = HourlyUsage(start: start)
            for (name, tokens) in ordered {
                hour.add(model: name, input: tokens, output: 0, cacheWrite: 0, cacheRead: 0, cost: nil)
            }
            let chart = HourChartData(hours: [hour, next, empty])
            #expect(chart.segments.map { $0.map(\.id) } == [ids, ["b"], []])
            #expect(chart.segments.map { $0.map(\.tokens) } == [counts, [40], []])
            #expect(chart.segments.map { $0.reduce(0) { $0 + $1.tokens } } == [hour.total, next.total, 0])
            #expect(chart.legend.map(\.id) == ids)
            #expect(chart.legend.map(\.name) == ids.map { $0.isEmpty ? "未标明的模型" : $0 })
            #expect(chart.legend.map(\.tokens) == zip(ids, counts).map { $0 == "b" ? $1 + 40 : $1 })
        }
    }

    @Test func hourChartOrdersTiesAndOmitsZeroUsage() {
        var hour = HourlyUsage(start: Date())
        for model in ["b", "", "a"] {
            hour.add(model: model, input: 50, output: 0, cacheWrite: 0, cacheRead: 0, cost: nil)
        }
        #expect(HourChartData(hours: [hour]).legend.map(\.id) == ["", "a", "b"])
        var zero = HourlyUsage(start: hour.start)
        zero.add(model: "cache-only", input: 0, output: 0, cacheWrite: 0, cacheRead: 10, cost: nil)
        #expect(HourChartData(hours: [zero]).legend.isEmpty)
        #expect(HourChartData(hours: [zero]).segments == [[]])
        #expect(HourChartData(hours: []).segments.isEmpty)
    }

    @Test func hourBarHeightFollowsTotalRegardlessOfModelCount() {
        let chart = hourChart([
            ["a": 1_000_000], ["a": 130_000],
            ["a": 20_000, "b": 20_000, "c": 20_000, "d": 20_000], ["a": 80_000],
        ])
        let bars = (0..<4).map { chart.barLayout(at: $0, chartHeight: 96) }
        for (bar, expected) in zip(bars, [96.0, 12.48, 7.68, 7.68]) {
            let stack = bar.segmentHeights.reduce(0, +) + CGFloat(bar.segmentHeights.count - 1) * bar.gap
            #expect(abs(bar.height - expected) < 1e-9)
            #expect(abs(stack - bar.height) < 1e-9)
        }
        #expect(bars[1].height > bars[2].height)
        #expect(bars[2].height == bars[3].height)
        #expect(bars[2].segmentHeights.count == 4)
    }

    @Test func hourBarFitsDenseQuietAndPeakStacksAndLeavesZeroEmpty() {
        let models = (0..<128).map { "model-\($0)" }
        let quiet = Dictionary(uniqueKeysWithValues: models.map { ($0, 1) })
        let peak = Dictionary(uniqueKeysWithValues: models.map { ($0, 8_192) })
        let chart = hourChart([quiet, peak, ["zero": 0]])
        for (index, expected) in [96.0 / 8_192, 96.0].enumerated() {
            let bar = chart.barLayout(at: index, chartHeight: 96)
            let stack = bar.segmentHeights.reduce(0, +) + CGFloat(models.count - 1) * bar.gap
            #expect(abs(bar.height - expected) < 1e-9)
            #expect(abs(stack - bar.height) < 1e-9)
            #expect(bar.segmentHeights.count == models.count)
            #expect(bar.segmentHeights.allSatisfy { $0 > 0 })
        }
        let empty = chart.barLayout(at: 2, chartHeight: 96)
        #expect(empty.height == 0 && empty.gap == 0 && empty.segmentHeights.isEmpty)
        #expect(hourChart([[:]]).barLayout(at: 0, chartHeight: 96).height == 0)
    }

    private func hourChart(_ breakdowns: [[String: Int]]) -> HourChartData {
        let start = Date()
        return HourChartData(hours: breakdowns.enumerated().map { index, breakdown in
            var hour = HourlyUsage(start: start.addingTimeInterval(Double(index) * 3_600))
            for (model, tokens) in breakdown {
                hour.add(model: model, input: tokens, output: 0, cacheWrite: 0, cacheRead: 0, cost: nil)
            }
            return hour
        })
    }

    @Test func syntheticRowsAreStableAndNeedNothingElse() {
        let one = SyntheticRows.make(), two = SyntheticRows.make()
        #expect(one.map(\.id) == two.map(\.id))
        #expect(one.map { $0.year.count } == two.map { $0.year.count })
        #expect(one.contains { $0.id == "claude" && $0.tightest != nil })
    }

    @Test func dashboardTotalsMatchRows() {
        let rows = SyntheticRows.make()
        let board = Dashboard(rows: rows, range: .year)
        let fromRows = rows.flatMap(\.year).filter { $0.date >= board.dates.first! }.reduce(0) { $0 + Dashboard.increment($1) }
        #expect(board.lanes.first?.id == "all")
        #expect(board.lanes.first?.total == fromRows)
        #expect(board.dates.count == 365)
    }
}

@MainActor
struct LayoutTests {
    private func fit<V: View>(_ view: V) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 1200)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test func ringsStandAloneInAColumn() {
        let model = SevenRingFixture()
        let state = SyntheticRingState()
        let size = fit(QuotaRingStack(model: model, state: state, actions: SyntheticRingActions(state: state)))
        // Six sources and the Other group, one slot each, with no head and no padding for a frame.
        #expect(size.height == QuotaRingMetrics.row * 7)
    }

    @Test func ringsLieInARowWhenNotVertical() {
        let model = SevenRingFixture()
        let state = SyntheticRingState(vertical: false)
        let size = fit(QuotaRingStack(model: model, state: state, actions: SyntheticRingActions(state: state)))
        #expect(size.width == QuotaRingMetrics.row * 7)
    }

    @Test func defaultRingsIncludeTheKimiLogo() throws {
        let model = SyntheticQuotaModel()
        let state = SyntheticRingState(vertical: false)
        let actions = SyntheticRingActions(state: state)
        #expect(fit(QuotaRingStack(model: model, state: state, actions: actions)).width == QuotaRingMetrics.row * 7)
        #expect(model.shownPersonal.map(\.id) == ["claude", "codex", "grok", "kimi", "antigravity", "opencode-go"])
        #expect(Logos.image(for: "kimi", dark: false) != nil)
        #expect(Logos.image(for: "kimi", dark: true) != nil)

        let detail = QuotaDetailView(model: model, state: state, actions: actions)
        actions.toggle("kimi")
        #expect(fit(detail).width == 340)
        #expect(model.plan(for: "kimi") == nil)
        actions.toggle("opencode-go")
        #expect(fit(detail).width == 340)
        let row = try #require(model.shownPersonal.first { $0.id == state.open })
        #expect(!QuotaText.everyModel(in: row.hours).contains("k3.1-pro"))
        #expect(!QuotaText.everyModel(in: row.hours).contains("kimi-k2.5"))
        #expect(model.plan(for: row.id) == nil)
    }

    @Test func cardsAreThreeHundredFortyWide() {
        let model = SyntheticQuotaModel()
        let state = SyntheticRingState()
        let actions = SyntheticRingActions(state: state)
        for id in ["claude", "opencode-go", "other"] {
            state.open = id
            #expect(fit(QuotaDetailView(model: model, state: state, actions: actions)).width == 340)
        }
        state.open = nil
        state.hover = "claude"
        #expect(fit(QuotaDetailView(model: model, state: state, actions: actions)).height == 30)
        state.hover = nil
        #expect(fit(QuotaDetailView(model: model, state: state, actions: actions)) == .zero)
    }

    @Test func otherCardGrowsToShowAllThreeKimiWindows() throws {
        let model = SyntheticQuotaModel()
        let state = SyntheticRingState()
        let actions = SyntheticRingActions(state: state)
        let detail = QuotaDetailView(model: model, state: state, actions: actions)
        actions.toggle("other")
        #expect(model.otherRows.map(\.id) == ["grok-team", "kimi-other", "minimax", "zai", "deepseek"])
        let kimi = try #require(model.otherRows.first { $0.id == "kimi-other" })
        #expect(QuotaText.quotas(of: kimi).map(Format.quotaLabel) == ["5 小时", "本周", "本月"])
        #expect(Logos.image(for: kimi.id, dark: false) != nil)
        #expect(Logos.image(for: kimi.id, dark: true) != nil)

        let full = fit(detail)
        model.rows.removeAll { $0.id == kimi.id }
        let previous = fit(detail)
        #expect(full.width == 340)
        #expect(full.height >= previous.height + 70)
        #expect(full.height < 600)
    }

    @Test func onlyAnOverflowingOtherCardUsesTheScreenHeightLimit() throws {
        let model = SyntheticQuotaModel()
        let state = SyntheticRingState()
        let actions = SyntheticRingActions(state: state)
        let natural = QuotaDetailView(model: model, state: state, actions: actions)
        let capped = QuotaDetailView(model: model, state: state, actions: actions, otherMaxHeight: 542)
        state.open = "other"
        #expect(fit(capped) == fit(natural))

        let kimi = try #require(model.rows.firstIndex { $0.id == "kimi-other" })
        let snapshot = try #require(model.rows[kimi].snapshot)
        let moreWindows = (1...8).map {
            UsageQuota(percentRemaining: 62, quotaType: .timeLimit("窗口 \($0)"), providerId: snapshot.providerId)
        }
        model.rows[kimi].snapshot = UsageSnapshot(providerId: snapshot.providerId, quotas: snapshot.quotas + moreWindows,
                                                  capturedAt: snapshot.capturedAt, accountTier: snapshot.accountTier)
        #expect(fit(natural).height > 542)
        #expect(fit(capped) == CGSize(width: 340, height: 542))

        state.open = "claude"
        let shortScreen = QuotaDetailView(model: model, state: state, actions: actions, otherMaxHeight: 100)
        #expect(fit(natural).height > 100)
        #expect(fit(shortScreen) == fit(natural))
    }

    @Test func pressingARingOpensItsCardAndShowFullCloses() {
        let state = SyntheticRingState()
        let actions = SyntheticRingActions(state: state)
        var shown = 0
        actions.onShowFull = { shown += 1 }
        actions.toggle("claude")
        #expect(state.open == "claude")
        actions.showFull()
        #expect(state.open == nil && shown == 1)
    }

    @Test func boardDrawsWithoutTheBrandMark() {
        let model = SyntheticQuotaModel()
        let renderer = ImageRenderer(content: FullDashboardView(model: model, showsBrandMark: false, minimumSize: nil)
            .frame(width: 1400, height: 900))
        #expect(renderer.nsImage != nil)
    }
}

/// The constitution: Claude's usage is read from local files only, and these views add no
/// network request. The views take rows; they never fetch. This scans their sources.
struct NoNetworkTests {
    @Test func sourcesNameNoNetworkAPI() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let banned = ["URLSession", "URLRequest", "NWConnection", "NWPathMonitor", "CFNetwork", "WebSocket", "WKWebView",
                      "Process(", "Security", "SecItem", "anthropic", "claude.ai", "http://", "https://"]
        var checked = 0
        for folder in ["Sources/LiangUI", "Sources/LiangUIDemo"] {
            let enumerator = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                checked += 1
                for word in banned {
                    #expect(!text.contains(word), "\(url.lastPathComponent) mentions \(word)")
                }
            }
        }
        #expect(checked > 10)
    }
}

@Suite
struct CostSourceTests {
    @Test func `should read a cost the logs wrote as the amount charged, not an estimate`() {
        var totals = UsageTotals()
        totals.add(DailyUsageStat(date: Date(), totalCost: 2.5, totalTokens: 1, workingTime: 0, sessionCount: 1))
        #expect(totals.cost == 2.5)
        #expect(totals.isEstimate == false)
    }

    @Test func `should read a cost with any priced model in it as an estimate, even when mixed with real cost`() {
        var totals = UsageTotals()
        totals.add(DailyUsageStat(date: Date(), totalCost: 2.5, totalTokens: 1, workingTime: 0, sessionCount: 1))
        totals.add(DailyUsageStat(date: Date(), totalCost: 1, totalTokens: 1, workingTime: 0, sessionCount: 1,
                                  estimatedModels: ["glm-5.3"]))
        #expect(totals.cost == 3.5)
        #expect(totals.isEstimate == true)
    }
}

/// The day's detail box stays inside the container: four edges and four corners.
struct DayBubbleLayoutTests {
    private let bubble = CGSize(width: 120, height: 80)
    private let container = CGSize(width: 400, height: 300)
    private let cell = CGSize(width: 16, height: 16)

    private func anchor(_ x: CGFloat, _ y: CGFloat, cell: CGSize? = nil) -> CGRect {
        CGRect(origin: CGPoint(x: x, y: y), size: cell ?? self.cell)
    }

    private func place(_ anchor: CGRect, bubble: CGSize? = nil, container: CGSize? = nil) -> CGPoint {
        DayBubbleLayout.origin(anchor: anchor, size: bubble ?? self.bubble, container: container ?? self.container)
    }

    private func expectInside(_ origin: CGPoint, bubble: CGSize, container: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(origin.x >= 0, sourceLocation: sourceLocation)
        #expect(origin.y >= 0, sourceLocation: sourceLocation)
        if bubble.width <= container.width {
            #expect(origin.x + bubble.width <= container.width, sourceLocation: sourceLocation)
        }
        if bubble.height <= container.height {
            #expect(origin.y + bubble.height <= container.height, sourceLocation: sourceLocation)
        }
    }

    @Test func middleOpensRightAndDown() {
        #expect(place(anchor(100, 80)) == CGPoint(x: 124, y: 80))
    }

    @Test func leftEdgeOpensRight() {
        let origin = place(anchor(0, 100))
        #expect(origin == CGPoint(x: 24, y: 100))
        expectInside(origin, bubble: bubble, container: container)
    }

    /// The box fits on neither side, so the left edge shifts it right until it is inside.
    @Test func leftEdgeShiftsRightWhenNeitherSideHoldsTheBox() {
        let box = CGSize(width: 180, height: 80)
        let bounds = CGSize(width: 220, height: 300)
        let origin = place(anchor(30, 40, cell: CGSize(width: 20, height: 20)), bubble: box, container: bounds)
        #expect(origin == CGPoint(x: 0, y: 40))
        expectInside(origin, bubble: box, container: bounds)
    }

    @Test func rightEdgeOpensLeft() {
        let origin = place(anchor(350, 40))
        #expect(origin == CGPoint(x: 222, y: 40))
        #expect(origin.x + bubble.width == CGFloat(350 - 8))
        expectInside(origin, bubble: bubble, container: container)
    }

    @Test func topEdgeOpensDown() {
        let origin = place(anchor(40, 0))
        #expect(origin == CGPoint(x: 64, y: 0))
        expectInside(origin, bubble: bubble, container: container)
    }

    /// Opening down would leave the container, opening up would cross the top, so the box shifts down.
    @Test func topEdgeShiftsDownWhenTheBoxIsTallerThanTheRoom() {
        let box = CGSize(width: 120, height: 290)
        let bounds = CGSize(width: 400, height: 300)
        let origin = place(anchor(40, 20), bubble: box, container: bounds)
        #expect(origin == CGPoint(x: 64, y: 0))
        expectInside(origin, bubble: box, container: bounds)
    }

    @Test func bottomEdgeOpensUp() {
        let origin = place(anchor(40, 250))
        #expect(origin == CGPoint(x: 64, y: 186))
        #expect(origin.y + bubble.height == 266)
        expectInside(origin, bubble: bubble, container: container)
    }

    @Test func fourCornersStayInside() {
        let corners = [(CGFloat(0), CGFloat(0)), (CGFloat(360), CGFloat(0)), (CGFloat(0), CGFloat(250)), (CGFloat(360), CGFloat(250))]
        let expected = [
            CGPoint(x: 24, y: 0),
            CGPoint(x: 232, y: 0),
            CGPoint(x: 24, y: 186),
            CGPoint(x: 232, y: 186),
        ]
        for (point, want) in zip(corners, expected) {
            let origin = place(anchor(point.0, point.1))
            #expect(origin == want)
            expectInside(origin, bubble: bubble, container: container)
        }
    }

    /// Bottom-left: the right side cannot hold the box, so it shifts to the left edge, and it opens upward.
    @Test func bottomLeftCornerShiftsRightAndOpensUp() {
        let box = CGSize(width: 190, height: 80)
        let bounds = CGSize(width: 200, height: 300)
        let origin = place(anchor(0, 240), bubble: box, container: bounds)
        #expect(origin == CGPoint(x: 0, y: 176))
        expectInside(origin, bubble: box, container: bounds)
    }

    @Test func boxLargerThanTheContainerPinsToTheOrigin() {
        let origin = place(anchor(10, 10), bubble: CGSize(width: 500, height: 400), container: CGSize(width: 100, height: 50))
        #expect(origin == .zero)
    }
}

/// The card's wrapper, `DayBubbleLayout.bubbleOrigin`. Same function the heatmap
/// card draws with. The frame's four edges stay inside the container, including
/// when the box is wider than the card.
struct DayBubbleOriginTests {
    private func place(_ anchor: CGRect, bubble: CGSize, container: CGSize, margin: CGFloat = 8) -> CGRect {
        DayBubbleLayout.bubbleOrigin(anchor: anchor, bubble: bubble, container: container, margin: margin)
    }

    private func expectInside(_ frame: CGRect, _ container: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(frame.minX >= 0, "minX \(frame) in \(container)", sourceLocation: sourceLocation)
        #expect(frame.minY >= 0, "minY \(frame) in \(container)", sourceLocation: sourceLocation)
        #expect(frame.maxX <= container.width, "maxX \(frame) in \(container)", sourceLocation: sourceLocation)
        #expect(frame.maxY <= container.height, "maxY \(frame) in \(container)", sourceLocation: sourceLocation)
        #expect(frame.width >= 0, sourceLocation: sourceLocation)
        #expect(frame.height >= 0, sourceLocation: sourceLocation)
    }

    /// 285pt card, 280pt box. The old wrapper returned x = 8, so the right edge was 288.
    @Test func card285Keeps280PointBoxInside() {
        let container = CGSize(width: 285, height: 400)
        let bubble = CGSize(width: 280, height: 100)
        let frame = place(CGRect(x: 4, y: 40, width: 12, height: 12), bubble: bubble, container: container)
        #expect(frame == CGRect(x: 2.5, y: 40, width: 280, height: 100))
        expectInside(frame, container)
    }

    /// 266pt card. The old wrapper overflowed by 22pt, into the ranking column.
    @Test func card266ShrinksTheBoxToTheCard() {
        let container = CGSize(width: 266, height: 400)
        let bubble = CGSize(width: 280, height: 100)
        let frame = place(CGRect(x: 0, y: 80, width: 11, height: 11), bubble: bubble, container: container)
        #expect(frame == CGRect(x: 0, y: 80, width: 266, height: 100))
        expectInside(frame, container)
    }

    @Test func tinyContainerFillsWithTheBoxAndStaysInside() {
        let container = CGSize(width: 40, height: 24)
        let frame = place(CGRect(x: 2, y: 2, width: 8, height: 8), bubble: CGSize(width: 280, height: 160), container: container)
        #expect(frame == CGRect(x: 0, y: 0, width: 40, height: 24))
        expectInside(frame, container)
    }

    @Test func emptyContainerYieldsAnEmptyFrame() {
        let frame = place(CGRect(x: 0, y: 0, width: 10, height: 10), bubble: CGSize(width: 280, height: 100), container: .zero)
        #expect(frame == .zero)
        expectInside(frame, .zero)
    }

    /// The box matches the card. Margin drops to zero so the edges sit on the card.
    @Test func boxTheSameSizeAsTheCardFillsIt() {
        let container = CGSize(width: 280, height: 100)
        let frame = place(CGRect(x: 10, y: 10, width: 12, height: 12), bubble: container, container: container)
        #expect(frame == CGRect(origin: .zero, size: container))
        expectInside(frame, container)
    }

    /// Room for the margin: the top edge is inset by 8, not flush with the card.
    @Test func roomyTopEdgeKeepsTheMargin() {
        let container = CGSize(width: 400, height: 300)
        let frame = place(CGRect(x: 40, y: 0, width: 16, height: 16), bubble: CGSize(width: 120, height: 80), container: container)
        #expect(frame == CGRect(x: 64, y: 8, width: 120, height: 80))
        expectInside(frame, container)
    }

    /// Neither side fits, but both margins still fit, so the box sits 8pt in.
    @Test func tightButMarginStillFitsInsetsByEight() {
        let container = CGSize(width: 400, height: 300)
        let frame = place(CGRect(x: 20, y: 40, width: 16, height: 16), bubble: CGSize(width: 350, height: 80), container: container)
        #expect(frame == CGRect(x: 8, y: 40, width: 350, height: 80))
        expectInside(frame, container)
    }

    /// Height has only 10pt of slack, so the vertical margin shrinks from 8 to 5.
    @Test func shortCardShrinksTheVerticalMargin() {
        let container = CGSize(width: 400, height: 100)
        let frame = place(CGRect(x: 40, y: 70, width: 16, height: 16), bubble: CGSize(width: 120, height: 90), container: container)
        #expect(frame == CGRect(x: 64, y: 5, width: 120, height: 90))
        expectInside(frame, container)
    }

    /// Both axes are tight: width keeps a 2.5pt margin, height drops the margin.
    @Test func bothAxesClampInsideTheCard() {
        let container = CGSize(width: 285, height: 100)
        let frame = place(CGRect(x: 200, y: 80, width: 12, height: 12), bubble: CGSize(width: 280, height: 500), container: container)
        #expect(frame == CGRect(x: 2.5, y: 0, width: 280, height: 100))
        expectInside(frame, container)
    }

    @Test func offeredWidthNeverExceedsTheCard() {
        #expect(DayBubbleLayout.offeredWidth(preferred: 280, containerWidth: 285) == 280)
        #expect(DayBubbleLayout.offeredWidth(preferred: 280, containerWidth: 266) == 266)
        #expect(DayBubbleLayout.offeredWidth(preferred: 280, containerWidth: 40) == 40)
        #expect(DayBubbleLayout.offeredWidth(preferred: 280, containerWidth: 0) == 0)
        #expect(DayBubbleLayout.offeredWidth(preferred: 280, containerWidth: 400) == 280)
    }

    /// Anchors across the card, including boxes larger than the card.
    @Test func sweptAnchorsKeepAllFourEdgesInside() {
        let containers = [
            CGSize(width: 285, height: 360),
            CGSize(width: 266, height: 240),
            CGSize(width: 280, height: 80),
            CGSize(width: 40, height: 24),
            CGSize(width: 10, height: 8),
            CGSize(width: 400, height: 300),
            CGSize(width: 220, height: 300),
            CGSize(width: 100, height: 50),
        ]
        let bubbles = [
            CGSize(width: 280, height: 120),
            CGSize(width: 120, height: 80),
            CGSize(width: 500, height: 400),
            CGSize(width: 40, height: 20),
            CGSize(width: 1, height: 1),
        ]
        let anchors = [
            CGRect(x: 0, y: 0, width: 12, height: 12),
            CGRect(x: 8, y: 300, width: 16, height: 16),
            CGRect(x: 260, y: 200, width: 12, height: 12),
            CGRect(x: 200, y: 10, width: 16, height: 16),
            CGRect(x: -20, y: -10, width: 16, height: 16),
        ]
        for container in containers {
            for bubble in bubbles {
                for anchor in anchors {
                    expectInside(place(anchor, bubble: bubble, container: container), container)
                }
            }
        }
    }
}

/// A box the card cannot hold moves to the window, whole. The card clamp above
/// still keeps a frame inside the card; this is the placement the dashboard draws.
struct DayBubbleHostTests {
    private let window = CGSize(width: 1100, height: 720)
    private let natural = CGSize(width: 280, height: 160)
    private let origin = CGPoint(x: 20, y: 140)

    private func reveal(anchor: CGRect, natural: CGSize, fitted: CGSize, card: CGSize,
                        window: CGSize? = nil, origin: CGPoint? = nil) -> DayBubbleLayout.Reveal {
        DayBubbleLayout.reveal(anchorInCard: anchor, natural: natural, fitted: fitted, card: card,
                               cardOriginInWindow: origin ?? self.origin, window: window ?? self.window)
    }

    private func expectInside(_ frame: CGRect, _ container: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(frame.minX >= 0, "minX \(frame)", sourceLocation: sourceLocation)
        #expect(frame.minY >= 0, "minY \(frame)", sourceLocation: sourceLocation)
        #expect(frame.maxX <= container.width, "maxX \(frame) in \(container)", sourceLocation: sourceLocation)
        #expect(frame.maxY <= container.height, "maxY \(frame) in \(container)", sourceLocation: sourceLocation)
    }

    /// Every detail band is on screen, or a scroll offset brings its top into the viewport.
    private func expectEveryDetail(_ reveal: DayBubbleLayout.Reveal, sourceLocation: SourceLocation = #_sourceLocation) {
        let bands = DayBubbleLayout.detailBands(in: reveal.contentSize)
        #expect(bands.map(\.0) == DayBubbleLayout.details, sourceLocation: sourceLocation)
        for (name, band) in bands {
            #expect(reveal.shows(band), "\(name) is clipped: \(band) in \(reveal)", sourceLocation: sourceLocation)
        }
    }

    /// 400×300 card, 120×80 box. Stays on the card, same frame as the clamp.
    @Test func roomyCardKeepsTheBoxOnTheCard() {
        let card = CGSize(width: 400, height: 300)
        let bubble = CGSize(width: 120, height: 80)
        let anchor = CGRect(x: 40, y: 0, width: 16, height: 16)
        let placed = reveal(anchor: anchor, natural: bubble, fitted: bubble, card: card)
        #expect(placed.host == .card)
        #expect(!placed.scrolls)
        #expect(placed.contentSize == bubble)
        #expect(placed.frame == DayBubbleLayout.bubbleOrigin(anchor: anchor, bubble: bubble, container: card))
        expectInside(placed.frame, card)
        expectEveryDetail(placed)
    }

    /// 266pt card, 280pt box, height still fits. Width reflows on the card, as before.
    @Test func narrowCardStillReflowsOnTheCard() {
        let card = CGSize(width: 266, height: 400)
        let natural = CGSize(width: 280, height: 100)
        let fitted = CGSize(width: 266, height: 110)
        let anchor = CGRect(x: 0, y: 80, width: 11, height: 11)
        let placed = reveal(anchor: anchor, natural: natural, fitted: fitted, card: card)
        #expect(placed.host == .card)
        #expect(!placed.scrolls)
        #expect(placed.contentSize == fitted)
        #expect(placed.frame == DayBubbleLayout.bubbleOrigin(anchor: anchor, bubble: fitted, container: card))
        expectInside(placed.frame, card)
        expectEveryDetail(placed)
    }

    /// 280×160 into a 400×80 card, and into a 40×24 card. The card clamp squashes
    /// the height. The window placement does not: every detail stays whole.
    @Test func shortAndTinyCardsShowEveryDetailUnclipped() {
        let cards = [
            (CGSize(width: 400, height: 80), natural, CGRect(x: 8, y: 60, width: 12, height: 12)),
            (CGSize(width: 40, height: 24), CGSize(width: 40, height: 220), CGRect(x: 2, y: 2, width: 8, height: 8)),
        ]
        for (card, fitted, anchor) in cards {
            let placed = reveal(anchor: anchor, natural: natural, fitted: fitted, card: card)
            let squashed = DayBubbleLayout.bubbleOrigin(anchor: anchor, bubble: natural, container: card)
            let anchorInWindow = anchor.offsetBy(dx: origin.x, dy: origin.y)
            #expect(squashed.height == card.height)
            #expect(placed.host == .window)
            #expect(!placed.scrolls)
            #expect(placed.contentSize == natural)
            #expect(placed.frame.size == natural)
            #expect(placed.frame == DayBubbleLayout.bubbleOrigin(anchor: anchorInWindow, bubble: natural, container: window))
            expectInside(placed.frame, window)
            expectEveryDetail(placed)
        }
    }

    /// The window is smaller than the box. The viewport stays inside the window,
    /// and each detail can be scrolled into it. The pointer is not blocked.
    @Test func boxLargerThanTheWindowScrollsToEveryDetail() {
        let card = CGSize(width: 40, height: 24)
        let small = CGSize(width: 200, height: 100)
        let anchor = CGRect(x: 2, y: 2, width: 8, height: 8)
        let placed = reveal(anchor: anchor, natural: natural, fitted: CGSize(width: 40, height: 220), card: card,
                            window: small, origin: .zero)
        let anchorInWindow = anchor.offsetBy(dx: 0, dy: 0)
        #expect(placed.host == .window)
        #expect(placed.scrolls)
        #expect(placed.contentSize == natural)
        #expect(placed.frame == DayBubbleLayout.bubbleOrigin(anchor: anchorInWindow, bubble: natural, container: small))
        #expect(placed.frame.size != natural)
        expectInside(placed.frame, small)
        expectEveryDetail(placed)
    }
}
