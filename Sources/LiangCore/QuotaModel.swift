import DataSources
import Foundation
import LiangSupport
import LiangUI
import Observation
import Providers
import Quotas

/// The shared source of Liang's quota rows. It refreshes providers, selects
/// the currently held account's snapshots, and reads local usage history.
///
/// The default initializer uses Liang's production providers and file paths.
/// For offline use, provide explicitly constructed providers, a snapshot store
/// in a temporary directory (or in memory), and a clock. Each `Provider` can
/// use `DataSources.make` with substitute network, keychain, CLI and home
/// directory; its `UsageHistory` can use a separately constructed `UsageLog`.
@MainActor
@Observable
public final class QuotaModel {
    /// The source whose history is shown using model colors.
    public static let openCodeId = "opencode-go"
    public static let kimiId = "kimi"
    /// Personal sources in the order used by Liang.
    public static let personal = ["claude", "codex", "grok", kimiId, "antigravity", openCodeId]
    /// Plans shown together in the Other group.
    nonisolated public static let other = ["grok-team", "kimi-other", "minimax", "zai", "deepseek"]
    /// Quota and usage sources in display order.
    public static let lineup = personal + other
    /// Sources included for usage history only.
    public static let archive = ["claude-code-3p"]
    /// Sources whose history is read without requesting quota.
    public static let usageOnly: Set<String> = [kimiId]

    private typealias Row = QuotaRow

    /// Current rows, in configured order, including recovered stale snapshots.
    public private(set) var rows: [QuotaRow]
    /// The time of the latest pass with at least one successful source.
    public private(set) var lastRefresh: Date?
    /// The time of the latest completed refresh attempt.
    public private(set) var lastAttempt: Date?
    /// Whether a refresh pass is in progress.
    public private(set) var isRefreshing = false
    /// Whether the caller has requested each source's year of history.
    public private(set) var wantsYear = false

    private let providers: [String: Provider]
    private let sourceIDs: [String]
    private let snapshots: LastSuccessfulSnapshots
    private let now: @Sendable () -> Date
    private var refreshing: Task<Void, Never>?
    private var refreshingManually = false
    private var manualRefreshPending = false
    private var nextQuotaAttempt: [String: Date] = [:]

    /// Creates Liang's production source lineup using the existing provider
    /// factory and credential rules. The store may be redirected or disabled.
    /// `now` controls this model's refresh timestamps; the production
    /// providers and histories continue to use their own system clocks.
    public convenience init(snapshots: LastSuccessfulSnapshots = LastSuccessfulSnapshots(),
                            now: @escaping @Sendable () -> Date = { Date() }) {
        let settings = InMemoryProviderSettings()
        var made: [String: Provider] = [:]
        for id in Self.lineup + Self.archive {
            if let provider = try? ProviderFactory.make(id, settings: settings) { made[id] = provider }
        }
        self.init(providers: made, sourceIDs: Self.lineup + Self.archive, snapshots: snapshots, now: now)
    }

    /// Creates a model from caller-supplied providers, snapshot storage and
    /// clock. Only `sourceIDs` are displayed and refreshed, in the given order.
    /// Supply each provider's own data-source and history dependencies to keep
    /// tests completely offline and away from the real keychain and home.
    public init(providers: [String: Provider], sourceIDs: [String],
                snapshots: LastSuccessfulSnapshots, now: @escaping @Sendable () -> Date = { Date() }) {
        let selected = providers.filter { sourceIDs.contains($0.key) }
        self.providers = selected
        self.sourceIDs = sourceIDs
        self.snapshots = snapshots
        self.now = now
        var owners = Self.ownerships(of: selected.filter { !Self.usageOnly.contains($0.key) })
        let initialRows = sourceIDs.map { id in
            var row = Row(id: id)
            row.isUsageOnly = Self.usageOnly.contains(id)
            // Official quota snapshots from older builds do not belong to a history-only row.
            if row.isUsageOnly { owners[id] = [] }
            return row
        }
        rows = snapshots.restoring(initialRows, ownerships: owners)
        for index in rows.indices where QuotaRefreshPolicy.sources.contains(rows[index].id) {
            if let reused = snapshots.reusing(rows[index], ownerships: owners[rows[index].id] ?? []),
               let capturedAt = reused.snapshot?.capturedAt,
               capturedAt <= now(), now().timeIntervalSince(capturedAt) < QuotaRefreshPolicy.automaticInterval {
                rows[index] = reused
                nextQuotaAttempt[reused.id] = capturedAt.addingTimeInterval(QuotaRefreshPolicy.automaticInterval)
            }
        }
    }

