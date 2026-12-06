import CryptoKit
import DataSources
import Foundation
import LiangUI
import Quotas
import Testing
@testable import LiangCore

@MainActor
struct LastSuccessfulSnapshotsTests {
    private func url() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("quota-snapshots.json")
    }

    private func snapshot(at date: Date = Date(), left: Double = 64) -> UsageSnapshot {
        let day = DailyUsageStat(date: date, totalCost: 1.25, totalTokens: 100, workingTime: 20, sessionCount: 2)
        return UsageSnapshot(providerId: "minimax", quotas: [
            UsageQuota(percentRemaining: left, quotaType: .weekly, providerId: "minimax",
                       resetsAt: date.addingTimeInterval(3600), resetText: "明天", windowDuration: 7200,
                       dollarRemaining: 32, dollarUsed: 18, dollarCap: 50, compactTitle: "周", currency: "CNY"),
            UsageQuota(percentRemaining: 100, quotaType: .timeLimit("余额"), providerId: "minimax",
                       dollarRemaining: 12.5, currency: "CNY"),
        ], capturedAt: date, accountEmail: "person@example.com", accountOrganization: "example",
           loginMethod: "token", accountTier: .custom("周限额"),
           costUsage: CostUsage(totalCost: 1.25, budget: 5, apiDuration: 10, wallDuration: 20,
                                linesAdded: 3, linesRemoved: 1, providerId: "minimax", kind: .extraUsage,
                                capturedAt: date, resetsAt: date.addingTimeInterval(3600), resetText: "明天",
                                lines: [CostLine(label: "GLM", amount: 1.25, detail: "100 tokens")]),
           dailyUsageReport: DailyUsageReport(today: day, previous: day),
           extensionMetrics: [ExtensionMetric(label: "套餐", value: "周限额", unit: "")])
    }

    @Test func coldStartRestoresTheQuotasMarkedStaleUntilConfirmed() {
        let url = url()
        let original = snapshot()
        let store = LastSuccessfulSnapshots(url: url)
        _ = store.merging(QuotaRow(id: "minimax", snapshot: original))

        let restored = LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "minimax")])
        #expect(restored[0].snapshot != nil)
        #expect(restored[0].snapshot?.quotas == original.quotas)
        #expect(restored[0].available)
        // A cold start's figures are only the disk's word: they stay marked
        // — and say why — until this run's own refresh confirms them.
        #expect(restored[0].isStale)
        #expect(restored[0].staleness?.reason == .restored)
        #expect(restored[0].staleness?.lastSuccessAt == original.capturedAt)
        // Nothing that names who the figures belong to is kept on the disk.
        #expect(restored[0].snapshot?.accountEmail == nil)
        #expect(restored[0].snapshot?.accountOrganization == nil)
        #expect(restored[0].snapshot?.loginMethod == nil)
    }

    @Test func persistedFileCarriesNoAccountFieldAndStaysPrivate() throws {
        let url = url()
        _ = LastSuccessfulSnapshots(url: url).merging(QuotaRow(id: "minimax", snapshot: snapshot()))

        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("person@example.com"))
        #expect(!text.contains("accountEmail"))
        #expect(!text.contains("accountOrganization"))
        #expect(!text.contains("loginMethod"))
        #expect(!text.contains("\"token\""))
        #expect(!text.contains("accessToken"))

        let file = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(file == 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int
        #expect(folder == 0o700)
    }

    @Test func everyFailureKindKeepsTheLastSuccessAndRecordsItsReason() {
        let store = LastSuccessfulSnapshots(url: url())
        let original = snapshot()
        _ = store.merging(QuotaRow(id: "minimax", snapshot: original))
        let failures: [(Error, QuotaRefreshFailure)] = [
            (UsageError.rateLimited(retryAt: Date()), .rateLimited),
            (UsageError.timeout, .timeout),
            (URLError(.notConnectedToInternet), .network),
            (DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad")), .decoding),
            (UsageError.parseFailed("bad"), .decoding),
            (DataSourceError(.lookup, .authenticationRequired), .credentials),
            (UsageError.executionFailed("unexpected"), .other),
        ]

        for (failure, reason) in failures {
            var row = QuotaRow(id: "minimax")
            row.available = true
            row.error = "failed"
            let merged = store.merging(row, failure: failure)
            #expect(merged.snapshot?.quotas == original.quotas)
            #expect(merged.staleness?.reason == reason)
            #expect(merged.staleness?.lastSuccessAt == original.capturedAt)
            #expect(merged.error == nil)
            #expect(merged.isStale)
        }
    }

    @Test func unavailableCredentialsKeepOnlyAnExistingSnapshot() {
        let url = url()
        let original = snapshot()
        _ = LastSuccessfulSnapshots(url: url).merging(QuotaRow(id: "minimax", snapshot: original))

        let store = LastSuccessfulSnapshots(url: url)
        let merged = store.merging(QuotaRow(id: "minimax"), sourceUnavailable: true)
        #expect(merged.snapshot?.quotas == original.quotas)
        #expect(merged.staleness?.reason == .credentials)
    }

    @Test func successfulRefreshClearsStalenessAndReplacesThePersistedSnapshot() {
        let url = url()
        let first = snapshot(left: 64)
        let latest = snapshot(at: Date().addingTimeInterval(60), left: 91)
        let store = LastSuccessfulSnapshots(url: url)
        _ = store.merging(QuotaRow(id: "minimax", snapshot: first))
        _ = store.merging(QuotaRow(id: "minimax"), failure: UsageError.timeout)
        let recovered = store.merging(QuotaRow(id: "minimax", snapshot: latest))

        #expect(recovered.snapshot?.quotas == latest.quotas)
        #expect(recovered.staleness == nil)
        #expect(!recovered.isStale)
        #expect(LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "minimax")])[0].snapshot?.quotas == latest.quotas)
    }

    @Test func neverSuccessfulSourceDoesNotInventData() {
        let url = url()
        let store = LastSuccessfulSnapshots(url: url)
        var row = QuotaRow(id: "minimax")
        row.available = true
        row.error = "failed"
        let failed = store.merging(row, failure: UsageError.timeout)
        #expect(failed.snapshot == nil)
        #expect(failed.staleness == nil)
        #expect(failed.error == "failed")

        let unavailable = store.merging(QuotaRow(id: "minimax"), sourceUnavailable: true)
        #expect(unavailable.snapshot == nil)
        #expect(!unavailable.available)
        #expect(LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "minimax")])[0].snapshot == nil)
    }

    @Test func accountSwitchDoesNotReadThePreviousAccountsKeep() {
        let url = url()
        let store = LastSuccessfulSnapshots(url: url)
        _ = store.merging(QuotaRow(id: "claude", snapshot: snapshot()), ownership: "a@example.com")

        // A different account: neither a cold start nor a failed refresh
        // may show the previous account's figures.
        let other = LastSuccessfulSnapshots(url: url)
        #expect(other.restoring([QuotaRow(id: "claude")], ownerships: ["claude": ["b@example.com"]])[0].snapshot == nil)
        var row = QuotaRow(id: "claude")
        row.available = true
        row.error = "failed"
        let merged = other.merging(row, failure: UsageError.timeout, ownership: "b@example.com")
        #expect(merged.snapshot == nil)
        #expect(merged.error == "failed")

        // The same account still reads its own keep.
        let same = other.restoring([QuotaRow(id: "claude")], ownerships: ["claude": ["a@example.com"]])
        #expect(same[0].snapshot?.quotas.first?.percentRemaining == 64)
    }

    @Test func unreadableOwnershipNeverReusesAKeep() {
        let url = url()
        let store = LastSuccessfulSnapshots(url: url)
        _ = store.merging(QuotaRow(id: "claude", snapshot: snapshot()), ownership: "a@example.com")

        // The login file missing or unreadable: no keep is trusted, and a
        // success under an unreadable ownership is simply not kept.
        let other = LastSuccessfulSnapshots(url: url)
        #expect(other.restoring([QuotaRow(id: "claude")], ownerships: ["claude": []])[0].snapshot == nil)
        var row = QuotaRow(id: "claude")
        row.available = true
        row.error = "failed"
        #expect(other.merging(row, failure: UsageError.timeout, ownership: nil).snapshot == nil)

        let fresh = other.merging(QuotaRow(id: "claude", snapshot: snapshot()), ownership: nil)
        #expect(fresh.staleness == nil)
        #expect(LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "claude")], ownerships: ["claude": []])[0].snapshot == nil)
    }

    @Test func keyCarriesOnlyAFingerprintNeverTheAccount() throws {
        let key = LastSuccessfulSnapshots.key("claude", ownership: "a@example.com")
        #expect(key != "claude")
        #expect(key?.hasPrefix("claude@") == true)
        #expect(key?.contains("a@example.com") == false)
        #expect(key?.count == 7 + 32)
        // The digest is domain-separated: a plain SHA-256 of the identity —
        // what someone could compute from a list of candidate emails — is
        // not the fingerprint (review S1).
        let plain = SHA256.hash(data: Data("a@example.com|a@example.com".utf8))
            .map { String(format: "%02x", $0) }.joined().prefix(32)
        #expect(key?.hasSuffix(plain) == false)
        // A source with no account identity keeps its plain slot key.
        #expect(LastSuccessfulSnapshots.key("minimax", ownership: "") == "minimax")
        #expect(LastSuccessfulSnapshots.key("claude", ownership: nil) == nil)
    }

    @Test func vaultKeySwitchDoesNotReadThePreviousKeysKeep() {
        let url = url()
        // A vault-keyed source (MiniMax, Grok): the key itself is the account.
        let owner = "liang-attribution-v1:" + "sk-first-key"
        let store = LastSuccessfulSnapshots(url: url)
        _ = store.merging(QuotaRow(id: "minimax", snapshot: snapshot()), ownership: owner)

        // The key replaced by another account's: neither a cold start nor a
        // failed refresh may show the previous key's figures.
        let other = LastSuccessfulSnapshots(url: url)
        let switched = "liang-attribution-v1:" + "sk-second-key"
        #expect(other.restoring([QuotaRow(id: "minimax")], ownerships: ["minimax": [switched]])[0].snapshot == nil)
        var row = QuotaRow(id: "minimax")
        row.available = true
        row.error = "failed"
        let merged = other.merging(row, failure: UsageError.timeout, ownership: switched)
        #expect(merged.snapshot == nil)
        #expect(merged.error == "failed")

        // The same key still reads its own keep.
        let same = other.restoring([QuotaRow(id: "minimax")], ownerships: ["minimax": [owner]])
        #expect(same[0].snapshot?.quotas.first?.percentRemaining == 64)
    }

    @Test func persistedFileCarriesNoVaultKey() throws {
        let url = url()
        let key = "sk-live-plaintext-key-9f31"
        _ = LastSuccessfulSnapshots(url: url).merging(QuotaRow(id: "minimax", snapshot: snapshot()),
                                                      ownership: "liang-attribution-v1:" + key)

        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains(key))
        // Only the digest of the domain-separated identity reaches the disk.
        #expect(text.contains(AttributionFingerprint.of("liang-attribution-v1:" + key)))
    }

    @Test func persistedStalenessSurvivesTheRestart() {
        let url = url()
        let original = snapshot()
        let store = LastSuccessfulSnapshots(url: url)
        _ = store.merging(QuotaRow(id: "minimax", snapshot: original))
        _ = store.merging(QuotaRow(id: "minimax", snapshot: original), failure: UsageError.timeout)

        // A restart restores not just the figures but why they went old.
        let restored = LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "minimax")])
        #expect(restored[0].staleness?.reason == .timeout)
        #expect(restored[0].staleness?.lastSuccessAt == original.capturedAt)
    }

    @Test func aSuccessfulRefreshAfterRestoreClearsTheMark() {
        let url = url()
        let first = snapshot(left: 64)
        _ = LastSuccessfulSnapshots(url: url).merging(QuotaRow(id: "minimax", snapshot: first))

        // A cold start restores marked; the run's first success clears it.
        let store = LastSuccessfulSnapshots(url: url)
        var restored = store.restoring([QuotaRow(id: "minimax")])[0]
        #expect(restored.staleness?.reason == .restored)
        let latest = snapshot(at: Date().addingTimeInterval(60), left: 91)
        restored.snapshot = latest
        let merged = store.merging(restored)
        #expect(merged.staleness == nil)
        #expect(!merged.isStale)
        // And the keep it writes back is fresh again.
        let reread = LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "minimax")])[0]
        #expect(reread.staleness?.reason == .restored)
        #expect(reread.snapshot?.quotas.first?.percentRemaining == 91)
    }

    // MARK: A renamed source keeps its figures

    private func otherSnapshot(at date: Date, left: Double) -> UsageSnapshot {
        UsageSnapshot(providerId: "kimi-other", quotas: [
            UsageQuota(percentRemaining: left, quotaType: .weekly, providerId: "kimi-other",
                       resetsAt: date.addingTimeInterval(3600)),
        ], capturedAt: date)
    }

    /// A keep file as the build that still called the source "kimi-company"
    /// wrote it: the old id in the key and inside the figures.
    private func writeLegacyFile(at url: URL, left: Double, date: Date, owner: String) throws {
        _ = LastSuccessfulSnapshots(url: url).merging(
            QuotaRow(id: "kimi-other", snapshot: otherSnapshot(at: date, left: left)), ownership: owner)
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: "kimi-other", with: "kimi-company").write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func aRenamedSourceKeepsItsOldFiguresAndIdsAreMovedToTheNewId() throws {
        let url = url()
        try writeLegacyFile(at: url, left: 42, date: Date(), owner: "synthetic-owner")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("kimi-company@"))

        let store = LastSuccessfulSnapshots(url: url)
        let restored = store.restoring([QuotaRow(id: "kimi-other")], ownerships: ["kimi-other": ["synthetic-owner"]])[0]
        #expect(restored.snapshot?.quotas.first?.percentRemaining == 42)
        #expect(restored.snapshot?.providerId == "kimi-other")
        #expect(restored.snapshot?.quotas.first?.providerId == "kimi-other")
        // Another key's figures are still not lent to this one.
        let stranger = store.restoring([QuotaRow(id: "kimi-other")], ownerships: ["kimi-other": ["someone-else"]])[0]
        #expect(stranger.snapshot == nil)
        // The file itself is rewritten: the old id is gone, the new one in place.
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("kimi-company"))
        #expect(text.contains("kimi-other@"))
    }

    @Test func whenBothIdsHaveAKeepTheNewerFiguresWin() throws {
        let url = url()
        let old = Date().addingTimeInterval(-3600)
        try writeLegacyFile(at: url, left: 10, date: old, owner: "synthetic-owner")
        // Written by a build that already uses the new id, then the old file is merged in by hand.
        let legacy = try String(contentsOf: url, encoding: .utf8)
        let fresh = self.url()
        _ = LastSuccessfulSnapshots(url: fresh).merging(
            QuotaRow(id: "kimi-other", snapshot: otherSnapshot(at: Date(), left: 77)), ownership: "synthetic-owner")
        let newer = try JSONSerialization.jsonObject(with: Data(contentsOf: fresh)) as! [String: Any]
        var merged = try JSONSerialization.jsonObject(with: Data(legacy.utf8)) as! [String: Any]
        for (key, value) in newer { merged[key] = value }
        try JSONSerialization.data(withJSONObject: merged).write(to: url)

        let restored = LastSuccessfulSnapshots(url: url)
            .restoring([QuotaRow(id: "kimi-other")], ownerships: ["kimi-other": ["synthetic-owner"]])[0]
        #expect(restored.snapshot?.quotas.first?.percentRemaining == 77)
    }
}

private extension QuotaRow {
    init(id: String, snapshot: UsageSnapshot) {
        self.init(id: id)
        self.snapshot = snapshot
        available = true
    }
}
