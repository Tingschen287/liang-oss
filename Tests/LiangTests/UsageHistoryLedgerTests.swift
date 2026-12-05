import DataSources
import Foundation
import Providers
import Quotas
import Testing

/// Kept days are a cache of the summing. Only a log that carries an earlier
/// reading over — its rows can answer for a file gone from disk — is summed
/// again every time; every other log still answers a closed day from the ledger.
@MainActor
@Suite
struct UsageHistoryLedgerTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func write(_ daysAgo: Int, tokens: Int) throws {
        let dir = home.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let calendar = DataSources.calendar()
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date()))!
        let line = #"{"at":\#(day.addingTimeInterval(43_200).timeIntervalSince1970),"tokens":\#(tokens)}"#
        try line.write(to: dir.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)
    }

    @Test func `should still keep a closed day from the ledger for a log that carries nothing over`() async throws {
        try write(3, tokens: 14)
        let definition = UsageLog.Definition(records: UsageLog.Records(
            files: "~/logs/*.jsonl", at: "$.at", tokens: UsageLog.Tokens(total: "$.tokens")))
        let log = DataSources.makeUsageLog(definition, environment: { _ in nil }, homeDirectory: home)
        let calendar = DataSources.calendar()
        let midnight = calendar.startOfDay(for: Date())
        var days: [String: DailyUsageStat] = [:]
        for daysAgo in 1...3 {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: midnight)!
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let name = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            days[name] = DailyUsageStat(date: day, totalCost: 0, totalTokens: 99, workingTime: 0, sessionCount: 1)
        }
        let shelf = MemoryShelf()
        shelf.save(LedgerPage(fingerprint: log.fingerprint, days: days), for: "acme")

        let read = await UsageHistory(log: log, ledger: DayLedger(store: shelf, key: "acme"))
            .days(in: .last(4, endingOn: Date(), calendar: calendar))

        #expect(read.stats.first?.totalTokens == 99, "the log's own 14 must not replace the settled day")
    }
}

/// Kept days in memory, by key.
private final class MemoryShelf: LedgerStore, @unchecked Sendable {
    private var pages: [String: LedgerPage] = [:]
    func load(_ key: String) -> LedgerPage? { pages[key] }
    func save(_ page: LedgerPage, for key: String) { pages[key] = page }
}
