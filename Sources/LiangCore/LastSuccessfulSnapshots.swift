import CryptoKit
import DataSources
import Foundation
import LiangUI
import Quotas

/// The last successful quota of each source, kept on this Mac so a failed
/// refresh (or a cold start before the first refresh answers) still shows
/// the figures the person last saw.
///
/// A keep is keyed by its source **and** who that source is signed in as:
/// an account switch must not read the previous account's figures. The
/// ownership is keyed by a domain-separated SHA-256 digest of the account
/// identity; no plaintext account name or key is written. A digest can still
/// be matched against a guessed identity and is not anonymous.
@MainActor
public final class LastSuccessfulSnapshots {
    /// The location used by the Liang app on this Mac.
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".liang/quota-snapshots.json")
    }

    private let url: URL?
    private var saved: [String: StoredSnapshot]

    /// Loads a store at `url`; pass `nil` for an in-memory-only store.
    public init(url: URL? = LastSuccessfulSnapshots.defaultURL) {
        self.url = url
        let stored = url.flatMap { try? Data(contentsOf: $0) }.flatMap {
            try? JSONDecoder().decode([String: StoredSnapshot].self, from: $0)
        }
        let (current, renamed) = Self.migrated(stored ?? [:])
        saved = current
        tightenPermissions()
        if renamed { persist() }
    }

    /// Sources whose id changed after keeps were already being written under
    /// the old one: old id → current id. A keep is found by its id, so without
    /// this a renamed source would lose its last figures on the first launch
    /// after the rename.
    static let renamedSources = ["kimi-company": "kimi-other"]

    /// The keep file with every renamed source's keys, and the ids inside the
    /// figures, moved to the current id. A key is `id` or `id@fingerprint`;
    /// the fingerprint does not depend on the id, so it carries over as is.
    /// When both an old and a new key exist, the newer figures win.
    private static func migrated(_ stored: [String: StoredSnapshot]) -> (keeps: [String: StoredSnapshot], changed: Bool) {
        var result: [String: StoredSnapshot] = [:]
        var changed = false
        for (key, keep) in stored {
            let id = key.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? key
            guard let current = renamedSources[id] else {
                result[key] = result[key].map { $0.capturedAt >= keep.capturedAt ? $0 : keep } ?? keep
                continue
            }
            changed = true
            var moved = keep
            moved.providerId = current
            for index in moved.quotas.indices { moved.quotas[index].providerId = current }
            moved.costUsage?.providerId = current
            let newKey = current + String(key.dropFirst(id.count))
            if let existing = result[newKey], existing.capturedAt >= moved.capturedAt { continue }
            result[newKey] = moved
        }
        return (result, changed)
    }

    /// The snapshots hold quotas alone; still, the folder and the file are the
    /// person's alone: an existing file from an older, looser hand is tightened.
    private func tightenPermissions() {
        guard let url else { return }
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        let directory = url.deletingLastPathComponent().path
        if manager.fileExists(atPath: directory) {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        }
    }

    /// The keep's key for one source and who it currently belongs to.
    /// `nil` ownership — the source has an account identity but it cannot
    /// be read right now — matches nothing: its figures cannot be reused.
    /// An identity is recorded as a domain-separated SHA-256 fingerprint
    /// (see `AttributionFingerprint`), never the plaintext.
    public static func key(_ id: String, ownership: String?) -> String? {
        guard let ownership else { return nil }
        guard !ownership.isEmpty else { return id }
        return id + "@" + AttributionFingerprint.of(ownership)
    }

    /// The rows as a cold start shows them: each with its last successful
    /// figures, when an account this Mac still holds is the one they were
    /// kept for — marked stale until this run's own refresh confirms them.
    /// A source may hold several keys at once — the active one's, a
    /// fallback's (review 3, R3-1) — so every held key's keep is tried and
    /// the newest figures any of them owns are restored; a key nobody holds
    /// any more matches nothing.
    public func restoring(_ rows: [QuotaRow], ownerships: [String: [String]] = [:]) -> [QuotaRow] {
        rows.map { row -> QuotaRow in
            guard row.snapshot == nil else { return row }
            // No entry: the source has no account identity — its plain slot.
            // An empty list: an identity this Mac cannot confirm right now,
            // whose figures cannot be reused.
            guard let owners = ownerships[row.id] else { return restored(row, key: row.id) }
            let best = owners.compactMap { owner in
                Self.key(row.id, ownership: owner).flatMap { key in
                    saved[key]?.snapshot.map { (key: key, capturedAt: $0.capturedAt) }
                }
            }.max { $0.capturedAt < $1.capturedAt }
            guard let best else { return row }
            return restored(row, key: best.key)
        }
    }

    /// Reuses only the current account's saved figures, preserving a real failure.
    /// A scheduled wait is not a failed refresh, including after a restart.
    func reusing(_ row: QuotaRow, ownerships: [String]) -> QuotaRow? {
        guard let kept = ownerships.compactMap({ owner in
            Self.key(row.id, ownership: owner).flatMap { saved[$0] }
        }).max(by: { $0.capturedAt < $1.capturedAt }), let snapshot = kept.snapshot else { return nil }
        var result = row
        result.available = true
        result.snapshot = snapshot
        result.staleness = kept.staleness?.staleness
        return result
    }

    private func restored(_ row: QuotaRow, key: String) -> QuotaRow {
        guard let kept = saved[key], let snapshot = kept.snapshot else { return row }
        var restored = row
        restored.snapshot = snapshot
        restored.available = true
        // Whatever the disk knows about why the figures went old — the
        // failure that last struck them; a fresh keep has nothing yet,
        // so it simply awaits this run's first confirmation.
        restored.staleness = kept.staleness?.staleness
            ?? QuotaStaleness(reason: .restored, lastSuccessAt: snapshot.capturedAt)
        return restored
    }

    /// Records the outcome of a pass. A success keeps its figures under the
    /// one source that answered; a failure falls back to the newest figures
    /// any still-held key of the source owns — never a key this Mac no
    /// longer holds, never a source that never succeeded.
    /// On a failed pass, `row.snapshot` must be empty unless it has already
    /// been verified to belong to a currently held ownership.
    public func merging(_ row: QuotaRow, failure: Error? = nil, sourceUnavailable: Bool = false,
                 ownership: String? = "", ownerships: [String] = []) -> QuotaRow {
        if failure == nil, let snapshot = row.snapshot {
            var fresh = row
            fresh.staleness = nil
            if let key = Self.key(row.id, ownership: ownership) {
                saved[key] = StoredSnapshot(snapshot)
                persist()
            }
            return fresh
        }

        // The pass may have walked to a fallback whose key differs from the
        // active one's, so every held key's keep is a candidate. The newest
        // keep on disk wins. The figures the row still holds are used only
        // when none of those keys has a keep (review 4, S4).
        let reason = failure.map { Self.reason(for: $0, providerID: row.id) }
            ?? (sourceUnavailable ? QuotaRefreshFailure.credentials : nil)
        guard let reason else { return row }
        let candidates: [String?] = ownerships.isEmpty ? [ownership] : ownerships.map { Optional($0) }
        let found = candidates.compactMap { owner in
            Self.key(row.id, ownership: owner).flatMap { key in saved[key].map { (key: key, stored: $0) } }
        }.max { $0.stored.capturedAt < $1.stored.capturedAt }
        guard var kept = found?.stored ?? row.snapshot.map(StoredSnapshot.init) else { return row }
        // The failure reason — and so what a restart restores — is remembered
        // with the figures; the last success is when they were read.
        kept.staleness = StoredStaleness(QuotaStaleness(reason: reason, lastSuccessAt: kept.capturedAt))
        if let key = found?.key {
            saved[key] = kept
            persist()
        }
        var stale = row
        stale.snapshot = kept.snapshot
        stale.available = true
        stale.staleness = kept.staleness?.staleness
            ?? QuotaStaleness(reason: reason, lastSuccessAt: kept.capturedAt)
        stale.error = nil
        stale.needsSignIn = false
        return stale
    }

    private func persist() {
        guard let url else { return }
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(saved)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // A failed keep is a missing keep: the next success tries again.
        }
    }

    private static func reason(for error: Error, providerID: String) -> QuotaRefreshFailure {
        if let error = error as? DataSourceError {
            switch error.reason {
            case .rateLimited: return .rateLimited
            case .timeout: return .timeout
            case .parseFailed: return .decoding
            case .authenticationRequired, .sessionExpired: return .credentials
            case .executionFailed(let message): return reason(forMessage: message, step: error.step)
            default:
                switch error.step {
                case .lookup: return .credentials
                case .mapping: return .decoding
                case .fetch: return .other
                }
            }
        }
        if let error = error as? UsageError {
            switch error {
            case .rateLimited: return .rateLimited
            case .timeout: return .timeout
            case .parseFailed: return .decoding
            case .authenticationRequired, .sessionExpired: return .credentials
            case .executionFailed(let message): return reason(forMessage: message, step: nil)
            default: return .other
            }
        }
        if error is DecodingError { return .decoding }
        if error is URLError { return .network }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code == NSURLErrorTimedOut ? .timeout : .network
        }
        return .other
    }

    private static func reason(forMessage message: String, step: DataSourceError.Step?) -> QuotaRefreshFailure {
        let text = message.lowercased()
        if text.contains("timed out") || text.contains("timeout") { return .timeout }
        if text.contains("network") || text.contains("internet") || text.contains("offline")
            || text.contains("connection") || text.contains("connect") { return .network }
        if text.contains("decode") || text.contains("decoding") || text.contains("parse") { return .decoding }
        if step == .lookup { return .credentials }
        return .other
    }
}

