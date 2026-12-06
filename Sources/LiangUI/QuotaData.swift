import Foundation
import Observation
import Quotas

// What the quota views draw, and how they are told about it.
//
// The views here read nothing themselves: no file, no credential, no network.
// An app hands them a `QuotaDataSource` (rows it has already read, in
// whatever way it likes: Liang's own providers, a service, made-up numbers)
// and, for the floating rings, a `QuotaRingState` and `QuotaRingActions`.

/// Why a refresh failed and its last successful figures are now stale.
public enum QuotaRefreshFailure: String, Sendable, Equatable {
    case rateLimited
    case timeout
    case network
    case decoding
    case credentials
    case other
    /// Not a failure: the figures came back from the disk at a cold start
    /// and no refresh has confirmed them yet.
    case restored

    public var title: String {
        switch self {
        case .rateLimited: "请求被限流"
        case .timeout: "请求超时"
        case .network: "网络错误"
        case .decoding: "数据解析失败"
        case .credentials: "钥匙串或登录凭证不可用"
        case .other: "刷新失败"
        case .restored: "启动恢复，待刷新确认"
        }
    }
}

/// The last successful read and the failure that made it stale.
public struct QuotaStaleness: Sendable, Equatable {
    public var reason: QuotaRefreshFailure
    public var lastSuccessAt: Date

    public init(reason: QuotaRefreshFailure, lastSuccessAt: Date) {
        self.reason = reason
        self.lastSuccessAt = lastSuccessAt
    }
}

/// One source — Claude, Codex, a plan in the Other group — as the views show it.
public struct QuotaRow: Identifiable, Sendable {
    public let id: String
    public var snapshot: UsageSnapshot?
    public var error: String?
    /// Set when a failed refresh — or a cold start that has only the disk
    /// keep — is showing the last successful snapshot.
    public var staleness: QuotaStaleness?
    /// The source's own sign-in is missing or has expired.
    public var needsSignIn = false
    /// Found on this Mac: signed in or keyed, or with usage kept in its
    /// logs — a colleague's Grok shows its tokens even with no quota to
    /// read. Unknown until the first refresh.
    public var available = false
    /// Usage may exist on disk even when no quota credential is configured.
    public var quotaUnavailable = false
    /// Read for its history alone: no quota is ever asked for, so a card
    /// without a snapshot is settled, not still reading.
    public var isUsageOnly = false
    /// Today's increment: fresh input + output + cache writes.
    public var today: Int?
    /// The last 30 days, oldest first.
    public var days: [DailyUsageStat] = []
    /// The last year, oldest first — read once the full board is shown.
    public var year: [DailyUsageStat] = []
    /// Today by the hour from midnight, by model, oldest first.
    public var hours: [HourlyUsage] = []
    /// Retained for source compatibility. Detail cards always use model colors.
    public var colorsByModel = false

    public init(id: String) { self.id = id }

    /// The quota with the most used, the one a ring draws.
    public var tightest: UsageQuota? { tightest(at: Date()) }

    func tightest(at now: Date) -> UsageQuota? {
        meteredQuotas(at: now).min { $0.percentRemaining < $1.percentRemaining }
    }

    func meteredQuotas(at now: Date = Date()) -> [UsageQuota] {
        snapshot?.quotas.filter { !$0.isBalance } ?? []
    }

    /// Whether a failed refresh — or a cold start that has only the disk
    /// keep — is showing these figures, or they are older than six hours.
    public var isStale: Bool { isStale(at: Date()) }

    /// Evaluates staleness at a caller-supplied time, for an injected clock.
    public func isStale(at now: Date) -> Bool {
        staleness != nil || (snapshot.map { now.timeIntervalSince($0.capturedAt) > 6 * 3600 } ?? false)
    }

    /// A balance with no ceiling — a pay-as-you-go source's money left.
    public var balance: UsageQuota? { snapshot?.quotas.first { $0.isBalance } }
}

/// The shared plan shown alongside a source's own quotas.
public struct QuotaPlan: Sendable {
    public var title: String
    public private(set) var quotas: [UsageQuota]
    /// The plan's meter, for single-meter clients.
    public var quota: UsageQuota? {
        get { quotas.first }
        set { quotas = newValue.map { [$0] } ?? [] }
    }
    /// What the card says when the plan is unknown.
    public var unknown: String
    /// One short line for the hover.
    public var hover: String
    /// Used / cap, in the plan's currency, for under the bar.
    public var spent: String?
    /// The plan's figures are old (see `QuotaRow.isStale`).
    public var isStale: Bool
    public var capturedAt: Date?
    public var staleness: QuotaStaleness?

