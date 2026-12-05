import AppKit
import LiangUI
import Observation
import SwiftUI
import Testing
@testable import Liang

@MainActor
private final class VPSRingActionsStub: QuotaRingActions {
    var open: String?
    var closed = 0
    var full = 0

    func hover(_ id: String, _ inside: Bool) {}
    func toggle(_ id: String) { open = open == id ? nil : id }
    func close() { closed += 1 }
    func showFull() { full += 1 }
}

@MainActor
@Observable
private final class VPSProbeSource {
    var vps: VPSMonitor
    init(_ vps: VPSMonitor) { self.vps = vps }
}

private struct VPSProbeCard: View {
    let source: VPSProbeSource
    var body: some View {
        VPSCard(vps: source.vps, style: .detail, maxHeight: 480)
    }
}

@MainActor
@Suite(.serialized)
struct VPSRingTests {
    private let gb = 1_073_741_824.0

    private func reading(used: Double, quota: Double, percent: Double) -> VPSMonitor.Reading {
        VPSMonitor.Reading(used: used * gb, quota: quota * gb, percent: percent,
                           reset: "2026-12-01", daysLeft: 5, start: "2026-11-02", daysIn: 24,
                           perDay: 12 * gb)
    }

    private func fit<V: View>(_ view: V, width: CGFloat = 500) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 500)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    /// A made-up monitor whose period is this many days back to the same today.
    private func monitor(start: Int, reset: Int, now: Date = Date()) -> VPSMonitor {
        let base = VPSPreview.monitor(now: now)
        var reading = base.reading!
        let today = Calendar.current.startOfDay(for: now)
        func key(_ offset: Int) -> String {
            VPSLedger.key(Calendar.current.date(byAdding: .day, value: offset, to: today)!)
        }
        reading.start = key(start)
        reading.reset = key(reset)
        return VPSMonitor(preview: reading, ledger: base.ledger)
    }

    @Test func theVPSRingComesAfterEverySourceAndTheOtherGroup() {
        #expect(FloatGeometry.ringIDs(capsule: ["kimi", "opencode-go"], vps: false) == ["kimi", "opencode-go"])
        #expect(FloatGeometry.ringIDs(capsule: ["kimi", "opencode-go"], vps: true) == ["kimi", "opencode-go", "vps"])
        #expect(FloatGeometry.ringIDs(capsule: ["kimi", "opencode-go", "other"], vps: true)
                == ["kimi", "opencode-go", "other", "vps"])
        #expect(FloatGeometry.ringIDs(capsule: ["other"], vps: true) == ["other", "vps"])
        #expect(FloatGeometry.ringIDs(capsule: [], vps: true) == ["vps"])
    }

    @Test func theExtraRingGrowsBothLayoutsByOneSlot() {
        let verticalSlot = FloatGeometry.slot(numbers: true, vertical: true)
        let acrossSlot = FloatGeometry.slot(numbers: true, vertical: false)
        for numbers in [false, true] {
            let upright = FloatGeometry.size(rows: 7, numbers: numbers, vertical: true)
            let uprightPlus = FloatGeometry.size(rows: 8, numbers: numbers, vertical: true)
            #expect(uprightPlus.height - upright.height == FloatGeometry.slot(numbers: numbers, vertical: true))
            let across = FloatGeometry.size(rows: 7, numbers: numbers, vertical: false)
            let acrossPlus = FloatGeometry.size(rows: 8, numbers: numbers, vertical: false)
            #expect(acrossPlus.width - across.width == FloatGeometry.slot(numbers: numbers, vertical: false))
        }
        #expect(verticalSlot == 44)
        #expect(acrossSlot == 100)
    }

    @Test func remainingIsTheBilledCycleWithZeroAndHundredAsTheOnlyBounds() throws {
        let half = reading(used: 400, quota: 1000, percent: 40)
        #expect(VPSRing.leftPercent(half) == 60)
        #expect(try #require(VPSRing.leftBytes(half)) == 600 * gb)

        let over = reading(used: 1200, quota: 1000, percent: 0)
        #expect(VPSRing.leftPercent(over) == 100)
        #expect(try #require(VPSRing.leftBytes(over)) == 0)

        let exhausted = reading(used: 1000, quota: 1000, percent: 100)
        #expect(VPSRing.leftPercent(exhausted) == 0)
        #expect(VPSRing.number(reading: exhausted, error: nil) == "0%")

        #expect(VPSRing.leftPercent(reading(used: 1, quota: 1000, percent: 130)) == 0)
        #expect(VPSRing.leftPercent(reading(used: 1, quota: 1000, percent: -8)) == 100)
        #expect(VPSRing.leftPercent(reading(used: 1, quota: 1000, percent: .nan)) == nil)
        #expect(VPSRing.leftPercent(reading(used: 1, quota: 0, percent: 30)) == nil)
        #expect(VPSRing.leftBytes(reading(used: 1, quota: 0, percent: 30)) == nil)
        #expect(VPSRing.leftPercent(nil) == nil)
    }

    @Test func noReadingAndFailedReadingNeverInventANumber() {
        #expect(VPSRing.number(reading: nil, error: nil) == "读取中")
        #expect(VPSRing.number(reading: nil, error: "连不上") == "失败")
        #expect(VPSRing.number(reading: reading(used: 1, quota: 0, percent: 30), error: nil) == "—")
        #expect(VPSRing.number(reading: reading(used: 400, quota: 1000, percent: 40), error: nil) == "60%")
        #expect(VPSRing.accessibilityLabel(reading: nil, error: nil).contains("正在读取"))
        #expect(VPSRing.accessibilityLabel(reading: nil, error: "连不上").contains("读取失败"))
        #expect(VPSRing.accessibilityLabel(reading: reading(used: 400, quota: 1000, percent: 40), error: nil)
                .contains("剩余 60%"))
        #expect(VPSRing.help(reading: nil, error: "连不上").contains("连不上"))
        #expect(VPSRing.hoverText(reading: reading(used: 400, quota: 1000, percent: 40), error: nil).contains("已用"))
    }

    @Test func theDetailCardIsASourceCardWideAndCapsToTheScreen() throws {
        let vps = VPSPreview.monitor()
        let actions = VPSRingActionsStub()
        let natural = fit(VPSCard(vps: vps, style: .detail, actions: actions))
        #expect(natural.width == 340)
        #expect(natural.height > 200)
        let capped = fit(VPSCard(vps: vps, style: .detail, maxHeight: 240, actions: actions))
        #expect(capped == CGSize(width: 340, height: 240))
        #expect(fit(VPSCard(vps: vps)).width != 340)

        // The floating detail wraps the same card and keeps the cap too.
        let state = FloatState()
        state.open = "vps"
        let floating = fit(DetailView(model: AppModel.synthetic(rows: []), state: state,
                                      controller: FloatController.shared, maxCardHeight: 240,
                                      vps: .monitor(vps)))
        #expect(floating == CGSize(width: 340, height: 240))
    }

    @Test func theDetailCardReusesTheCycleChartAndKeepsDaysGreyWithoutASplit() throws {
        let vps = VPSPreview.monitor()
        let reading = try #require(vps.reading)
        let cycle = VPSCard.Cycle(reading: reading, ledger: vps.ledger)
        #expect(cycle.dates.count == 30)
        #expect(cycle.dates.first == reading.start)
        // The day counting began has only its last hours: one grey bar.
        #expect(cycle.split(cycle.dates[0]).isEmpty)
        let split = cycle.split(cycle.dates[10])
        #expect(!split.isEmpty)
        #expect(abs(split.reduce(0) { $0 + $1.1 } - 1) < 0.001)
        #expect(split.allSatisfy { $0.0.hasPrefix("账号 ") })
        #expect(cycle.clients.map(\.name) == ["账号 A", "账号 B", "账号 C"])
    }

    @Test func theFailedCardSaysSoAndLeavesTheRingOutOfTheFigures() {
        let vps = VPSPreview.failed()
        #expect(vps.reading == nil)
        #expect(VPSRing.number(reading: vps.reading, error: vps.error) == "失败")
        #expect(VPSRing.accessibilityLabel(reading: vps.reading, error: vps.error).contains("读取失败"))
        let size = fit(VPSCard(vps: vps, style: .detail, actions: VPSRingActionsStub()))
        #expect(size.width == 340)
        #expect(size.height < 200)
    }

    @Test func aMadeUpMonitorNeverStartsAProbe() {
        let vps = VPSPreview.monitor()
        #expect(vps.reading != nil)
        #expect(vps.error == nil)
        #expect(vps.ledger.day(VPSLedger.key(Date())).count == 3)
        #expect(VPSRingSource.none.vps == nil)
        #expect(VPSRingSource.monitor(vps).vps === vps)
    }

    @Test func aHoveredDayIsFoundByItsDateWhenThePeriodShrinks() throws {
        let longMonitor = monitor(start: -30, reset: 1)
        let shortMonitor = monitor(start: -29, reset: 1)
        let longerMonitor = monitor(start: -31, reset: 1)
        let long = try #require(longMonitor.reading)
        let short = try #require(shortMonitor.reading)
        let longer = try #require(longerMonitor.reading)
        let longCycle = VPSCard.Cycle(reading: long, ledger: longMonitor.ledger)
        let shortCycle = VPSCard.Cycle(reading: short, ledger: shortMonitor.ledger)
        let longerCycle = VPSCard.Cycle(reading: longer, ledger: longerMonitor.ledger)
        #expect(longCycle.dates.count == 31)
        #expect(shortCycle.dates.count == 30)
        #expect(longerCycle.dates.count == 32)
        let lastOfLong = longCycle.dates[30]
        #expect(lastOfLong == longCycle.today)
        #expect(VPSCard.dayIndex(lastOfLong, in: longCycle) == 30)
        // The 30-day period still has this date but at index 29; a stored
        // index 30 would trap, and index 29 would name another day.
        #expect(VPSCard.dayIndex(lastOfLong, in: shortCycle) == 29)
        // A date the shorter period no longer has is simply gone.
        #expect(VPSCard.dayIndex(longCycle.dates[0], in: shortCycle) == nil)
        // Index 0 is still valid in the longer period but now names another
        // day; matching the date finds the day where it actually moved.
        #expect(longerCycle.dates[0] != longCycle.dates[0])
        #expect(VPSCard.dayIndex(longCycle.dates[0], in: longerCycle) == 1)
        // A future date that the period lists is not a hoverable day.
        let futureMonitor = monitor(start: -30, reset: 2)
        let future = try #require(futureMonitor.reading)
        let futureCycle = VPSCard.Cycle(reading: future, ledger: futureMonitor.ledger)
        let tomorrow = VPSLedger.key(Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        #expect(futureCycle.dates.contains(tomorrow))
        #expect(VPSCard.dayIndex(tomorrow, in: futureCycle) == nil)
    }

    @Test func aHoveredDaySurvivesAShorterCycleInTheLiveCard() async throws {
        let long = monitor(start: -30, reset: 1)
        let short = monitor(start: -29, reset: 1)
        let previous = ProcessInfo.processInfo.environment["LIANG_HOVER"]
        setenv("LIANG_HOVER", "vps:0", 1)
        defer {
            if let previous { setenv("LIANG_HOVER", previous, 1) } else { unsetenv("LIANG_HOVER") }
        }
        let source = VPSProbeSource(long)
        let host = NSHostingView(rootView: VPSProbeCard(source: source))
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 480)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        source.vps = short
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        // Reaching here is the check: the previous card read dates[30] of a
        // 30-day cycle and trapped.
    }

    @Test func madeUpDaysStopAtTodayAndFollowTheProbeMath() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 15)))
        let vps = VPSPreview.monitor(now: now)
        let reading = try #require(vps.reading)
        let today = VPSLedger.key(now)
        #expect(reading.days.keys.allSatisfy { $0 <= today })
        #expect(reading.days[today] != nil)
        let sum = reading.days.values.reduce(0, +)
        #expect(abs(reading.used - sum) < 1)
        #expect(reading.daysIn == 26)
        #expect(abs(reading.perDay - reading.used / Double(reading.daysIn)) < 1)
        #expect(abs(reading.percent - (reading.used / reading.quota * 1000).rounded() / 10) < 0.0001)
        #expect(reading.daysLeft == Int((reading.quota - reading.used) / reading.perDay))
        // The account totals come from the same made-up days as the ledger.
        var byAccount: [String: Double] = [:]
        for key in reading.days.keys {
            for (name, bytes) in vps.ledger.day(key) { byAccount[name, default: 0] += bytes.total }
        }
        #expect(reading.clients.count == 3)
        for client in reading.clients {
            #expect(abs(client.total - (byAccount[client.name] ?? 0)) < 1)
        }
    }

    @Test func theAccountListStaysGreyOnThePartlyCountedFirstDay() throws {
        let vps = VPSPreview.monitor()
        let reading = try #require(vps.reading)
        let cycle = VPSCard.Cycle(reading: reading, ledger: vps.ledger)
        #expect(cycle.dates.first == reading.start)
        #expect(cycle.split(cycle.dates[0]).isEmpty)
        // Its last hours are still recorded, so a pinned day can say so.
        #expect(!vps.ledger.day(cycle.dates[0]).isEmpty)
        #expect(vps.ledger.started(on: cycle.dates[0]) != nil)
    }
}
