import Foundation
import Quotas

/// The full window's figures over one range: the totals, each source's days
/// for its heatmap, and the rankings — all added up from the year the rows
/// already hold, never read again.
struct Dashboard {
    enum Range: String, CaseIterable {
        case quarter, half, year, all

        var title: String {
            switch self {
            case .quarter: "3 月"
            case .half: "半年"
            case .year: "一年"
            case .all: "全部"
            }
        }

        /// Days back from today; `nil` from the first day anything was used.
        var days: Int? {
            switch self {
            case .quarter: 91
            case .half: 182
            case .year: 365
            case .all: nil
            }
        }
    }

    /// One heatmap: a source's days, or every source's added together.
    struct Lane: Identifiable {
        let id: String
        /// One per date of the range, `nil` where the source used nothing.
        let days: [DailyUsageStat?]
        let total: Int
        let activeDays: Int
        /// `nil` when the source has no price list.
        let cost: Decimal?
        /// Each date's shade, 0 for nothing, then 1–4 by the lane's own quartiles.
        let levels: [Int]
        /// Any day of the lane priced from a price file — the cost is partly an estimate.
        var estimated = false
    }

    /// One line of a ranking.
    struct Entry: Identifiable {
        let id: String
        let name: String
        /// The source it came from — its color and logo; `nil` for a project.
        let source: String?
        let tokens: Int
        let cost: Decimal?
        /// Priced at a price file's fallback — the cost is a guess.
        var guessed = false
        /// Priced from a price file, not written by the log — the cost is an estimate.
        var estimated = false
    }

    let range: Range
    /// Every date of the range, oldest first, ending today.
    let dates: [Date]
    var totals = UsageTotals()
    /// Every source together first, then each source by what it used.
    var lanes: [Lane] = []
    var models: [Entry] = []
    var projects: [Entry] = []
    var sources: [Entry] = []
    /// What no project names — usage from logs that keep no working directory.
    var unnamed = 0

    static let calendar: Calendar = {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }()

    init(rows: [QuotaRow], range: Range, now: Date = Date()) {
        self.range = range
        let calendar = Self.calendar
        let today = calendar.startOfDay(for: now)
        let used = rows.flatMap(\.year).filter { Self.increment($0) > 0 || $0.cacheReadTokens > 0 }
        let first = range.days.map { calendar.date(byAdding: .day, value: 1 - $0, to: today)! }
            ?? used.map(\.date).min().map { calendar.startOfDay(for: $0) } ?? today
        dates = stride(from: 0, through: calendar.dateComponents([.day], from: first, to: today).day ?? 0, by: 1)
            .map { calendar.date(byAdding: .day, value: $0, to: first)! }
        let index = Dictionary(uniqueKeysWithValues: dates.enumerated().map { ($1, $0) })

        var models: [String: (tokens: Int, cost: Decimal, by: [String: Int], guessed: Bool, estimated: Bool)] = [:]
        var projects: [String: (tokens: Int, cost: Decimal, estimated: Bool)] = [:]
        var named = 0
        var everyDay = [DailyUsageStat?](repeating: nil, count: dates.count)
        for row in rows {
            var days = [DailyUsageStat?](repeating: nil, count: dates.count)
            for day in row.year {
                guard let at = index[calendar.startOfDay(for: day.date)], !day.isEmpty else { continue }
                days[at] = day
                everyDay[at] = everyDay[at].map { Self.sum($0, day) } ?? day
                totals.add(day)
                for line in day.lines {
                    let tokens = Self.increment(line.spend)
                    var entry = models[line.model, default: (0, 0, [:], false, false)]
                    entry.tokens += tokens
                    entry.cost += line.spend.cost
                    entry.by[row.id, default: 0] += tokens
                    entry.guessed = entry.guessed || day.guessedModels.contains(line.model)
                    entry.estimated = entry.estimated || day.estimatedModels.contains(line.model)
                    models[line.model] = entry
                }
                for line in day.projects {
                    let tokens = Self.increment(line.spend)
                    projects[line.project, default: (0, 0, false)].tokens += tokens
                    projects[line.project, default: (0, 0, false)].cost += line.spend.cost
                    // A project's lines don't say which model they came from; a day that
                    // priced any model from a price file makes its cost an estimate.
                    projects[line.project, default: (0, 0, false)].estimated = projects[line.project, default: (0, 0, false)].estimated || !day.estimatedModels.isEmpty
                    named += tokens
                }
            }
            let lane = Self.lane(row.id, days)
            if lane.total > 0 { lanes.append(lane) }
        }
        lanes.sort { $0.total > $1.total }
        let all = Self.lane("all", everyDay)
        if all.total > 0 { lanes.insert(all, at: 0) }
        unnamed = max(0, all.total - named)

        self.models = Self.top(models.map { name, entry in
            Entry(id: name, name: name.isEmpty ? "未标明的模型" : name,
                  source: entry.by.max { $0.value < $1.value }?.key,
                  tokens: entry.tokens, cost: entry.cost > 0 ? entry.cost : nil, guessed: entry.guessed,
                  estimated: entry.estimated)
        })
        self.projects = Self.top(projects.map { name, entry in
            Entry(id: name, name: name, source: nil, tokens: entry.tokens, cost: entry.cost > 0 ? entry.cost : nil,
                  estimated: entry.estimated)
        })
        sources = lanes.dropFirst().map { lane in
            Entry(id: lane.id, name: Theme.source(lane.id).name, source: lane.id, tokens: lane.total, cost: lane.cost,
                  estimated: lane.estimated)
        }
    }

