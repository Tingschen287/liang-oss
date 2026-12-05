@testable import DataSources
import Foundation
@testable import LiangCore
import LiangSupport
import LiangUI
import Providers
import Quotas
import Testing

/// The real attribution a source's keeps are keyed by (review 2, R3): a
/// source keyed in the vault — Kimi's Coding Plan, Grok — has no login file, so the key
/// itself is the account. These tests run the built-in definitions over
/// stubbed connections, the way Providers' own tests do.
@MainActor
struct OwnershipFingerprintTests {
    /// What `security find-generic-password` answers for the service.
    private final class StubKeychain: @unchecked Sendable {
        private let lock = NSLock()
        private var passwords: [String: String] = [:]
        private var readCount = 0
        /// When set, every lookup throws instead of answering — the vault
        /// itself could not be asked (review 3, R3-2).
        var failing = false

        func set(_ password: String, account: String) {
            lock.lock(); defer { lock.unlock() }
            passwords[account] = password
        }

        /// Removes the item, as a person deleting it from Keychain Access.
        func remove(account: String) {
            lock.lock(); defer { lock.unlock() }
            passwords[account] = nil
        }

        var reads: Int {
            lock.lock(); defer { lock.unlock() }
            return readCount
        }

        func call(_ arguments: [String]) -> (status: Int32, output: String) {
            lock.lock(); defer { lock.unlock() }
            guard arguments.first == "find-generic-password" else { return (0, "") }
            readCount += 1
            if failing { return (45, "") }
            let account = arguments.contains("-a")
                ? arguments[arguments.firstIndex(of: "-a")! + 1] : NSUserName()
            guard let password = passwords[account] else { return (44, "") }
            return (0, password)
        }
    }

    /// A CLI that is always installed. `answers` maps a snippet of its
    /// arguments to the output it prints for it; a call nothing matches
    /// answers nothing — a CLI that is there but has nothing to say (signed
    /// out, no quota yet).
    private final class StubCLI: CLIExecutor, @unchecked Sendable {
        private let answers: [(snippet: String, output: String)]

        init(answering answers: [(snippet: String, output: String)] = []) {
            self.answers = answers
        }

        convenience init(answering output: String?) {
            self.init(answering: output.map { [("", $0)] } ?? [])
        }

        func locate(_ binary: String) -> String? { "/usr/local/bin/stub" }

        func execute(binary: String, args: [String], input: String?, timeout: TimeInterval,
                     workingDirectory: URL?, autoResponses: [String: String]) async throws -> CLIResult {
            let call = ([binary] + args).joined(separator: " ")
            // An empty snippet answers every call. `String.contains("")` is
            // false here, so it must not be the match.
            let output = answers.first { $0.snippet.isEmpty || call.contains($0.snippet) }?.output ?? ""
            return CLIResult(output: output)
        }
    }

    /// A network that answers by URL: a snippet of it decides what comes
    /// back, so a definition's real steps and mappings run as shipped.
    private final class StubNetwork: NetworkClient, @unchecked Sendable {
        private let lock = NSLock()
        private var routes: [(snippet: String, body: String)] = []

        func route(_ snippet: String, body: String) {
            lock.lock(); defer { lock.unlock() }
            routes.append((snippet, body))
        }

        func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url?.absoluteString ?? ""
            let body = lock.withLock {
                routes.first { url.contains($0.snippet) }?.body ?? "{}"
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url ?? URL(string: "https://example.com")!,
                                                     statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private struct StubTransport: RPCTransport {
        func send(_ data: Data) throws {}
        func receive() async throws -> Data { Data() }
        func close() {}
    }

    /// The Management API, then a 429 with `Retry-After`. Anything else —
    /// the members page — comes back empty, so the definition falls through
    /// to `api` (review 5, R5-1).
    private final class ManagementRateLimitNetwork: NetworkClient, @unchecked Sendable {
        private let lock = NSLock()
        var limited = false
        private(set) var managementHits = 0
        /// Same bodies `balanceAnswer` and `managementInvoice` hand the other
        /// tests. Kept here: this type is not on the main actor.
        private static let balance = #"{"total":1000000}"#
        private static let invoice = """
        {"coreInvoice":{"amountAfterVat":2500,"lines":[
          {"description":"Grok Build OAuth grok-4.7-build","amount":1800},
          {"description":"Grok Chat","amount":700}
        ]},"effectiveSpendingLimit":50000}
        """

        func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url?.absoluteString ?? ""
            let (status, body): (Int, String) = lock.withLock {
                guard url.contains("prepaid/balance") || url.contains("postpaid/invoice/preview") else {
                    return (200, "{}")
                }
                managementHits += 1
                if limited { return (429, "{}") }
                if url.contains("prepaid/balance") { return (200, Self.balance) }
                return (200, Self.invoice)
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url ?? URL(string: "https://example.com")!,
                                                     statusCode: status, httpVersion: nil,
                                                     headerFields: ["Retry-After": "600"])!)
        }
    }

