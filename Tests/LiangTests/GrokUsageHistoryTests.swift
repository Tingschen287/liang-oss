import DataSources
import Foundation
import Providers
import Quotas
import Testing

@MainActor
@Suite
struct GrokUsageHistoryTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let calendar = DataSources.calendar()
    private var now: Date { calendar.date(from: DateComponents(year: 2025, month: 6, day: 16, hour: 12))! }
    private var root: URL { home.appendingPathComponent("custom-grok") }

    final class Shelf: LedgerStore, @unchecked Sendable {
        var page: LedgerPage?
        func load(_ key: String) -> LedgerPage? { page }
        func save(_ page: LedgerPage, for key: String) { self.page = page }
    }

    private func stamp(_ daysAgo: Int = 0, hour: Int = 9, minute: Int = 15) -> String {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
        let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        return ISO8601DateFormatter().string(from: at)
    }

    private func shipped() throws -> UsageLog.Definition {
        try #require(try ProviderFactory.builtIn("grok").usageHistory(forDefaultAccount: [:]))
    }

    // Independent of the current provider resource: old rows must still be found
    // using the exact read key produced by the shipped v0.6.0 definition.
    private var v1: UsageLog.Definition {
        let usage = "$.params.update.usage."
        let shape = UsageLog.Shape(where: Match(path: "$.params.update.sessionUpdate", equals: .string("turn_completed")),
                                   at: "$.timestamp", id: ["$.params._meta.eventId"], model: usage + "modelUsage#key",
                                   tokens: .init(input: usage + "inputTokens", output: usage + "outputTokens",
                                                 cacheWrite: usage + "cacheCreationTokens", cacheRead: usage + "cachedReadTokens",
                                                 inputIncludesCacheRead: true),
                                   cost: usage + "costUsdTicks", costPer: 10_000_000_000)
        return UsageLog.Definition(records: .init(files: "${GROK_HOME:-~/.grok}/sessions/**/updates.jsonl", shapes: [shape]),
                                   sessionGap: 1800)
    }

    private func log(_ definition: UsageLog.Definition, store: LogStore? = nil, overrideHome: Bool = true) -> UsageLog {
        DataSources.makeUsageLog(definition, environment: { [root] key in
            key == "GROK_HOME" && overrideHome ? root.path : nil
        }, homeDirectory: home, store: store, now: { [now] in now })
    }

    private func counts(_ input: Int, _ output: Int = 0, read: Int = 0, write: Int = 0) -> [String: Int] {
        ["inputTokens": input, "outputTokens": output, "cachedReadTokens": read,
         "cacheCreationTokens": write, "totalTokens": input + output]
    }

    private func turn(_ number: Int, id: String? = nil, at: String, totals: [String: Int],
                      models: [String: [String: Int]]? = nil, primary: String? = nil) -> [String: Any] {
        var row: [String: Any] = totals
        row["turnNumber"] = number
        row["turnId"] = id
        row["endedAt"] = at
        row["modelUsage"] = models
        row["primaryModelId"] = primary
        return row
    }

    @discardableResult
    private func snapshot(_ session: String, _ turns: [[String: Any]], root: URL? = nil) throws -> URL {
        let url = (root ?? self.root).appendingPathComponent("agent-host/sessions/\(session)/usage.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body: [String: Any] = ["sessionId": session, "updatedAt": stamp(), "turns": turns,
                                   "session": counts(999_999)]
        try JSONSerialization.data(withJSONObject: body).write(to: url, options: .atomic)
        return url
    }

    @discardableResult
    private func legacy(_ name: String, input: Int, daysAgo: Int, directory: String = "sessions") throws -> URL {
        let url = root.appendingPathComponent("\(directory)/nested/\(name)/updates.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = #"{"timestamp":"\#(stamp(daysAgo))","params":{"_meta":{"eventId":"\#(name)"},"update":{"sessionUpdate":"turn_completed","usage":{"modelUsage":{"old":{}},"inputTokens":\#(input),"costUsdTicks":10000000000}}}}"#
        try (line + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func cacheOnlyDayAppearsInTheDetailAndHistory() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let tokens = counts(100, 0, read: 70, write: 30)
        try snapshot("cached", [turn(1, at: stamp(), totals: tokens, models: ["cached-model": tokens])])
        let history = UsageHistory(log: log(try shipped()))
        await history.read()
        await history.readYear()
        let day = try #require(history.report?.today)
        #expect(day.totalTokensWithCache == 100)
        #expect(history.todayHours.reduce(0) { $0 + $1.total } == 30)
        #expect(history.lastThirtyDays?.stats.last == day)
        #expect(history.lastYear?.stats.last == day)
    }

    @Test func modelsAndExclusiveCacheColumns() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let models = ["claude-opus-5-5": counts(41_514, 13, write: 41_510),
                      "grok-4.7": counts(150, 20, read: 100, write: 30)]
        try snapshot("a", [
            turn(1, id: "same", at: stamp(), totals: counts(41_664, 33, read: 100, write: 41_540), models: models),
            turn(2, at: stamp(), totals: counts(6), models: [:]),
            turn(3, at: stamp(), totals: counts(3), primary: "gemini-4-neon"),
        ])
        try snapshot("b", [turn(1, id: "same", at: stamp(), totals: counts(7), primary: "  ")])
        let history = UsageHistory(log: log(try shipped()))
        await history.read()
        let day = try #require(history.report?.today)
        #expect(day.lines.map(\.model) == ["claude-opus-5-5", "gemini-4-neon", "grok-4.7", ""])
        #expect(day.inputTokens == 40)
        #expect(day.outputTokens == 33)
        #expect(day.cacheCreationTokens == 41_540)
        #expect(day.cacheReadTokens == 100)
        #expect(day.totalTokensWithCache == 41_713)
        let hour = try #require(history.todayHours.first { $0.total > 0 })
        #expect(hour.byModel == ["claude-opus-5-5": 41_527, "grok-4.7": 70, "gemini-4-neon": 3, "": 13])
        #expect(hour.total + hour.cacheRead == day.totalTokensWithCache)
        await history.read()
        #expect(history.report?.today == day)
    }

    @Test func rewrittenTurnsReplaceTheirPreviousDayAndModels() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let storeURL = home.appendingPathComponent("logs.sqlite")
        let store = try #require(LogStore(url: storeURL))
        let definition = try shipped()
        let history = UsageHistory(log: log(definition, store: store))
        let range = DateRange.last(3, endingOn: now, calendar: calendar)
        let oldTurn = turn(1, at: stamp(2), totals: counts(80), models: ["old-model": counts(80)])
        let url = try snapshot("a", [oldTurn])
        #expect(await history.days(in: range).stats.map(\.totalTokens) == [80, 0, 0])

        let revised = turn(1, id: "first", at: stamp(), totals: counts(5), models: ["new-model": counts(5)])
        let second = turn(2, at: stamp(1), totals: counts(12))
        try snapshot("a", [oldTurn, revised, second, second])
        // Another session can reuse a turn ID and report a closed day late.
        try snapshot("b", [turn(1, id: "first", at: stamp(2), totals: counts(9))])
        let updated = await history.days(in: range)
        #expect(updated.stats.map(\.totalTokens) == [9, 12, 5])
        #expect(updated.models == ["new-model"])
        #expect(await history.days(in: range) == updated)

        try Data("{".utf8).write(to: url)
        #expect(await history.days(in: range) == updated)
        try FileManager.default.removeItem(at: url)
        let reopened = try #require(LogStore(url: storeURL))
        let cold = UsageHistory(log: log(definition, store: reopened))
        #expect(await cold.days(in: range) == updated)
        // A valid empty rewrite clears only this session, even after reopening.
        try snapshot("a", [])
        #expect(await cold.days(in: range).stats.map(\.totalTokens) == [9, 0, 0])
    }

    @Test func deletedLegacyFileStillCountsFromTheV060Store() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let db = home.appendingPathComponent("logs.sqlite")
        let url = try legacy("gone", input: 71, daysAgo: 2)
        do {
            let store = try #require(LogStore(url: db))
            #expect(await log(v1, store: store).days(last: 3)[0].totalTokens == 71)
        }
        try FileManager.default.removeItem(at: url)
        try legacy("present", input: 4, daysAgo: 2)
        try snapshot("new", [turn(1, at: stamp(2), totals: counts(8))])
        let store = try #require(LogStore(url: db))
        let history = log(try shipped(), store: store)
        for _ in 0..<2 {
            let day = await history.days(last: 3)[0]
            #expect(day.totalTokens == 83)
            #expect(day.totalCost == 2)
        }
    }

    @Test func closedLegacyDaySurvivesEmptyRepeatedAndCorrectedImports() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let ledger = DayLedger(store: Shelf(), key: "grok")
        let range = DateRange.last(3, endingOn: now, calendar: calendar)
        let gone = try legacy("gone", input: 70, daysAgo: 2)
        try legacy("left", input: 30, daysAgo: 2)
        // The old ledger covered both files. Only one makes it into the new store.
        let old = UsageHistory(log: log(v1), ledger: ledger)
        #expect(await old.days(in: range).stats.first?.totalTokens == 100)
        try FileManager.default.removeItem(at: gone)
        let db = try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
        let history = UsageHistory(log: log(try shipped(), store: db), ledger: ledger)
        func closed() async -> DailyUsageStat { await history.days(in: range).stats[0] }
        // Explicitly importing the surviving native file before the first
        // read is not new usage, even if the row store started empty.
        _ = await history.importHistory(glob: root.appendingPathComponent("sessions/**/updates.jsonl").path)
        #expect(await closed().totalTokens == 100)
        try snapshot("new", [turn(1, at: stamp(2), totals: counts(8))])
        #expect(await closed().totalTokens == 108)
        #expect(await closed().totalCost == 2)
        try snapshot("new", [turn(1, at: stamp(2), totals: counts(12))])
        #expect(await closed().totalTokens == 112)

        let empty = root.appendingPathComponent("missing/*.jsonl")
        #expect(await history.importHistory(glob: empty.path)?.read == 0)
        #expect(await closed().totalTokens == 112)
        let backup = try legacy("imported", input: 5, daysAgo: 2, directory: "backup")
        #expect(await history.importHistory(glob: backup.path)?.read == 1)
        #expect(await closed().totalTokens == 117)
        #expect(await closed().totalCost == 3)
        _ = await history.importHistory(glob: backup.path)
        #expect(await closed().totalTokens == 117)

        try legacy("imported", input: 9, daysAgo: 2, directory: "backup")
        _ = await history.importHistory(glob: backup.path)
        #expect(await closed().totalTokens == 121)
        // Replacing a path already in the v0.6.0 store adds its signed difference.
        let live = try legacy("left", input: 25, daysAgo: 2)
        _ = await history.importHistory(glob: live.path)
        let corrected = await closed()
        #expect(corrected.totalTokens == 116)
        #expect(corrected.lines.first { $0.model == "old" }?.spend.totalTokens == 104)

        let reopened = try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
        let cold = UsageHistory(log: log(try shipped(), store: reopened), ledger: ledger)
        #expect(await cold.days(in: range).stats[0].totalTokens == 116)
    }

    @Test func archiveUsesItsLocalDayNameAcrossTimeZones() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let date = calendar.date(from: DateComponents(year: 2025, month: 6, day: 14))!
        var previousCalendar = calendar
        let previousOffset = calendar.timeZone.secondsFromGMT(for: date) == 14 * 3600 ? -12 : 14
        previousCalendar.timeZone = TimeZone(secondsFromGMT: previousOffset * 3600)!
        let otherMidnight = previousCalendar.date(from: DateComponents(year: 2025, month: 6, day: 14))!
        let closed = DailyUsageStat(date: otherMidnight, totalCost: 4, totalTokens: 90,
                                    workingTime: 120, sessionCount: 1, inputTokens: 90,
                                    lines: [ModelUsageLine(model: "old", inputTokens: 90, totalTokens: 90, cost: 4)])
        let shelf = Shelf()
        shelf.page = LedgerPage(fingerprint: log(v1).fingerprint, days: ["2025-06-14": closed])
        try legacy("partial", input: 30, daysAgo: 2)
        try snapshot("new", [turn(1, at: stamp(2), totals: counts(8))])
        let history = UsageHistory(log: log(try shipped()), ledger: DayLedger(store: shelf, key: "grok"))
        let day = await history.days(in: .last(3, endingOn: now, calendar: calendar)).stats[0]
        #expect(day.date == date)
        #expect(day.totalTokens == 98)
        #expect(day.totalCost == 4)
        #expect(day.workingTime == 120)
    }

    @Test func completeLegacyDetailsAndSnapshotShareOneWorkingSession() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try legacy("old", input: 30, daysAgo: 2)
        let ledger = DayLedger(store: Shelf(), key: "grok")
        let range = DateRange.last(3, endingOn: now, calendar: calendar)
        let old = UsageHistory(log: log(v1), ledger: ledger)
        #expect(await old.days(in: range).stats[0].sessionCount == 1)
        try snapshot("new", [turn(1, at: stamp(2, minute: 35), totals: counts(8))])
        let history = UsageHistory(log: log(try shipped()), ledger: ledger)
        let day = await history.days(in: range).stats[0]
        #expect(day.totalTokens == 38)
        #expect(day.workingTime == 20 * 60)
        #expect(day.sessionCount == 1)
    }

    @Test func defaultGrokHomeIsRelativeToTheInjectedHome() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try snapshot("a", [turn(1, at: stamp(), totals: counts(7))], root: home.appendingPathComponent(".grok"))
        #expect(await log(try shipped(), overrideHome: false).days(last: 1)[0].totalTokens == 7)
    }
}