/// What a keep holds: the quota figures alone, never who they belong to —
/// no email, organization, login method or account name reaches the disk —
/// plus why the figures are stale, so a restart shows the same story.
private struct StoredSnapshot: Codable {
    var providerId: String
    var quotas: [StoredQuota]
    var capturedAt: Date
    /// The failure that made the figures stale, and when they were last
    /// read successfully. Absent while they are fresh.
    var staleness: StoredStaleness?
    var accountTier: String?
    var costUsage: StoredCostUsage?
    var dailyUsageReport: StoredDailyUsageReport?
    var extensionMetrics: [ExtensionMetric]?

    init(_ snapshot: UsageSnapshot) {
        providerId = snapshot.providerId
        quotas = snapshot.quotas.map(StoredQuota.init)
        capturedAt = snapshot.capturedAt
        staleness = nil
        accountTier = snapshot.accountTier.map(Self.tier)
        costUsage = snapshot.costUsage.map(StoredCostUsage.init)
        dailyUsageReport = snapshot.dailyUsageReport.map(StoredDailyUsageReport.init)
        extensionMetrics = snapshot.extensionMetrics
    }

    var snapshot: UsageSnapshot? {
        let quotas = quotas.compactMap(\.quota)
        guard quotas.count == self.quotas.count else { return nil }
        return UsageSnapshot(providerId: providerId, quotas: quotas, capturedAt: capturedAt,
                             accountTier: accountTier.map(Self.tier),
                             costUsage: costUsage?.costUsage, dailyUsageReport: dailyUsageReport?.report,
                             extensionMetrics: extensionMetrics)
    }