    /// Creates a read-only fixture model without constructing or reading any
    /// provider. Intended for previews and offline rendering.
    public init(syntheticRows: [QuotaRow], lastRefresh: Date? = nil, wantsYear: Bool = false) {
        providers = [:]
        sourceIDs = []
        snapshots = LastSuccessfulSnapshots(url: nil)
        now = { Date() }
        rows = syntheticRows
        self.lastRefresh = lastRefresh
        self.wantsYear = wantsYear
    }

    /// Who each source may belong to right now, read locally — every key its
    /// data sources hold on this Mac. The login file's account for a source
    /// that has one; each vault key's fingerprint for a keyed one (Grok,
    /// MiniMax, …: a key *is* an account, so another key must not read this
    /// one's keeps — and a source's fallback keeps its own, R3-1); and this
    /// Mac's own account for sources that keep no credential at all
    /// (Antigravity's CLI and app: they answer for whoever is signed in
    /// under this account directory, N1). A key that cannot be confirmed
    /// right now is left out of that provider's list. The list is still
    /// written — an empty one — so a cold start does not fall through to
    /// the plain source-id slot old builds wrote keyed keeps into (review
    /// 4, R4-3). Only a source that is not in `providers` at all still
    /// reads that plain slot.
    static func ownerships(of providers: [String: Provider]) -> [String: [String]] {
        var owners: [String: [String]] = [:]
        for (id, provider) in providers {
            owners[id] = ownerships(of: provider)
        }
        return owners
    }

    /// Internal for the tests: the real attribution a source's keeps are
    /// keyed by, generated the way a refresh generates it. `answeredBy` —
    /// the kind that actually answered a pass — decides; without one, the
    /// last source the pass would walk to on this configuration does, so a
    /// fallback's key never lends another's keeps (review 3, R3-1).
    static func ownership(of provider: Provider, answeredBy: String? = nil) -> String? {
        if let signedIn = provider.definition.accounts?.folder?.signedInAs {
            let sources = provider.dataSources(for: provider.defaultAccount)
            guard !sources.isEmpty else { return nil }
            let id = sources.compactMap { $0.value(of: signedIn.id) }.first ?? ""
            guard !id.isEmpty else { return nil }
            let email = sources.compactMap { $0.value(of: signedIn.email) }.first ?? ""
            return id + "|" + email
        }
        // No login file to name the account: the key in the vault decides.
        // The key of the source that actually answered — not the active
        // one's — is the account the figures came from; the digest rides
        // the same lookup machinery the refresh uses, in memory; a key that
        // cannot be confirmed answers `nil`, and nothing is reused.
        let sources = provider.dataSources(for: provider.defaultAccount)
        if let answeredBy, let answered = sources.first(where: { $0.kind == answeredBy }) {
            return attribution(of: answered, providerId: provider.id)
        }
        // No answer to name: walk the chain a pass would. Each source that
        // can be confirmed owns its own keeps — a key we can read, or a CLI
        // that keeps none. A source we cannot confirm does not wipe an
        // earlier one: a missing Cloud key must not drop Antigravity's local
        // account (review 3, N1), and a missing fallback key must not drop
        // the active one's.
        var kind: String? = provider.configuration.activeKind
        var seen: Set<String> = []
        var attribution: String?
        while let current = kind, seen.insert(current).inserted,
              let source = sources.first(where: { $0.kind == current }) {
            if let owner = Self.attribution(of: source, providerId: provider.id) {
                attribution = owner
            }
            kind = source.definition.fallback?.to
        }
        return attribution
    }

