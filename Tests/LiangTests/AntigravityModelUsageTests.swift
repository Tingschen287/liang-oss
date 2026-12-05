import DataSources
import Foundation
import Providers
import Quotas
import Testing

/// Antigravity's shipped usage history names each record's model, but some
/// records write none. The shape asks for the model as optional, so those
/// records still count as the unnamed line instead of disappearing.
@MainActor
@Suite
struct AntigravityModelUsageTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let calendar = DataSources.calendar()

    private var now: Date { calendar.startOfDay(for: Date()).addingTimeInterval(12 * 3600) }

    private func today(at hour: Double, minute: Double = 0) -> String {
        let date = calendar.startOfDay(for: Date()).addingTimeInterval(hour * 3600 + minute * 60)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func yesterday(at hour: Double) -> String {
        let day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date()))!
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: day.addingTimeInterval(hour * 3600))
    }

    /// `model` absent, or `nil` for an explicit null.
    private func line(_ model: String??, at: String, input: Int, output: Int, cacheRead: Int = 0,
                      thinking: String = "working") -> String {
        let name: String
        switch model {
        case .none: name = ""
        case .some(nil): name = #","model":null"#
        case .some(.some(let value)): name = #","model":"\#(value)""#
        }
        return #"{"type":"PLANNER_RESPONSE"\#(name),"created_at":"\#(at)","input_tokens":\#(input),"output_tokens":\#(output),"cache_read_tokens":\#(cacheRead),"thinking":"\#(thinking)"}"#
    }

    private func write(_ lines: [String], session: String = "sess-a") throws {
        let url = home.appendingPathComponent(
            ".gemini/antigravity-cli/brain/\(session)/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Deletes a session's file the way the CLI's own cleanup does.
    private func remove(session: String) throws {
        try FileManager.default.removeItem(at: home.appendingPathComponent(
            ".gemini/antigravity-cli/brain/\(session)"))
    }

    private func definition() throws -> UsageLog.Definition {
        try #require(try ProviderFactory.builtIn("antigravity").usageHistory)
    }

    private func log(_ definition: UsageLog.Definition, store: LogStore? = nil) -> UsageLog {
        DataSources.makeUsageLog(definition, scripts: ProviderFactory.builtInScripts,
                                 environment: { _ in nil }, homeDirectory: home, store: store, now: { [now] in now })
    }

    /// The same definition as v0.4.3 shipped: no model path at all.
    private func definitionWithoutModel(_ definition: UsageLog.Definition) throws -> UsageLog.Definition {
        let shape = try #require(definition.records.shapes.first)
        guard case .files(let glob, let format) = definition.records.source else {
            Issue.record("Antigravity usage is not read from transcript files")
            throw CancellationError()
        }
        return UsageLog.Definition(records: UsageLog.Records(files: glob, format: format, shapes: [
            UsageLog.Shape(where: shape.where, at: shape.at, id: shape.id, project: shape.project,
                           tokens: shape.tokens, cost: shape.cost, costPer: shape.costPer),
        ]), prices: definition.prices)
    }

    private func hour(_ hours: [HourlyUsage], startingAt hour: Int) -> HourlyUsage {
        let start = calendar.startOfDay(for: Date()).addingTimeInterval(Double(hour) * 3600)
        return hours.first { $0.start == start } ?? HourlyUsage(start: start)
    }

    @Test func `should ask for the log's model and keep the token rules`() throws {
        let shape = try #require(try definition().records.shapes.first)
        #expect(shape.model == "$.model")
        #expect(shape.modelOptional == true)
        #expect(shape.tokens.inputIncludesCacheRead == false)
        #expect(shape.tokens.reasoningOutput == "$.thinking")
    }

    @Test func `should count named, missing and null models in the same day and reread without adding them twice`() async throws {
        try write([
            line(.some(.some("gemini-3.8-flash-high")), at: today(at: 9, minute: 15), input: 100, output: 40, cacheRead: 7),
            line(.some(.some("gemini-4-hydrogen-high")), at: today(at: 9, minute: 45), input: 5, output: 1),
            line(.none, at: today(at: 10, minute: 10), input: 11, output: 3, cacheRead: 2),
            line(.some(nil), at: today(at: 10, minute: 45), input: 20, output: 10, cacheRead: 1),
        ])
        let store = try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
        let history = UsageHistory(log: log(try definition(), store: store))

        await history.read()
        let first = history.todayHours
        #expect(hour(first, startingAt: 9).byModel == ["gemini-3.8-flash-high": 140, "gemini-4-hydrogen-high": 6])
        #expect(hour(first, startingAt: 10).byModel == ["": 44])
        #expect(hour(first, startingAt: 9).cacheRead == 7)
        #expect(hour(first, startingAt: 10).cacheRead == 3)
        let today = try #require(history.report?.today)
        #expect(today.lines.map(\.model) == ["gemini-3.8-flash-high", "gemini-4-hydrogen-high", ""])
        #expect(today.inputTokens == 136)
        #expect(today.outputTokens == 54)
        #expect(today.cacheReadTokens == 10)
        #expect(today.totalTokens == 190)
        // The card's total: input, output, cache writes and cache reads.
        let chartTotal = first.reduce(0) { $0 + $1.total }
        let cacheReadTotal = first.reduce(0) { $0 + $1.cacheRead }
        #expect(chartTotal + cacheReadTotal == 200)

        await history.read()
        #expect(history.todayHours == first)
        #expect(history.report?.today == today)
    }

    @Test func `should read the files again under the new key without counting the old key's rows twice`() async throws {
        try write([
            line(.some(.some("gemini-3.8-flash-high")), at: today(at: 9, minute: 15), input: 100, output: 40),
            line(.none, at: today(at: 10, minute: 10), input: 11, output: 3),
        ])
        let store = try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
        let old = try definitionWithoutModel(try definition())
        let new = try definition()

        let oldLog = log(old, store: store)
        let oldHours = await oldLog.hoursOfToday()
        #expect(hour(oldHours, startingAt: 9).byModel == ["": 140])
        #expect(hour(oldHours, startingAt: 10).byModel == ["": 14])

        let newLog = log(new, store: store)
        #expect(newLog.fingerprint != oldLog.fingerprint)
        let newHours = await newLog.hoursOfToday()
        #expect(hour(newHours, startingAt: 9).byModel == ["gemini-3.8-flash-high": 140])
        #expect(hour(newHours, startingAt: 10).byModel == ["": 14])
        #expect(newHours.reduce(0) { $0 + $1.total } == 154)

        let reread = await newLog.hoursOfToday()
        #expect(hour(reread, startingAt: 9).byModel == ["gemini-3.8-flash-high": 140])
    }

    @Test func `should keep the usage of a session file gone from disk, unnamed, until that file is back`() async throws {
        let keptSession = [
            line(.some(.some("gemini-3.8-flash-high")), at: today(at: 9, minute: 15), input: 100, output: 40, cacheRead: 7),
            line(.some(.some("gemini-4-hydrogen-high")), at: today(at: 9, minute: 45), input: 5, output: 1),
        ]
        let goneSession = [
            line(.some(.some("gemini-3.8-flash-high")), at: today(at: 10, minute: 30), input: 11, output: 3, cacheRead: 2),
        ]
        try write(keptSession, session: "sess-a")
        try write(goneSession, session: "sess-b")
        let store = try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
        let old = try definitionWithoutModel(try definition())
        let new = try definition()

        // v0.4.3 read both files into its own key, naming no model.
        let oldHours = await log(old, store: store).hoursOfToday()
        #expect(hour(oldHours, startingAt: 9).byModel == ["": 146])
        #expect(hour(oldHours, startingAt: 10).byModel == ["": 14])

        // The CLI cleans up a session: its file is gone before the new reading.
        try remove(session: "sess-b")

        let history = UsageHistory(log: log(new, store: store))
        await history.read()
        let first = history.todayHours
        // The file still on disk is read again and names both its models.
        #expect(hour(first, startingAt: 9).byModel == ["gemini-3.8-flash-high": 140, "gemini-4-hydrogen-high": 6])
        // The gone file's usage stays, unnamed — its model is never inferred.
        #expect(hour(first, startingAt: 10).byModel == ["": 14])
        #expect(first.reduce(0) { $0 + $1.total } == 160)

        // Reading again adds nothing.
        await history.read()
        #expect(history.todayHours == first)

        // The same session file comes back: its own lines answer, counted once.
        try write(goneSession, session: "sess-b")
        await history.read()
        let back = history.todayHours
        #expect(hour(back, startingAt: 10).byModel == ["gemini-3.8-flash-high": 14])
        #expect(back.reduce(0) { $0 + $1.total } == 160)

        // Switching back to the old reading, and to the new one again, adds nothing.
        let oldAgain = await log(old, store: store).hoursOfToday()
        #expect(oldAgain.reduce(0) { $0 + $1.total } == 160)
        await history.read()
        #expect(history.todayHours.reduce(0) { $0 + $1.total } == 160)
    }

    /// The previous build settled a closed day from the rows it had, then the
    /// file came back at the same path with its real record. The store merges
    /// the file, but no day can stay settled while an earlier reading can
    /// still answer for a file: the day is summed again from the store.
    @Test func `should sum a recovered file's closed day again instead of reusing the day kept for it`() async throws {
        final class Shelf: LedgerStore, @unchecked Sendable {
            var pages: [String: LedgerPage] = [:]
            func load(_ key: String) -> LedgerPage? { pages[key] }
            func save(_ page: LedgerPage, for key: String) { pages[key] = page }
        }
        let shelf = Shelf()
        let ledger = DayLedger(store: shelf, key: "antigravity")
        let store = try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
        let old = try definitionWithoutModel(try definition())
        let new = try definition()
        let closedDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
        func stat(of days: Quotas.Days) -> DailyUsageStat? {
            days.stats.first { calendar.isDate($0.date, inSameDayAs: closedDay) }
        }

        // v0.4.3 read this session naming no model: 16,048 tokens on the closed day.
        try write([line(.some(.some("gemini-3.8-flash-high")), at: yesterday(at: 12), input: 16_000, output: 48)],
                  session: "sess-a")
        _ = await UsageHistory(log: log(old, store: store), ledger: ledger)
            .days(in: .last(2, endingOn: now, calendar: calendar))

        // The CLI removes it before the new reading: the earlier read's day
        // still answers for the file, unnamed.
        try remove(session: "sess-a")
        let newLog = log(new, store: store)
        let carried = await UsageHistory(log: newLog, ledger: ledger)
            .days(in: .last(2, endingOn: now, calendar: calendar))
        let settled = try #require(stat(of: carried))
        #expect(settled.totalTokens == 16_048)
        #expect(settled.lines.map(\.model) == [""])

        // The build before this one kept every closed day of the month once it
        // closed. Seed the page it left, so a read that trusted it would still
        // answer 16,048 for the recovered day.
        var page: [String: DailyUsageStat] = [:]
        for daysAgo in 1...29 {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let name = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            page[name] = daysAgo == 1
                ? settled
                : DailyUsageStat(date: day, totalCost: 0, totalTokens: 0, workingTime: 0, sessionCount: 0)
        }
        shelf.save(LedgerPage(fingerprint: newLog.fingerprint, days: page), for: "antigravity")

        // The same path comes back with its real record: 123, named.
        try write([line(.some(.some("gemini-3.8-flash-high")), at: yesterday(at: 12), input: 120, output: 3)],
                  session: "sess-a")
        let history = UsageHistory(log: log(new, store: store), ledger: ledger)
        await history.read()
        let month = try #require(history.lastThirtyDays)
        let recovered = try #require(stat(of: month))
        #expect(recovered.totalTokens == 123)
        #expect(recovered.lines.map(\.model) == ["gemini-3.8-flash-high"])
        #expect(month.stats.reduce(0) { $0 + $1.totalTokens } == 123)

        // A second read, and opening the app again, keep the day as it is.
        await history.read()
        #expect(history.lastThirtyDays == month)
        let reopened = UsageHistory(log: log(new, store: store), ledger: ledger)
        await reopened.read()
        #expect(reopened.lastThirtyDays == month)
    }

    @Test func `should keep a closed day under the definition that summed it`() async throws {
        final class Shelf: LedgerStore, @unchecked Sendable {
            var pages: [String: LedgerPage] = [:]
            func load(_ key: String) -> LedgerPage? { pages[key] }
            func save(_ page: LedgerPage, for key: String) { pages[key] = page }
        }
        try write([
            line(.some(.some("gemini-3.8-flash-high")), at: yesterday(at: 12), input: 100, output: 40),
        ])
        let shelf = Shelf()
        let old = try definitionWithoutModel(try definition())
        let new = try definition()

        let oldHistory = UsageHistory(log: log(old), ledger: DayLedger(store: shelf, key: "antigravity"))
        let oldDays = await oldHistory.days(in: .last(2, endingOn: now, calendar: calendar))
        #expect(oldDays.stats[0].lines.map(\.model) == [""])
        #expect(shelf.pages["antigravity"] != nil)

        let newHistory = UsageHistory(log: log(new), ledger: DayLedger(store: shelf, key: "antigravity"))
        let newDays = await newHistory.days(in: .last(2, endingOn: now, calendar: calendar))
        #expect(newDays.stats[0].lines.map(\.model) == ["gemini-3.8-flash-high"])
        #expect(newDays.stats[0].totalTokens == 140)
    }
}