    private static func tier(_ tier: AccountTier) -> String {
        switch tier {
        case .claudeMax: "claudeMax"
        case .claudePro: "claudePro"
        case .claudeApi: "claudeApi"
        case .custom(let name): "custom:\(name)"
        }
    }

    private static func tier(_ stored: String) -> AccountTier {
        switch stored {
        case "claudeMax": .claudeMax
        case "claudePro": .claudePro
        case "claudeApi": .claudeApi
        default: .custom(String(stored.dropFirst(stored.hasPrefix("custom:") ? 7 : 0)))
        }
    }
}

private struct StoredQuota: Codable {
    var percentRemaining: Double
    var quotaKey: String
    var providerId: String
    var resetsAt: Date?
    var resetText: String?
    var windowDuration: TimeInterval?
    var dollarRemaining: Decimal?
    var dollarUsed: Decimal?
    var dollarCap: Decimal?
    var group: String?
    var compactTitle: String?
    var menuBarTitle: String?
    var currency: String?

    init(_ quota: UsageQuota) {
        percentRemaining = quota.percentRemaining
        quotaKey = quota.quotaType.quotaKey
        providerId = quota.providerId
        resetsAt = quota.resetsAt
        resetText = quota.resetText
        windowDuration = quota.windowDuration
        dollarRemaining = quota.dollarRemaining
        dollarUsed = quota.dollarUsed
        dollarCap = quota.dollarCap
        group = quota.group
        compactTitle = quota.compactTitle
        menuBarTitle = quota.menuBarTitle
        currency = quota.currency
    }