    /// Every account the source's keeps may belong to right now: the login
    /// file's account, else every key this pass has confirmed — the active
    /// kind's first, then the rest. A key whose lookup did not run this
    /// round is left out, even when an earlier round fingerprinted it
    /// (review 4, R4-2). Each fingerprint rides the lookup the pass already
    /// ran, never an extra vault read (R3-3). Internal for the tests: a
    /// failed pass merges with exactly these candidates.
    static func ownerships(of provider: Provider) -> [String] {
        if provider.definition.accounts?.folder?.signedInAs != nil {
            if let owner = ownership(of: provider) { return [owner] }
            return []
        }
        let sources = provider.dataSources(for: provider.defaultAccount)
        var owners: [String] = []
        for source in sources.sorted(by: { $0.kind == provider.configuration.activeKind && $1.kind != provider.configuration.activeKind }) {
            guard let owner = attribution(of: source, providerId: provider.id), !owners.contains(owner) else { continue }
            owners.append(owner)
        }
        return owners
    }

    /// One source's attribution: the fingerprint of the key its lookup last
    /// found — the key itself is the account, and the digest rides the same
    /// lookup machinery the refresh uses, in memory; a key that cannot be
    /// confirmed answers `nil`, and nothing is reused. A source that keeps
    /// no credential at all belongs to this Mac's account directory:
    /// whoever is signed in under it (Antigravity's CLI and app, review 3, N1).
    private static func attribution(of source: DataSource, providerId: String) -> String? {
        guard source.needsCredential else {
            return AttributionFingerprint.of("local:" + providerId + ":" + NSUserName())
        }
        return source.tokenFingerprint
    }

    /// Refreshes sources; automatic calls pace OpenCode quotas to fifteen minutes.
    /// User actions pass `manual: true` to bypass that pace, never a 429 window.
    /// Manual callers during an automatic pass share one follow-up manual pass.
    public func refresh(manual: Bool = false) async {
        if let refreshing {
            if manual && !refreshingManually { manualRefreshPending = true }
            await refreshing.value
            return
        }
        refreshingManually = manual
        let task = Task { @MainActor in
            await self.load(manual: manual)
            if self.manualRefreshPending {
                self.manualRefreshPending = false
                self.refreshingManually = true
                await self.load(manual: true)
            }
            self.refreshing = nil
            self.refreshingManually = false
        }
        refreshing = task
        await task.value
    }

    /// One pass over every source. A failure keeps its last successful figures.
    private func load(manual: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // One task per source on the main actor: their network waits overlap.
        // (A task group here trips Swift 6.2's region-isolation checker.)
        let year = wantsYear
        let reads = sourceIDs.compactMap { id in
            providers[id].map { provider in
                let paced = QuotaRefreshPolicy.sources.contains(id)
                let skipQuota = paced && !manual && (nextQuotaAttempt[id].map { $0 > now() } ?? false)
                if paced && !skipQuota { nextQuotaAttempt[id] = now().addingTimeInterval(QuotaRefreshPolicy.automaticInterval) }
                let previous = rows.first { $0.id == id } ?? Row(id: id)
                return Task { @MainActor in await Self.read(provider, id: id, year: year, skipQuota: skipQuota, previous: previous) }
            }
        }
        var anySuccess = false
        for read in reads {
            let result = await read.value
            // Who the source belongs to right now, read *after* its pass: the
            // kind that actually answered decides a success, so a fallback's
            // key — a Management Key reached when the cookie failed, the
            // Cloud key a CLI fell back to — never lends another's keeps. A
            // failure's candidates are only the keys this pass confirmed. A
            // fallback whose lookup did not run (members rate-limited, the
            // fallback switched off) keeps last round's fingerprint out
            // (review 4, R4-2). Nothing here adds a vault read (review 3,
            // R3-1/R3-3).
            var row: Row
            if result.skippedQuota || result.row.isUsageOnly {
                // A scheduled wait or a history-only row needs no quota lookup or persistence.
                row = result.row
            } else {
                let provider = providers[result.row.id]
                let ownership = provider.map { Self.ownership(of: $0, answeredBy: result.answeredBy) } ?? ""
                let held = provider.map(Self.ownerships(of:)) ?? []
                row = snapshots.merging(result.row, failure: result.failure, sourceUnavailable: result.sourceUnavailable,
                                        ownership: ownership, ownerships: held)
            }
            if let index = rows.firstIndex(where: { $0.id == row.id }) {
                // A year read may have finished while this quota pass was waiting.
                if !year { row.year = rows[index].year }
                rows[index] = row
            }
            if !result.skippedQuota, result.failure == nil, !result.sourceUnavailable,
               !row.isUsageOnly || row.available { anySuccess = true }
        }
        lastAttempt = now()
        // Only a pass that answered somewhere says when the data is from.
        if anySuccess { lastRefresh = lastAttempt }
        // The next pass starts clean. A key this one did not look up is not
        // a candidate then, even if this one — or the cold start — fingerprinted
        // it (review 4, R4-2).
        for provider in providers.values { provider.closeCredentialRound() }
    }