    public init(title: String, quota: UsageQuota?, unknown: String, hover: String, spent: String? = nil,
                isStale: Bool = false, capturedAt: Date? = nil, staleness: QuotaStaleness? = nil) {
        self.title = title
        self.quotas = quota.map { [$0] } ?? []
        self.unknown = unknown
        self.hover = hover
        self.spent = spent
        self.isStale = isStale
        self.capturedAt = capturedAt
        self.staleness = staleness
    }

    var staleHelp: String? {
        guard isStale && !quotas.isEmpty else { return nil }
        return QuotaText.staleHelp(staleness: staleness, capturedAt: capturedAt)
    }
}

/// Where the views get their rows. Conform with an `@Observable` class and the
/// views redraw when the rows change.
@MainActor
public protocol QuotaDataSource: AnyObject {
    /// Every row the app reads, shown or not.
    var rows: [QuotaRow] { get }
    /// The time used to evaluate which quota can drive the summary water level.
    var quotaDisplayTime: Date { get }
    /// The person's own sources worth a ring, top to bottom.
    var shownPersonal: [QuotaRow] { get }
    /// Whether the Other group has a ring at all.
    var showsOther: Bool { get }
    /// The Other group's plans, one section each in its card.
    var otherRows: [QuotaRow] { get }
    /// The Other group's quota with the most used — what its ring draws.
    var otherTightest: UsageQuota? { get }
    /// Why the Other group's ring figures are old, when they are (see `QuotaRow.isStale`).
    var otherStaleness: QuotaStaleness? { get }
    /// Whether the quota the Other group's ring draws is old.
    var otherIsStale: Bool { get }
    /// When the quota the Other group's ring draws was captured.
    var otherCapturedAt: Date? { get }
    /// Whether any source the rings and summaries draw is reading old
    /// figures — the panel and board headers carry the mark when it is.
    var anyShownStale: Bool { get }
    /// Every stale shown source's explanation, one line each; `nil` when
    /// everything shown is fresh.
    var shownStaleHelp: String? { get }
    /// The quota with the least left anywhere.
    var tightest: UsageQuota? { get }
    /// The row whose quota `tightest` is — the one the summary water level
    /// and the menu bar mark draw, whose staleness theirs must answer to.
    /// `nil` when `tightest` itself is `nil`.
    var tightestRow: QuotaRow? { get }
    var lastRefresh: Date? { get }
    var isRefreshing: Bool { get }
    /// Whether the year behind the full board has been read.
    var wantsYear: Bool { get }
    /// The plan a source spends, when it has one. Defaults to none.
    func plan(for id: String) -> QuotaPlan?
    func refresh() async
    /// Asks the source to read the last year, which the full board needs.
    func showYear() async
}

extension QuotaDataSource {
    public func plan(for id: String) -> QuotaPlan? { nil }
    public var quotaDisplayTime: Date { Date() }

    /// The plan a row's ring, line and card show beside its own quotas.
    func displayPlan(for row: QuotaRow) -> QuotaPlan? { plan(for: row.id) }

