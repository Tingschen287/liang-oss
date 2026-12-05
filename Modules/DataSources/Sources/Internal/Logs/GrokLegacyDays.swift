import Foundation
import Quotas

/// Explicit imports still write under the v0.6.0 read key. The store captures
/// the original rows of each imported path once, atomically with its first
/// replacement. This makes the net change replayable without editing the
/// user's only copy of a closed day.
struct GrokLegacyImports: Sendable {
    let store: LogStore
    let key: String
    var beforeKey: String { "grok-before-import:" + key }
}

enum GrokLegacyDays {
    /// Return only the days whose old rows cannot reconstruct the closed day.
    /// All other days retain their timestamps for session-gap aggregation.
    static func fallback(for archived: [Date: DailyUsageStat], records: [LogRecord],
                         imports: GrokLegacyImports?, calendar: Calendar, gap: Double?) -> [Date: DailyUsageStat] {
        guard !archived.isEmpty else { return [:] }
        func grouped(_ rows: [LogRecord]) -> [Date: [LogRecord]] {
            Dictionary(grouping: rows) { calendar.startOfDay(for: $0.at) }
        }
        func stat(_ rows: [LogRecord]?, on date: Date) -> DailyUsageStat {
            DayAggregator.stat(rows ?? [], on: date, sessionGap: gap, prices: nil, servedLocally: false)
        }

        let available = grouped(records)
        var before: [Date: [LogRecord]] = [:], after: [Date: [LogRecord]] = [:]
        if let imports, imports.store.hasFiles(key: imports.beforeKey) {
            // Deduplicate before cutting by date: a replacement may move an
            // event across midnight. Neither side includes unfinished lines.
            let store = imports.store
            before = grouped(LogRecord.deduplicated(store.records(key: imports.beforeKey, since: .distantPast,
                                                                  carryingOver: imports.key, inPathOrder: true)))
            after = grouped(LogRecord.deduplicated(store.records(key: imports.key, since: .distantPast)))
        }

        var fallback: [Date: DailyUsageStat] = [:]
        for (date, closed) in archived {
            let adjusted = adjusted(closed, on: date, from: stat(before[date], on: date), to: stat(after[date], on: date))
            let detail = stat(available[date], on: date)
            if detail.spend != adjusted.spend || ModelUsageLine.summed(detail.lines) != ModelUsageLine.summed(adjusted.lines) {
                fallback[date] = adjusted
            }
        }
        return fallback
    }

    // 'date' is the current calendar's midnight for the page's YYYY-MM-DD
    // key. The archived Date can be midnight in a different time zone.
    private static func adjusted(_ day: DailyUsageStat, on date: Date, from before: DailyUsageStat,
                                 to after: DailyUsageStat) -> DailyUsageStat {
        let spend = day.spend + (after.spend - before.spend)
        var lines = day.lines
        if before.lines != after.lines {
            let removed = before.lines.map { ModelUsageLine(model: $0.model, spend: .none - $0.spend) }
            lines = ModelUsageLine.summed(lines + removed + after.lines).filter { $0.spend != .none }
        }
        return DailyUsageStat(date: date, totalCost: spend.cost, totalTokens: spend.totalTokens,
                              workingTime: max(0, day.workingTime + after.workingTime - before.workingTime),
                              sessionCount: max(0, day.sessionCount + after.sessionCount - before.sessionCount),
                              inputTokens: spend.inputTokens, outputTokens: spend.outputTokens,
                              cacheCreationTokens: spend.cacheCreationTokens, cacheReadTokens: spend.cacheReadTokens,
                              cachedSavings: day.cachedSavings, lines: lines, projects: day.projects,
                              guessedModels: day.guessedModels, estimatedModels: day.estimatedModels)
    }
}