    /// A built-in provider whose keychain, network and CLI are stubbed.
    private func makeProvider(_ id: String, keychain: StubKeychain,
                              cli: (any CLIExecutor)? = nil,
                              network: any NetworkClient = StubNetwork()) throws -> Provider {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("liang-ownership-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let definition = try ProviderFactory.builtIn(id)
        let stub = keychain
        return Provider(
            definition: definition,
            settings: InMemoryProviderSettings(),
            makeDataSource: {
                DataSources.make(
                    $0,
                    providerId: definition.id,
                    cliExecutor: cli ?? StubCLI(),
                    network: network,
                    makeTransport: { _, _, _, _ in StubTransport() },
                    security: { stub.call($0) },
                    scripts: ProviderFactory.builtInScripts,
                    environment: { _ in nil },
                    homeDirectory: home,
                    now: { Date() }
                )
            }
        )
    }

    /// The Management API's answers, each step its own: the balance, and
    /// this month's invoice — the shape `grok-team.js` reads, where a
    /// payable $25 of a $500 limit leaves 95%.
    private static var balanceAnswer: String { #"{"total":1000000}"# }

    private static var managementInvoice: String {
        """
        {"coreInvoice":{"amountAfterVat":2500,"lines":[
          {"description":"Grok Build OAuth grok-4.7-build","amount":1800},
          {"description":"Grok Chat","amount":700}
        ]},"effectiveSpendingLimit":50000}
        """
    }

    /// `agy -p /usage --output-format json` answered: both groups' buckets,
    /// the shape `antigravity-usage.js` reads.
    private static var antigravityUsage: String {
        """
        {"command":{"data":{"groups":[{"buckets":[
          {"bucketId":"gemini-5h","remainingFraction":0.72},
          {"bucketId":"gemini-weekly","remainingFraction":0.8}
        ]}]}}}
        """
    }

    private func snapshot(for id: String = "kimi-other", at date: Date = Date(), left: Double = 64) -> UsageSnapshot {
        UsageSnapshot(providerId: id, quotas: [
            UsageQuota(percentRemaining: left, quotaType: .weekly, providerId: id,
                       resetsAt: date.addingTimeInterval(3600), dollarRemaining: Decimal(left * 5), dollarCap: 500,
                       currency: "CNY"),
        ], capturedAt: date)
    }

    private func url() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("quota-snapshots.json")
    }

    @Test func vaultKeyFingerprintsTheAccountAndSwitchingKeysDoesNotReuseTheKeep() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        let url = url()
        let provider = try makeProvider("kimi-other", keychain: keychain)

        // The key in the vault is the account: the attribution is its
        // fingerprint, not a fixed string and never the plaintext. The
        // availability check a refresh begins with and attribution share
        // the one lookup (review 3, R3-3), and each re-confirms the key —
        // one that stops answering is never ridden on an earlier round's
        // word (review 3, R3-2).
        let readsBefore = keychain.reads
        _ = await provider.isAvailable(provider.defaultAccount)
        let first = try #require(QuotaModel.ownership(of: provider))
        #expect(first == AttributionFingerprint.of("sk-account-a"))
        #expect(first != AttributionFingerprint.of("sk-account-b"))
        #expect(!first.contains("sk-account-a"))
        #expect(keychain.reads == readsBefore + 1)

        // Account A succeeds; its figures are kept under A's fingerprint.
        let store = LastSuccessfulSnapshots(url: url)
        var kept = QuotaRow(id: "kimi-other")
        kept.snapshot = snapshot()
        kept.available = true
        _ = store.merging(kept, ownership: first)

        // The credential replaced by account B's key, and a refresh pass
        // runs against it (it times out here — the stub answers no usage):
        // the pass re-fingerprints the key it now finds, and neither a cold
        // start nor a failed refresh may read A's figures.
        keychain.set("sk-account-b", account: "kimi")
        _ = try? await provider.refresh(provider.defaultAccount)
        let second = try #require(QuotaModel.ownership(of: provider))
        #expect(second != first)
        #expect(second == AttributionFingerprint.of("sk-account-b"))
        let other = LastSuccessfulSnapshots(url: url)
        #expect(other.restoring([QuotaRow(id: "kimi-other")], ownerships: ["kimi-other": [second]])[0].snapshot == nil)
        var row = QuotaRow(id: "kimi-other")
        row.available = true
        row.error = "failed"
        #expect(other.merging(row, failure: UsageError.timeout, ownership: second).snapshot == nil)

        // The same key still reads its own keep.
        #expect(other.restoring([QuotaRow(id: "kimi-other")], ownerships: ["kimi-other": [first]])[0].snapshot?.quotas.first?.percentRemaining == 64)

        // And nothing of the key itself reaches the disk.
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("sk-account-a"))
        #expect(!text.contains("sk-account-b"))
    }

    @Test func missingKeyAnswersNoAttributionSoNothingIsReused() throws {
        let keychain = StubKeychain()
        let provider = try makeProvider("kimi-other", keychain: keychain)
        #expect(QuotaModel.ownership(of: provider) == nil)
        keychain.set("synthetic-legacy-model-key", account: "kimi-legacy")
        let legacyOnly = try makeProvider("kimi-other", keychain: keychain)
        #expect(QuotaModel.ownership(of: legacyOnly) == nil)
    }

    /// Review 3, R3-2: account A's key succeeds, then the credential stops
    /// answering — removed, or the lookup itself fails. The next round must
    /// not keep attributing keeps to A: an unreadable credential is another
    /// account's until its own lookup says otherwise.
    @Test func aCredentialThatStopsAnsweringClearsTheFingerprintAVersionLeft() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        let url = url()
        let provider = try makeProvider("kimi-other", keychain: keychain)

        // A succeeds and its figures are kept under A's fingerprint.
        let first = try #require(QuotaModel.ownership(of: provider))
        #expect(first == AttributionFingerprint.of("sk-account-a"))
        let store = LastSuccessfulSnapshots(url: url)
        var kept = QuotaRow(id: "kimi-other")
        kept.snapshot = snapshot()
        kept.available = true
        _ = store.merging(kept, ownership: first)

        // The credential removed: the next pass finds none, and neither
        // attribution nor a failed refresh may read A's keep.
        keychain.remove(account: "kimi")
        _ = try? await provider.refresh(provider.defaultAccount)
        #expect(QuotaModel.ownership(of: provider) == nil)
        let other = LastSuccessfulSnapshots(url: url)
        #expect(other.restoring([QuotaRow(id: "kimi-other")], ownerships: ["kimi-other": []])[0].snapshot == nil)
        var row = QuotaRow(id: "kimi-other")
        row.available = true
        row.error = "failed"
        #expect(other.merging(row, failure: UsageError.timeout, ownership: nil).snapshot == nil)

        // The lookup itself failing — the vault cannot be asked — is the
        // same answer: nothing of A's is reused.
        keychain.set("sk-account-a", account: "kimi")
        keychain.failing = true
        _ = try? await provider.refresh(provider.defaultAccount)
        #expect(QuotaModel.ownership(of: provider) == nil)
    }

    /// Review 3, R3-1: a source may hold several keys at once — the active
    /// one's and a fallback's. A failure falls back to the newest figures
    /// any still-held key owns, and a key nobody holds any more matches
    /// nothing, not even on the fallback path.
    @Test func aFailureReadsTheNewestKeepAnyHeldKeyOwns() throws {
        let url = url()
        let store = LastSuccessfulSnapshots(url: url)
        // The cookie's keep, older; the Management Key's, newer.
        let older = snapshot(for: "grok-team", at: Date().addingTimeInterval(-3600), left: 64)
        let newer = snapshot(for: "grok-team", at: Date(), left: 41)
        _ = store.merging(QuotaRow(id: "grok-team", snapshot: older), ownership: "cookie-key")
        _ = store.merging(QuotaRow(id: "grok-team", snapshot: newer), ownership: "management-key")

        // A failed pass — the pass may have walked to either source — reads
        // the newest keep any held key owns, never the other way round.
        let other = LastSuccessfulSnapshots(url: url)
        var row = QuotaRow(id: "grok-team")
        row.available = true
        row.error = "failed"
        let merged = other.merging(row, failure: UsageError.timeout, ownership: "cookie-key",
                                   ownerships: ["cookie-key", "management-key"])
        #expect(merged.snapshot?.quotas.first?.percentRemaining == 41)
        #expect(merged.staleness?.lastSuccessAt == newer.capturedAt)

        // Only the older key still held: its own keep, not the newer one's.
        let olderOnly = other.merging(QuotaRow(id: "grok-team"), sourceUnavailable: true,
                                      ownership: "cookie-key", ownerships: ["cookie-key"])
        #expect(olderOnly.snapshot?.quotas.first?.percentRemaining == 64)

        // Neither key held any more: nothing is reused.
        let none = other.merging(QuotaRow(id: "grok-team"), sourceUnavailable: true,
                                 ownership: nil, ownerships: [])
        #expect(none.snapshot == nil)
        #expect(!none.available)

        // A cold start restores the newest of them, marked stale — unless
        // the keep already carries why it went old, which a restart retells.
        let restored = other.restoring([QuotaRow(id: "grok-team")], ownerships: ["grok-team": ["cookie-key", "management-key"]])
        #expect(restored[0].snapshot?.quotas.first?.percentRemaining == 41)
        #expect(restored[0].staleness?.reason == .timeout)
        // And a keep under a key nobody holds any more stays where it is.
        let switched = other.restoring([QuotaRow(id: "grok-team")], ownerships: ["grok-team": ["another-key"]])
        #expect(switched[0].snapshot == nil)
    }

    /// Review 3, R3-1, the review's own reproduction: Grok 团队 keeps its
    /// cookie while the Management Key (`grok-management`) is replaced — A
    /// by B. A pass that answers on `api` — the fallback — belongs to the
    /// Management Key that answered, so B's figures are kept under B's
    /// fingerprint and a later failure must not read A's keep; the cookie's
    /// keep is its own, never the fallback's.
    @Test func aFallbacksSuccessBelongsToTheKeyThatAnsweredNotTheActiveOnes() async throws {
        let keychain = StubKeychain()
        keychain.set("cookie-session-token", account: "grok-cursor-session")
        keychain.set("mgmt-key-a", account: "grok-management")
        let network = StubNetwork()
        // The steps of the Management API, each with its own answer — the
        // fetch wraps them as {balance: …, invoice: …}, which `grok-team.js`
        // reads; payable $25 of a $500 limit leaves 95%.
        network.route("prepaid/balance", body: Self.balanceAnswer)
        network.route("postpaid/invoice/preview", body: Self.managementInvoice)
        let url = url()
        let provider = try makeProvider("grok-team", keychain: keychain, network: network)

        // `members` answers with the cookie: the keep belongs to the cookie.
        let viaMembers = try #require(QuotaModel.ownership(of: provider, answeredBy: "members"))
        #expect(viaMembers == AttributionFingerprint.of("cookie-session-token"))
        let store = LastSuccessfulSnapshots(url: url)
        var kept = QuotaRow(id: "grok-team")
        kept.snapshot = snapshot(for: "grok-team", left: 80)
        kept.available = true
        _ = store.merging(kept, ownership: viaMembers)

        // The Management Key replaced by account B's: a pass that answers on
        // `api` — the fallback — is B's, kept under B's fingerprint. The
        // fetch runs the definition as shipped over the stubbed network.
        keychain.set("mgmt-key-b", account: "grok-management")
        let account = provider.defaultAccount
        let answered = try await provider.refresh(account)
        #expect(account.answeredBy == "api")
        #expect(answered.quotas.contains { $0.percentRemaining == 95 })
        let viaAPI = try #require(QuotaModel.ownership(of: provider, answeredBy: account.answeredBy))
        #expect(viaAPI == AttributionFingerprint.of("mgmt-key-b"))
        #expect(viaAPI != AttributionFingerprint.of("mgmt-key-a"))
        var row = QuotaRow(id: "grok-team")
        row.snapshot = answered
        row.available = true
        _ = store.merging(row, ownership: viaAPI)

        // The review's reproduction: the cookie unchanged, grok-management
        // now B. A cold start under B alone must not read A's keep, and a
        // failure merging with every held key as a candidate reads B's own.
        let other = LastSuccessfulSnapshots(url: url)
        let keyA = AttributionFingerprint.of("mgmt-key-a")
        #expect(other.restoring([QuotaRow(id: "grok-team")], ownerships: ["grok-team": [keyA]])[0].snapshot == nil)
        var failed = QuotaRow(id: "grok-team")
        failed.available = true
        failed.error = "failed"
        let merged = other.merging(failed, failure: UsageError.timeout, ownership: viaAPI,
                                   ownerships: [viaMembers, viaAPI])
        #expect(merged.snapshot?.quotas.contains { $0.percentRemaining == 95 } == true)
        // The cookie's keep is untouched — still its own.
        let viaCookie = other.restoring([QuotaRow(id: "grok-team")], ownerships: ["grok-team": [viaMembers]])
        #expect(viaCookie[0].snapshot?.quotas.first?.percentRemaining == 80)

        // And nothing of either key reaches the disk.
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("mgmt-key-a"))
        #expect(!text.contains("mgmt-key-b"))
        #expect(!text.contains("cookie-session-token"))
    }

    /// Review 3, N1: Antigravity's `cli` keeps no credential and has no
    /// folder identity, so its attribution was always `nil` — a success was
    /// never kept, a failure never fell back, a cold start never restored.
    /// Its keeps now belong to this Mac's account, and a failure still shows
    /// the figures the CLI last answered with.
    @Test func aCredentiallessSourceKeepsAndRestoresUnderThisMacsAccount() async throws {
        let keychain = StubKeychain()
        let cli = StubCLI(answering: Self.antigravityUsage)
        let url = url()
        let provider = try makeProvider("antigravity", keychain: keychain, cli: cli)

        // The CLI answers: the keep is attributed to this Mac's account, and
        // kept — `nil` attribution (the old answer) never keeps anything.
        let account = provider.defaultAccount
        let available = await provider.isAvailable(account)
        #expect(available)
        let snapshot = try await provider.refresh(account)
        #expect(snapshot.quotas.first?.percentRemaining == 72)
        #expect(account.answeredBy == "cli")
        let owner = try #require(QuotaModel.ownership(of: provider, answeredBy: account.answeredBy))
        #expect(owner == AttributionFingerprint.of("local:antigravity:" + NSUserName()))
        let store = LastSuccessfulSnapshots(url: url)
        var kept = QuotaRow(id: "antigravity")
        kept.snapshot = snapshot
        kept.available = true
        _ = store.merging(kept, ownership: owner)

        // The CLI stops answering — signed out, uninstalled: a failed pass
        // falls back to the keep this Mac's account owns.
        let silent = try makeProvider("antigravity", keychain: keychain, cli: StubCLI(answering: nil))
        _ = try? await silent.refresh(silent.defaultAccount)
        // A failed pass merges with every identity the source's chain can
        // still confirm — the same list `load()` hands the store.
        let held = QuotaModel.ownerships(of: silent)
        #expect(held == [owner])
        let other = LastSuccessfulSnapshots(url: url)
        var row = QuotaRow(id: "antigravity")
        row.available = true
        row.error = "failed"
        let merged = other.merging(row, failure: UsageError.timeout, ownership: held.first, ownerships: held)
        #expect(merged.snapshot?.quotas.first?.percentRemaining == 72)
        #expect(merged.staleness?.reason == .timeout)

        // A cold start restores them — the timeout the failure wrote, retold.
        let restored = other.restoring([QuotaRow(id: "antigravity")], ownerships: ["antigravity": [owner]])
        #expect(restored[0].snapshot?.quotas.first?.percentRemaining == 72)
        #expect(restored[0].staleness?.reason == .timeout)
    }

    /// Review 3, R3-3: a cold start over a keyed source must not grow the
    /// number of vault reads. The real initialization order — attribution
    /// first (a cold start restores keeps), then the availability check a
    /// refresh begins with, then the fetch — costs exactly two reads: the
    /// lookup is shared until the fetch runs its own fresh one.
    @Test func aColdStartKeepsTheVaultReadsAtTwoInRealInitializationOrder() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        let provider = try makeProvider("kimi-other", keychain: keychain)
        let account = provider.defaultAccount

        // A cold start begins by attributing, so a keep can be restored.
        _ = QuotaModel.ownership(of: provider)
        #expect(keychain.reads == 1)
        // The availability check re-asks nothing: the lookup is shared.
        let available = await provider.isAvailable(account)
        #expect(available)
        #expect(keychain.reads == 1)
        // The fetch's lookup is its own — the vault decides, not memory.
        _ = try? await provider.refresh(account)
        #expect(keychain.reads == 2)

        // The next pass: attribution still rides the fetch's lookup, then
        // readiness looks again — the previous fetch does not answer it —
        // and the fetch looks up once more. Two reads, not more
        // (review 4, R4-1).
        let afterColdStart = keychain.reads
        _ = QuotaModel.ownership(of: provider)
        let again = await provider.isAvailable(account)
        #expect(again)
        _ = try? await provider.refresh(account)
        #expect(keychain.reads - afterColdStart <= 2)
        #expect(keychain.reads <= 4)
    }

    /// Review 5, R5-1: the lookup a rate-limit refusal now runs must not add
    /// a vault read on the ordinary path. The real order — cold-start
    /// attribution (`ownerships(of:)`), then availability, the fetch, both
    /// ownership reads, then the round closes — is two reads for the cold
    /// start and at most two each steady round.
    @Test func aClosedRoundStaysAtTwoVaultReads() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        let provider = try makeProvider("kimi-other", keychain: keychain)
        let account = provider.defaultAccount

        _ = QuotaModel.ownerships(of: ["kimi-other": provider])
        let coldAttribution = keychain.reads
        #expect(coldAttribution == 1)
        var perPass: [Int] = []
        for _ in 0..<4 {
            let start = keychain.reads
            _ = await provider.isAvailable(account)
            _ = try? await provider.refresh(account)
            _ = QuotaModel.ownership(of: provider, answeredBy: account.answeredBy)
            _ = QuotaModel.ownerships(of: provider)
            provider.closeCredentialRound()
            perPass.append(keychain.reads - start)
        }
        // The first pass shares the cold-start lookup and adds the fetch's.
        // Two in all. Each round after the previous one closed is two.
        #expect(coldAttribution + perPass[0] == 2)
        #expect(perPass == [1, 2, 2, 2])
        #expect(keychain.reads <= 2 + 2 * 3)
    }

    /// Review 4, R4-1: a key put in the vault while the app is running is
    /// visible on the next availability check. The check that found nothing
    /// must not be the answer forever.
    @Test func aKeyAddedWhileRunningIsAvailableOnTheNextCheck() async throws {
        let keychain = StubKeychain()
        let provider = try makeProvider("kimi-other", keychain: keychain)
        let account = provider.defaultAccount

        let before = await provider.isAvailable(account)
        #expect(!before)
        keychain.set("sk-account-a", account: "kimi")
        let after = await provider.isAvailable(account)
        #expect(after)
        #expect(QuotaModel.ownership(of: provider) == AttributionFingerprint.of("sk-account-a"))
    }

    /// Review 4, R4-1: deleting the key makes the next check unavailable,
    /// and putting it back makes the check after that available again.
    /// Neither the check nor the fetch may leave a permanent answer.
    @Test func aRemovedKeyIsUnavailableAndPuttingItBackIsAvailableAgain() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        let provider = try makeProvider("kimi-other", keychain: keychain)
        let account = provider.defaultAccount

        #expect(await provider.isAvailable(account))
        _ = try? await provider.refresh(account)
        keychain.remove(account: "kimi")
        let removed = await provider.isAvailable(account)
        #expect(!removed)
        _ = try? await provider.refresh(account)
        keychain.set("sk-account-a", account: "kimi")
        #expect(await provider.isAvailable(account))
    }

    /// Review 4, R4-1: a lookup that cannot be answered — the vault returns
    /// nothing this once — does not stick. The next check, once the vault
    /// answers, finds the key.
    @Test func aLookupThatFailsRecoversOnTheNextCheck() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        keychain.failing = true
        let provider = try makeProvider("kimi-other", keychain: keychain)
        let account = provider.defaultAccount

        #expect(!(await provider.isAvailable(account)))
        keychain.failing = false
        #expect(await provider.isAvailable(account))
        #expect(QuotaModel.ownership(of: provider) == AttributionFingerprint.of("sk-account-a"))
    }

    /// Review 4, R4-2: a fallback key fingerprinted on a cold start is not a
    /// candidate once the key has changed, unless this round's own lookup
    /// confirmed it. `members` staying ready means `api` is never asked.
    @Test func aFallbackKeyNotConfirmedThisRoundDropsItsOldFingerprint() async throws {
        let keychain = StubKeychain()
        keychain.set("cookie-session-token", account: "grok-cursor-session")
        keychain.set("mgmt-key-a", account: "grok-management")
        let provider = try makeProvider("grok-team", keychain: keychain)
        let keyA = AttributionFingerprint.of("mgmt-key-a")
        #expect(QuotaModel.ownerships(of: provider).contains(keyA))

        keychain.set("mgmt-key-b", account: "grok-management")
        _ = await provider.isAvailable(provider.defaultAccount)
        #expect(!QuotaModel.ownerships(of: provider).contains(keyA))

        keychain.remove(account: "grok-management")
        _ = await provider.isAvailable(provider.defaultAccount)
        #expect(!QuotaModel.ownerships(of: provider).contains(keyA))
    }

    /// Review 4, R4-2: the fetch confirmed management key A, then the round
    /// ended. The next pass's `members` still answers, so it never walks to
    /// `api` — the case a members rate limit produces. A's keep must not be
    /// read, and B's fingerprint is not a candidate either: nobody looked it up.
    @Test func aFailureDoesNotReadAManagementKeyThisRoundDidNotConfirm() async throws {
        let keychain = StubKeychain()
        keychain.set("cookie-session-token", account: "grok-cursor-session")
        keychain.set("mgmt-key-a", account: "grok-management")
        let network = StubNetwork()
        network.route("prepaid/balance", body: Self.balanceAnswer)
        network.route("postpaid/invoice/preview", body: Self.managementInvoice)
        let url = url()
        let provider = try makeProvider("grok-team", keychain: keychain, network: network)

        let account = provider.defaultAccount
        _ = try await provider.refresh(account)
        #expect(account.answeredBy == "api")
        let keyA = try #require(QuotaModel.ownership(of: provider, answeredBy: "api"))
        #expect(keyA == AttributionFingerprint.of("mgmt-key-a"))
        let store = LastSuccessfulSnapshots(url: url)
        var kept = QuotaRow(id: "grok-team")
        kept.snapshot = snapshot(for: "grok-team", left: 95)
        kept.available = true
        _ = store.merging(kept, ownership: keyA)

        provider.closeCredentialRound()
        keychain.set("mgmt-key-b", account: "grok-management")
        #expect(await provider.isAvailable(account))
        let held = QuotaModel.ownerships(of: provider)
        #expect(!held.contains(keyA))
        #expect(!held.contains(AttributionFingerprint.of("mgmt-key-b")))

        var failed = QuotaRow(id: "grok-team")
        failed.available = true
        failed.error = "failed"
        let merged = LastSuccessfulSnapshots(url: url).merging(
            failed, failure: UsageError.rateLimited(retryAt: Date().addingTimeInterval(60)),
            ownership: held.first, ownerships: held)
        #expect(merged.snapshot == nil)
    }

    /// Review 4, R4-3: a keyed source whose key cannot be confirmed must not
    /// restore the plain source-id slot old builds wrote its keeps into.
    /// The real `ownerships(of:)` records an empty list for it; restoring
    /// with that map leaves the figures where they are.
    @Test func anUnconfirmedColdStartDoesNotRestoreThePlainSlot() throws {
        let url = url()
        let store = LastSuccessfulSnapshots(url: url)
        var kept = QuotaRow(id: "kimi-other")
        kept.snapshot = snapshot(left: 33)
        kept.available = true
        _ = store.merging(kept, ownership: "")
        let keychain = StubKeychain()
        let provider = try makeProvider("kimi-other", keychain: keychain)

        let map = QuotaModel.ownerships(of: [provider.id: provider])
        #expect(map[provider.id]?.isEmpty == true)
        let restored = LastSuccessfulSnapshots(url: url).restoring([QuotaRow(id: "kimi-other")], ownerships: map)
        #expect(restored[0].snapshot == nil)
    }

    /// Review 4, S2: after a lookup, memory holds the fingerprint and not
    /// the token. The next attribution reads that fingerprint and does not
    /// ask the vault again.
    @Test func rememberedConfirmationKeepsNoSecret() async throws {
        let keychain = StubKeychain()
        keychain.set("sk-account-a", account: "kimi")
        let provider = try makeProvider("kimi-other", keychain: keychain)
        let account = provider.defaultAccount
        #expect(await provider.isAvailable(account))
        let source = try #require(provider.dataSources(for: account).first)
        let reads = keychain.reads
        #expect(!source.rememberedConfirmationKeepsASecret)
        #expect(source.tokenFingerprint == AttributionFingerprint.of("sk-account-a"))
        #expect(keychain.reads == reads)
    }

    /// Review 5, R5-1: `api` answered, then two rounds come back 429. The
    /// second is still inside `Retry-After`, so the fetch refuses without a
    /// request — and must still confirm key A, or the keep it just wrote
    /// drops out. `members` stays ready, so `api`'s readiness check never
    /// runs. Replacing the key with B makes A's keep unreadable.
    @Test func aFallbackKeepSurvivesTheRateLimitWindowThatRefusesWithoutARequest() async throws {
        let keychain = StubKeychain()
        keychain.set("cookie-session-token", account: "grok-cursor-session")
        keychain.set("mgmt-key-a", account: "grok-management")
        let network = ManagementRateLimitNetwork()
        let url = url()
        let provider = try makeProvider("grok-team", keychain: keychain, network: network)
        let store = LastSuccessfulSnapshots(url: url)
        let account = provider.defaultAccount

        // The cookie's page holds no usage, so the pass falls through to
        // `api`. The keep belongs to management key A.
        _ = await provider.isAvailable(account)
        let answered = try await provider.refresh(account)
        #expect(account.answeredBy == "api")
        let keyA = try #require(QuotaModel.ownership(of: provider, answeredBy: "api"))
        #expect(keyA == AttributionFingerprint.of("mgmt-key-a"))
        let keptPercent = try #require(answered.quotas.first?.percentRemaining)
        _ = store.merging(QuotaRow(id: "grok-team", snapshot: answered), ownership: keyA)
        provider.closeCredentialRound()

        // The API answers 429. Its lookup runs with the request, so A is a
        // candidate and the keep survives this round.
        network.limited = true
        _ = await provider.isAvailable(account)
        var firstLimit: Error?
        do { _ = try await provider.refresh(account) } catch { firstLimit = error }
        let heldAfterFirst = QuotaModel.ownerships(of: provider)
        var failed = QuotaRow(id: "grok-team")
        failed.available = true
        failed.error = "failed"
        let afterFirst = store.merging(failed, failure: firstLimit, ownership: nil, ownerships: heldAfterFirst)
        #expect(heldAfterFirst.contains(keyA))
        #expect(afterFirst.snapshot?.quotas.first?.percentRemaining == keptPercent)
        provider.closeCredentialRound()

        // Still inside Retry-After. No management request. The refusal
        // looks the key up anyway, so the second 429 still holds A's keep.
        let hitsBeforeWindow = network.managementHits
        _ = await provider.isAvailable(account)
        var windowLimit: Error?
        do { _ = try await provider.refresh(account) } catch { windowLimit = error }
        let heldInWindow = QuotaModel.ownerships(of: provider)
        let duringWindow = store.merging(failed, failure: windowLimit, ownership: nil, ownerships: heldInWindow)
        #expect(network.managementHits == hitsBeforeWindow)
        #expect(heldInWindow.contains(keyA))
        #expect(duringWindow.snapshot?.quotas.first?.percentRemaining == keptPercent)
        provider.closeCredentialRound()

        // The key replaced by B, still inside the window. B's own lookup
        // confirms B, and neither the failure nor a cold start reads A's.
        keychain.set("mgmt-key-b", account: "grok-management")
        let keyB = AttributionFingerprint.of("mgmt-key-b")
        _ = await provider.isAvailable(account)
        var switched: Error?
        do { _ = try await provider.refresh(account) } catch { switched = error }
        let heldAsB = QuotaModel.ownerships(of: provider)
        #expect(heldAsB.contains(keyB))
        #expect(!heldAsB.contains(keyA))
        let asB = store.merging(failed, failure: switched, ownership: nil, ownerships: heldAsB)
        #expect(asB.snapshot == nil)
        let restored = LastSuccessfulSnapshots(url: url).restoring(
            [QuotaRow(id: "grok-team")], ownerships: ["grok-team": [keyB]])
        #expect(restored[0].snapshot == nil)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("mgmt-key-a"))
        #expect(!text.contains("mgmt-key-b"))
    }
}

private extension QuotaRow {
    init(id: String, snapshot: UsageSnapshot) {
        self.init(id: id)
        self.snapshot = snapshot
        available = true
    }
}
