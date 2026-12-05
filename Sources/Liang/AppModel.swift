import Foundation
import LiangCore
import LiangUI
import Observation
import Quotas

/// Everything the menu bar and the panel show: each source's latest snapshot and
/// usage, refreshed in the background.
@MainActor
@Observable
final class AppModel: QuotaDataSource {
    /// Display ordering is shared with the model used by embedded clients.
    static let openCodeId = QuotaModel.openCodeId
    static let personal = QuotaModel.personal
    nonisolated static let other = QuotaModel.other
    static let refreshInterval: TimeInterval = 180

    typealias Row = QuotaRow
    private let core: QuotaModel
    private let now: () -> Date

    var rows: [Row] { core.rows }
    var quotaDisplayTime: Date { now() }
    var lastRefresh: Date? { core.lastRefresh }
    var lastAttempt: Date? { core.lastAttempt }
    var isRefreshing: Bool { core.isRefreshing }
    var wantsYear: Bool { core.wantsYear }

    convenience init(snapshots: LastSuccessfulSnapshots = LastSuccessfulSnapshots()) {
        self.init(core: QuotaModel(snapshots: snapshots))
    }

    init(core: QuotaModel, now: @escaping () -> Date = { Date() }) {
        self.core = core
        self.now = now
    }

    /// Today's increment over every source.
    var todayTotal: Int { rows.compactMap(\.today).reduce(0, +) }


    var personalRows: [Row] { rows.filter { Self.personal.contains($0.id) } }

    /// The person's sources found on this Mac — a colleague's install shows
    /// only the agents they use.
    var shownPersonal: [Row] { personalRows.filter(\.available) }

    /// Whether any of the Other group's plans is keyed here; otherwise the group,
    /// and everything about it, stays out of sight.
    var showsOther: Bool { !PromoRender.hidesPrivate && otherRows.contains { $0.available } }

    /// The capsule's rings in order: each shown source, then the Other group.
    var capsule: [String] { shownPersonal.map(\.id) + (showsOther ? ["other"] : []) }

    /// Every source's hours today added together, oldest first.
    var dayHours: [HourlyUsage] {
        let sources = rows.filter { !$0.hours.isEmpty }
        guard let first = sources.first else { return [] }
        return first.hours.indices.map { index in
            var hour = HourlyUsage(start: first.hours[index].start)
            for row in sources where index < row.hours.count { hour.merge(row.hours[index]) }
            return hour
        }
    }

    /// Per hour of today, each source's increment — the panel's bars.
    var hoursBySource: [[(id: String, tokens: Int)]] {
        let sources = rows.filter { !$0.hours.isEmpty }
        let count = sources.map(\.hours.count).max() ?? 0
        return (0..<count).map { index in sources.compactMap { row in
            index < row.hours.count && row.hours[index].total > 0 ? (row.id, row.hours[index].total) : nil
        } }
    }
    var otherRows: [Row] { rows.filter(\.isOther) }

    /// The Other group's share quota with the most used — what its ring draws.
    var otherTightest: UsageQuota? {
        otherRows.compactMap(\.tightest).min { $0.percentRemaining < $1.percentRemaining }
    }

    /// The panel's three spans.
    enum Span: String, CaseIterable {
        case day, week, total

        var title: String {
            switch self {
            case .day: "今天"
            case .week: "周"
            case .total: "累计"
            }
        }
    }

    /// One bar of the panel's chart: each source's increment in it.
    struct Column {
        let label: String
        let parts: [(id: String, tokens: Int)]
        var total: Int { parts.reduce(0) { $0 + $1.tokens } }
    }

    /// A span over every source: its figures, its bars, and the ends of the axis.
    struct Summary {
        let title: String
        var totals = UsageTotals()
        var columns: [Column] = []
        var first = ""
        var last = ""
    }

    /// `nil` while the total's year is still being read.
    func summary(_ span: Span) -> Summary? {
        switch span {
        case .day:
            var summary = Summary(title: "今天 · 全部来源")
            for hour in dayHours { summary.totals.add(hour) }
            summary.columns = zip(dayHours, hoursBySource).map { Column(label: QuotaText.hourRange($0.start), parts: $1) }
            summary.first = dayHours.first.map { QuotaText.hourLabel($0.start) } ?? ""
            summary.last = "24:00"
            return summary
        case .week:
            var summary = Summary(title: "近 7 天 · 全部来源")
            let week = rows.map { ($0.id, Array($0.days.suffix(7))) }
            let dates = week.map(\.1).max { $0.count < $1.count }?.map(\.date) ?? []
            summary.columns = dates.indices.map { index in
                Column(label: Self.dayLabel(dates[index]), parts: week.compactMap { id, days in
                    guard index < days.count else { return nil }
                    summary.totals.add(days[index])
                    let tokens = Self.increment(days[index])
                    return tokens > 0 ? (id, tokens) : nil
                })
            }
            summary.first = dates.first.map(Self.shortDay) ?? ""
            summary.last = "今天"
            return summary
        case .total:
            let year = rows.filter { !$0.year.isEmpty }
            guard wantsYear, !year.isEmpty else { return nil }
            let calendar = Calendar.current
            var months: [Date: [String: Int]] = [:]
            var since: Date?
            var summary = Summary(title: "")
            for row in year {
                for day in row.year where Self.increment(day) > 0 || day.cacheReadTokens > 0 {
                    summary.totals.add(day)
                    since = min(since ?? day.date, day.date)
                    let month = calendar.dateInterval(of: .month, for: day.date)!.start
                    months[month, default: [:]][row.id, default: 0] += Self.increment(day)
                }
            }
            let lineup = rows.map(\.id)
            summary.columns = months.keys.sorted().map { month in
                Column(label: Self.monthLabel(month), parts: lineup.compactMap { id in
                    months[month]?[id].flatMap { $0 > 0 ? (id, $0) : nil }
                })
            }
            return Summary(title: "累计 · 自 " + (since.map(Self.shortDay) ?? "—"), totals: summary.totals,
                           columns: summary.columns, first: summary.columns.first?.label ?? "", last: "本月")
        }
    }

    private static func dayLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d EEE"
        return formatter.string(from: date)
    }

    private static func shortDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }

    private static func monthLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "M 月" : "yyyy 年 M 月"
        return formatter.string(from: date)
    }

    func start() {
        Task { await core.refresh() }
        Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.core.refresh() }
        }
    }

    func refresh() async { await core.refresh(manual: true) }

    func refreshAutomatically() async { await core.refresh() }

    func showYear() async { await core.showYear() }

    private static func increment(_ day: DailyUsageStat) -> Int {
        day.inputTokens + day.outputTokens + day.cacheCreationTokens
    }
}

extension QuotaRow {
    var isOther: Bool { AppModel.other.contains(id) }
}

extension AppModel {
    /// A model holding made-up rows, for `LIANG_RENDER_SYNTHETIC`. Starts no refresh.
    static func synthetic(rows made: [QuotaRow]) -> AppModel {
        AppModel(core: QuotaModel(syntheticRows: made, lastRefresh: Date().addingTimeInterval(-120), wantsYear: true))
    }
}