    var first: Date? { dates.first }

    /// The first nine by tokens, then the rest as one line.
    private static func top(_ entries: [Entry]) -> [Entry] {
        let sorted = entries.filter { $0.tokens > 0 }.sorted { $0.tokens > $1.tokens }
        guard sorted.count > 10 else { return sorted }
        let rest = sorted.dropFirst(9)
        let cost = rest.compactMap(\.cost).reduce(0, +)
        return Array(sorted.prefix(9)) + [Entry(id: "\u{0}rest", name: "其他", source: nil,
                                                 tokens: rest.reduce(0) { $0 + $1.tokens }, cost: cost > 0 ? cost : nil,
                                                 estimated: rest.contains { $0.estimated })]
    }

    private static func lane(_ id: String, _ days: [DailyUsageStat?]) -> Lane {
        let values = days.map { $0.map(increment) ?? 0 }
        let used = values.filter { $0 > 0 }.sorted()
        let cuts = used.isEmpty ? [] : [0.25, 0.5, 0.75].map { used[min(used.count - 1, Int(Double(used.count) * $0))] }
        let cost = days.compactMap { $0?.totalCost }.reduce(0, +)
        return Lane(id: id, days: days, total: values.reduce(0, +), activeDays: used.count,
                    cost: cost > 0 ? cost : nil,
                    levels: values.map { value in value == 0 ? 0 : 1 + cuts.filter { value > $0 }.count },
                    estimated: days.contains { !($0?.estimatedModels.isEmpty ?? true) })
    }

    /// Two sources' same day as one — the dates differ only in the hour kept.
    private static func sum(_ lhs: DailyUsageStat, _ rhs: DailyUsageStat) -> DailyUsageStat {
        lhs + DailyUsageStat(date: lhs.date, totalCost: rhs.totalCost, totalTokens: rhs.totalTokens,
                             workingTime: rhs.workingTime, sessionCount: rhs.sessionCount,
                             inputTokens: rhs.inputTokens, outputTokens: rhs.outputTokens,
                             cacheCreationTokens: rhs.cacheCreationTokens, cacheReadTokens: rhs.cacheReadTokens,
                             cachedSavings: rhs.cachedSavings, lines: rhs.lines, projects: rhs.projects,
                             guessedModels: rhs.guessedModels, estimatedModels: rhs.estimatedModels)
    }

    static func increment(_ day: DailyUsageStat) -> Int {
        day.inputTokens + day.outputTokens + day.cacheCreationTokens
    }

    static func increment(_ spend: Spend) -> Int {
        spend.inputTokens + spend.outputTokens + spend.cacheCreationTokens
    }
}