    /// Reads every source's last year, the first time the panel's total is
    /// shown; each refresh after keeps it current.
    public func showYear() async {
        guard !wantsYear else { return }
        wantsYear = true
        for (id, provider) in providers {
            guard let history = provider.usageHistory else { continue }
            await history.readYear()
            if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].year = history.lastYear?.stats ?? [] }
        }
    }

    private struct ReadResult {
        var row: Row
        var failure: Error?
        var sourceUnavailable = false
        var skippedQuota = false
        /// The kind that actually answered — `nil` when none did. The keep is
        /// keyed by the key of the source that produced the figures, not the
        /// active one's (review 3, R3-1).
        var answeredBy: String?
    }

    private static func read(_ provider: Provider, id: String, year: Bool, skipQuota: Bool, previous: Row) async -> ReadResult {
        var row = Row(id: id)
        row.isUsageOnly = usageOnly.contains(id)
        row.colorsByModel = id == Self.openCodeId
        var failure: Error?
        var sourceUnavailable = false
        var answeredBy: String?
        let account = provider.defaultAccount
        if skipQuota {
            row.snapshot = previous.snapshot
            row.staleness = previous.staleness
            row.available = previous.available
            row.quotaUnavailable = previous.quotaUnavailable
            row.needsSignIn = previous.needsSignIn
            row.error = previous.error
        } else if !row.isUsageOnly && !archive.contains(id) {
            if await provider.isAvailable(account) {
                row.available = true
                do {
                    row.snapshot = try await provider.refresh(account)
                    answeredBy = account.answeredBy
                } catch {
                    failure = error
                    row.error = id == Self.openCodeId ? "读取失败" : String(describing: error)
                    // Wrapped or not, the sign-in failure names itself.
                    row.needsSignIn = row.error?.contains("authenticationRequired") == true
                }
            } else {
                row.quotaUnavailable = true
                sourceUnavailable = true
            }
        }
        if let history = provider.usageHistory {
            await history.read()
            if let failure = history.readError {
                // The database is there; the query failed. Say so, rather than
                // "未配置" or a normal usage line. The card already says 读取失败
                // when `error` is set, once the source counts as present.
                if row.error == nil { row.error = failure }
                row.available = true
            } else {
                if let today = history.report?.today { row.today = increment(today) }
                row.days = history.lastThirtyDays?.stats ?? []
                if year {
                    await history.readYear()
                    row.year = history.lastYear?.stats ?? []
                }
                row.hours = history.todayHours
                if !row.available { row.available = row.today != nil || row.days.contains { !$0.isEmpty } }
            }
        }
        return ReadResult(row: row, failure: failure, sourceUnavailable: sourceUnavailable, skippedQuota: skipQuota, answeredBy: answeredBy)
    }

    private static func increment(_ day: DailyUsageStat) -> Int {
        day.inputTokens + day.outputTokens + day.cacheCreationTokens
    }
}