    public var otherStaleness: QuotaStaleness? {
        let row = otherRows.filter { $0.tightest != nil }
            .min { ($0.tightest?.percentRemaining ?? 100) < ($1.tightest?.percentRemaining ?? 100) }
        return row?.staleness
    }
    public var otherIsStale: Bool {
        let row = otherRows.filter { $0.tightest != nil }
            .min { ($0.tightest?.percentRemaining ?? 100) < ($1.tightest?.percentRemaining ?? 100) }
        return row.map(\.isStale) ?? false
    }
    /// When the quota the Other group's ring draws was captured.
    public var otherCapturedAt: Date? {
        let row = otherRows.filter { $0.tightest != nil }
            .min { ($0.tightest?.percentRemaining ?? 100) < ($1.tightest?.percentRemaining ?? 100) }
        return row?.snapshot?.capturedAt
    }
    /// The row the summary water level draws — every row competes here,
    /// including one without a ring of its own: its quota can be the
    /// tightest of all, and a level it decides must say so when its
    /// figures go old.
    public var tightestRow: QuotaRow? {
        let now = quotaDisplayTime
        return rows.compactMap { row in row.tightest(at: now).map { (row, $0.percentRemaining) } }
            .min { $0.1 < $1.1 }?.0
    }
    public var tightest: UsageQuota? { tightestRow?.tightest(at: quotaDisplayTime) }
    /// Any shown source reading old figures: the personal rings', the
    /// Other group's, the plan a ring spends in place of its own quota — and
    /// the row behind the summary water level, whoever it is.
    public var anyShownStale: Bool {
        shownPersonal.contains { $0.isStale }
            || (showsOther && otherIsStale)
            || shownPersonal.contains { plan(for: $0.id)?.isStale == true }
            || (tightestRow?.isStale ?? false)
    }
    /// One line per stale shown source: its name and what its own row says.
    public var shownStaleHelp: String? {
        var lines: [String] = []
        for row in shownPersonal where row.isStale {
            lines.append("\(Theme.source(row.id).name)：\(QuotaText.staleHelp(of: row) ?? "数据过时")")
        }
        // A ring that draws a plan beside its own quotas: the plan's
        // figures, the plan's explanation.
        for row in shownPersonal {
            guard let plan = plan(for: row.id), plan.isStale, let why = plan.staleHelp else { continue }
            let line = "\(Theme.source(row.id).name)：\(why)"
            if !lines.contains(line) { lines.append(line) }
        }
        if showsOther, otherIsStale {
            let why = QuotaText.staleHelp(staleness: otherStaleness, capturedAt: otherCapturedAt)
            lines.append("其他：\(why ?? "数据过时")")
        }
        // The summary water level follows the tightest row anywhere, so its
        // being old is the panel's and the board's news too.
        if let row = tightestRow, let why = QuotaText.staleHelp(of: row) {
            let line = "\(Theme.source(row.id).name)：\(why)"
            if !lines.contains(line) { lines.append(line) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// What the rings show right now: which one is hovered or open, and how they
/// are laid out. An `@Observable` class conforms with the members it already has.
@MainActor
public protocol QuotaRingState: AnyObject {
    /// The ring under the mouse: a source id or `"other"`.
    var hover: String? { get set }
    /// The ring whose card is open.
    var open: String? { get set }
    /// Rings with their numbers beside them, or rings alone.
    var numbers: Bool { get set }
    /// Rings stacked top to bottom, or laid left to right.
    var vertical: Bool { get }
}

/// What the rings and cards ask the app to do.
@MainActor
public protocol QuotaRingActions: AnyObject {
    func hover(_ id: String, _ inside: Bool)
    /// A ring was pressed: open its card, or close it if it is open.
    func toggle(_ id: String)
    func close()
    /// The card's 完整看板 button.
    func showFull()
}

/// Tokens added up across hours or days, the figures a summary shows.
public struct UsageTotals: Sendable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0
    /// Only priced usage counts; `nil` when none is.
    public var cost: Decimal?
    /// Models the price files don't know yet, priced at a fallback.
    public var guessedModels: Set<String> = []
    /// Models whose cost was priced from a price file rather than written by the log.
    public var estimatedModels: Set<String> = []

    public init() {}

    /// Whether the cost is an estimate, wholly or in part: any priced model in it.
    /// A cost the logs wrote themselves is the amount charged, and reads as one.
    public var isEstimate: Bool { !estimatedModels.isEmpty }

    public mutating func add(_ hour: HourlyUsage) {
        input += hour.input
        output += hour.output
        cacheWrite += hour.cacheWrite
        cacheRead += hour.cacheRead
        if let price = hour.cost { cost = (cost ?? 0) + price }
        guessedModels.formUnion(hour.guessedModels)
        estimatedModels.formUnion(hour.estimatedModels)
    }

    public mutating func add(_ day: DailyUsageStat) {
        input += day.inputTokens
        output += day.outputTokens
        cacheWrite += day.cacheCreationTokens
        cacheRead += day.cacheReadTokens
        if day.totalCost > 0 { cost = (cost ?? 0) + day.totalCost }
        guessedModels.formUnion(day.guessedModels)
        estimatedModels.formUnion(day.estimatedModels)
    }
}