    var quota: UsageQuota? {
        guard let type = QuotaType(quotaKey: quotaKey) else { return nil }
        return UsageQuota(percentRemaining: percentRemaining, quotaType: type, providerId: providerId,
                          resetsAt: resetsAt, resetText: resetText, windowDuration: windowDuration,
                          dollarRemaining: dollarRemaining, dollarUsed: dollarUsed, dollarCap: dollarCap,
                          group: group, compactTitle: compactTitle, menuBarTitle: menuBarTitle, currency: currency)
    }
}

private struct StoredCostUsage: Codable {
    struct Line: Codable {
        var label: String
        var amount: Decimal
        var detail: String?
    }

    var kind: String
    var totalCost: Decimal
    var budget: Decimal?
    var apiDuration: TimeInterval
    var wallDuration: TimeInterval
    var linesAdded: Int
    var linesRemoved: Int
    var providerId: String
    var capturedAt: Date
    var resetsAt: Date?
    var resetText: String?
    var lines: [Line]

    init(_ cost: CostUsage) {
        kind = cost.kind == .apiCost ? "apiCost" : "extraUsage"
        totalCost = cost.totalCost
        budget = cost.budget
        apiDuration = cost.apiDuration
        wallDuration = cost.wallDuration
        linesAdded = cost.linesAdded
        linesRemoved = cost.linesRemoved
        providerId = cost.providerId
        capturedAt = cost.capturedAt
        resetsAt = cost.resetsAt
        resetText = cost.resetText
        lines = cost.lines.map { Line(label: $0.label, amount: $0.amount, detail: $0.detail) }
    }

    var costUsage: CostUsage {
        CostUsage(totalCost: totalCost, budget: budget, apiDuration: apiDuration, wallDuration: wallDuration,
                  linesAdded: linesAdded, linesRemoved: linesRemoved, providerId: providerId,
                  kind: kind == "extraUsage" ? .extraUsage : .apiCost, capturedAt: capturedAt,
                  resetsAt: resetsAt, resetText: resetText,
                  lines: lines.map { CostLine(label: $0.label, amount: $0.amount, detail: $0.detail) })
    }
}

private struct StoredDailyUsageReport: Codable {
    var today: DailyUsageStat
    var previous: DailyUsageStat

    init(_ report: DailyUsageReport) {
        today = report.today
        previous = report.previous
    }

    var report: DailyUsageReport { DailyUsageReport(today: today, previous: previous) }
}

/// Why kept figures are stale, as written to the disk: the failure's raw
/// value and when they were last read successfully.
private struct StoredStaleness: Codable {
    var reason: String
    var lastSuccessAt: Date

    init(_ staleness: QuotaStaleness) {
        reason = staleness.reason.rawValue
        lastSuccessAt = staleness.lastSuccessAt
    }

    var staleness: QuotaStaleness? {
        guard let reason = QuotaRefreshFailure(rawValue: reason) else { return nil }
        return QuotaStaleness(reason: reason, lastSuccessAt: lastSuccessAt)
    }
}
