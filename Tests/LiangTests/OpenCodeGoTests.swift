import CSQLite
import DataSources
import Foundation
import LiangCore
import LiangSupport
@testable import LiangUI
import Observation
import Providers
import Quotas
import Testing
@testable import Liang

/// The shipped Go definition and shared lifecycle, entirely under a temporary
/// home. No real credentials, commands, keychain or network are used.
@MainActor
struct OpenCodeGoTests {
    nonisolated private static let answer = #"{"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-11-11T15:02:32Z"},"weekly":{"status":"ok","percent":4,"resetsAt":"2026-11-16T00:00:00Z"},"monthly":{"status":"ok","percent":2,"resetsAt":"2026-12-06T06:29:51Z"}}}"#

    private actor RequestGate {
        private var entered = false
        private var arrival: CheckedContinuation<Void, Never>?
        private var release: CheckedContinuation<Void, Never>?

        func pause() async {
            entered = true
            arrival?.resume()
            arrival = nil
            await withCheckedContinuation { release = $0 }
        }

        func waitUntilEntered() async {
            if !entered { await withCheckedContinuation { arrival = $0 } }
        }

        func resume() { release?.resume(); release = nil }
    }

    private final class Network: NetworkClient, @unchecked Sendable {
        private let lock = NSLock()
        private var body = OpenCodeGoTests.answer
        private var status = 200
        private var retryAfter: String? = "600"
        private var failing = false
        private var count = 0
        private var sent: URLRequest?
        private var gate: RequestGate?

        var requests: Int { lock.withLock { count } }
        var lastRequest: URLRequest? { lock.withLock { sent } }
        func reply(_ body: String, status: Int = 200, retryAfter: String? = "600") {
            lock.withLock { self.body = body; self.status = status; self.retryAfter = retryAfter; self.failing = false }
        }
        func fail() { lock.withLock { failing = true } }
        func pauseNextRequest(at gate: RequestGate) { lock.withLock { self.gate = gate } }

        func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let (body, status, failing, retryAfter, gate) = lock.withLock {
                count += 1
                sent = request
                defer { self.gate = nil }
                return (self.body, self.status, self.failing, self.retryAfter, self.gate)
            }
            await gate?.pause()
            if failing { throw URLError(.notConnectedToInternet) }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                   headerFields: status == 429 ? retryAfter.map { ["Retry-After": $0] } : nil)!)
        }
    }

    private struct CLI: CLIExecutor {
        func locate(_ binary: String) -> String? { nil }
        func execute(binary: String, args: [String], input: String?, timeout: TimeInterval,
                     workingDirectory: URL?, autoResponses: [String: String]) async throws -> CLIResult {
            throw UsageError.executionFailed("An offline Go test must not start a command")
        }
    }

    private struct Transport: RPCTransport {
        func send(_ data: Data) throws {}
        func receive() async throws -> Data { Data() }
        func close() {}
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_794_398_400) // 2026-11-11, before fixture resets.
        func now() -> Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
    }

    @MainActor
    private final class Fixture {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("liang-go-\(UUID().uuidString)")
        let network = Network()
        let clock = Clock()
        var database: URL { home.appendingPathComponent(".local/share/opencode/opencode.db") }
        var legacy: URL { home.appendingPathComponent(".local/share/opencode/auth.json") }
        var snapshotURL: URL { home.appendingPathComponent("state/quota-snapshots.json") }

        func cleanup() { try? FileManager.default.removeItem(at: home) }

        func sql(_ sql: String, at url: URL? = nil) throws {
            let url = url ?? database
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var databaseHandle: OpaquePointer?
            guard sqlite3_open(url.path, &databaseHandle) == SQLITE_OK else {
                sqlite3_close(databaseHandle)
                throw UsageError.executionFailed("Could not open synthetic database")
            }
            defer { sqlite3_close(databaseHandle) }
            guard sqlite3_exec(databaseHandle, sql, nil, nil, nil) == SQLITE_OK else {
                throw UsageError.executionFailed("Could not prepare synthetic credentials")
            }
        }

        func setKey(_ key: String?, at url: URL? = nil) throws {
            try sql("CREATE TABLE IF NOT EXISTS credential(integration_id TEXT, active INTEGER, value TEXT); DELETE FROM credential;", at: url)
            if let key {
                // All callers use the synthetic constants in this file.
                try sql("INSERT INTO credential VALUES ('opencode-go', 1, '{\"type\":\"key\",\"key\":\"\(key)\"}');", at: url)
            }
        }

        func writeLegacy(_ json: String = #"{"opencode-go":{"type":"api","key":"synthetic-legacy"}}"#) throws {
            try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: legacy)
        }

        func provider(history: UsageHistory? = nil, environment: [String: String] = [:]) throws -> Provider {
            let definition = try ProviderFactory.builtIn("opencode-go")
            let network = network, home = home, clock = clock
            return Provider(definition: definition, settings: InMemoryProviderSettings(), makeDataSource: { source, _ in
                DataSources.make(source, providerId: definition.id, cliExecutor: CLI(), network: network,
                                 makeTransport: { _, _, _, _ in Transport() }, security: { _ in (44, "") },
                                 scripts: ProviderFactory.builtInScripts, environment: { environment[$0] },
                                 homeDirectory: home, now: { clock.now() })
            }, usageHistory: history, isExecutable: { _ in false }, locate: { _ in nil })
        }

        func model(history: UsageHistory? = nil, environment: [String: String] = [:]) throws -> QuotaModel {
            QuotaModel(providers: ["opencode-go": try provider(history: history, environment: environment)], sourceIDs: ["opencode-go"],
                       snapshots: LastSuccessfulSnapshots(url: snapshotURL), now: { [clock] in clock.now() })
        }

        func history() throws -> UsageHistory {
            let directory = home.appendingPathComponent("logs")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let timestamp = ISO8601DateFormatter().string(from: clock.now().addingTimeInterval(-60))
            let line = #"{"at":"\#(timestamp)","model":"synthetic-model","in":123,"out":45}"#
            try Data(line.utf8).write(to: directory.appendingPathComponent("session.jsonl"))
            let definition = UsageLog.Definition(records: .init(files: "~/logs/*.jsonl", at: "$.at", model: "$.model",
                                                               tokens: .init(input: "$.in", output: "$.out")))
            return UsageHistory(log: DataSources.makeUsageLog(definition, environment: { _ in nil }, homeDirectory: home,
                                                              now: { [clock] in clock.now() }))
        }
    }

    @Test func mapsAllThreeWindowsWithoutMoneyAndReadsTheDatabaseWithoutWriting() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let before = try Data(contentsOf: fixture.database)
        let model = try fixture.model()
        await model.refresh(manual: true)
        let quotas = try #require(model.rows[0].snapshot?.quotas)
        #expect(quotas.map(\.percentRemaining) == [100, 96, 98])
        #expect(quotas.map(\.quotaType) == [.timeLimit("滚动"), .timeLimit("本周"), .timeLimit("本月")])
        let iso = ISO8601DateFormatter()
        #expect(quotas.compactMap(\.resetsAt).map { iso.string(from: $0) }
                == ["2026-11-11T15:02:32Z", "2026-11-16T00:00:00Z", "2026-12-06T06:29:51Z"])
        #expect(quotas.allSatisfy { $0.dollarUsed == nil && $0.dollarCap == nil && $0.dollarRemaining == nil })
        #expect(model.rows[0].tightest?.percentRemaining == 96)
        #expect(!model.rows[0].isUsageOnly)
        #expect(fixture.network.lastRequest?.httpMethod == "GET")
        #expect(fixture.network.lastRequest?.url?.absoluteString == "https://opencode.ai/zen/go/v1/usage")
        #expect(fixture.network.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-a")
        #expect(try Data(contentsOf: fixture.database) == before)
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Library/Application Support/Liang/opencode-go-throttle.json").path))
    }

    @Test func unknownResponseFieldsDoNotBreakKnownWindows() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let extra = Self.answer.replacingOccurrences(of: #""rolling":{"#,
                                                     with: #""future":{"status":"new"},"rolling":{"extra":true,"#)
        fixture.network.reply(extra)
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas.map(\.percentRemaining) == [100, 96, 98])
        #expect(model.rows[0].error == nil)
    }

    @Test(arguments: [
        "{}", "[]", "not-json", #"{"usage":{}}"#,
        answer.replacingOccurrences(of: #""monthly":"#, with: #""future-window":"#),
        answer.replacingOccurrences(of: #""status":"ok","#, with: ""),
        answer.replacingOccurrences(of: #""resetsAt":"2026-11-16T00:00:00Z""#, with: #""future":true"#),
        answer.replacingOccurrences(of: #""percent":4,"# , with: ""),
        answer.replacingOccurrences(of: #""status":"ok""#, with: #""status":"unexpected""#),
        answer.replacingOccurrences(of: #""percent":4"#, with: #""percent":null"#),
        answer.replacingOccurrences(of: #""percent":4"#, with: #""percent":true"#),
        answer.replacingOccurrences(of: #""percent":4"#, with: #""percent":"NaN""#),
        answer.replacingOccurrences(of: #""percent":4"#, with: #""percent":101"#),
        answer.replacingOccurrences(of: #""percent":4"#, with: #""percent":-1"#),
        answer.replacingOccurrences(of: "2026-11-16T00:00:00Z", with: "not-a-date")
    ])
    func malformedWindowKeepsTheCompleteLastSuccess(_ body: String) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model()
        await model.refresh(manual: true)
        let original = try #require(model.rows[0].snapshot)
        fixture.network.reply(body)
        fixture.clock.advance(180)
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas == original.quotas)
        #expect(model.rows[0].snapshot?.capturedAt == original.capturedAt)
        #expect(model.rows[0].staleness?.reason == .decoding)
        #expect(model.lastRefresh == original.capturedAt)
        let cold = try fixture.model()
        #expect(cold.rows[0].snapshot?.quotas == original.quotas)
    }

    @Test func malformedFirstResponseReportsFailureInsteadOfInventingQuota() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        fixture.network.reply("{}")
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot == nil)
        #expect(QuotaText.summary(of: model.rows[0]) == "读取失败")
        #expect(model.lastRefresh == nil)
    }

    @Test func rateLimitWindowKeepsTheSameAccountsSnapshotAndRejectsNewKeyReuse() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model()
        await model.refresh(manual: true)
        let original = try #require(model.rows[0].snapshot)
        fixture.network.reply("{}", status: 429)
        fixture.clock.advance(180)
        await model.refresh(manual: true)
        #expect(model.rows[0].staleness?.reason == .rateLimited)
        #expect(model.rows[0].snapshot?.quotas == original.quotas)
        let hits = fixture.network.requests
        fixture.clock.advance(180)
        await model.refresh(manual: true)
        #expect(fixture.network.requests == hits)
        #expect(model.rows[0].snapshot?.quotas == original.quotas)
        try fixture.setKey("synthetic-b")
        await model.refresh(manual: true)
        #expect(fixture.network.requests == hits)
        #expect(model.rows[0].snapshot == nil)
        #expect(model.rows[0].staleness == nil)
        fixture.clock.advance(901)
        fixture.network.reply(Self.answer)
        await model.refresh(manual: true)
        #expect(fixture.network.requests == hits + 1)
        #expect(model.rows[0].snapshot != nil)
        #expect(fixture.network.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-b")
    }

    @Test func networkFailureAndColdStartRetainOnlyTheCurrentKeysLastSuccess() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model()
        await model.refresh(manual: true)
        let original = try #require(model.rows[0].snapshot)
        let cold = try fixture.model()
        #expect(cold.rows[0].snapshot?.quotas == original.quotas)
        #expect(cold.rows[0].staleness == nil)
        fixture.network.fail()
        fixture.clock.advance(180)
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas == original.quotas)
        #expect(model.rows[0].staleness?.reason == .network)
        let failedCold = try fixture.model()
        #expect(failedCold.rows[0].staleness?.reason == .network)
        try fixture.setKey("synthetic-b")
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot == nil)
        #expect(try fixture.model().rows[0].snapshot == nil)
        try fixture.setKey("synthetic-a")
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas == original.quotas)
        let stored = try String(contentsOf: fixture.snapshotURL, encoding: .utf8)
        #expect(!stored.contains("synthetic-a"))
        #expect(!stored.contains("synthetic-b"))
    }

    @Test func deletingGoKeyDoesNotResurrectLegacyAuthAndPreservesUsage() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        try fixture.writeLegacy()
        let model = try fixture.model(history: fixture.history())
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot != nil)
        try fixture.setKey(nil)
        let hits = fixture.network.requests
        await model.refresh(manual: true)
        #expect(fixture.network.requests == hits)
        #expect(model.rows[0].snapshot == nil)
        #expect(model.rows[0].quotaUnavailable)
        #expect(model.rows[0].available)
        #expect(model.rows[0].today == 168)
        #expect(QuotaText.summary(of: model.rows[0]) == "本机未配置")
        #expect(try fixture.model().rows[0].snapshot == nil)
    }

    @Test func legacyAuthIsReadWithoutWritingWhenNoV2CredentialTableExists() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.writeLegacy()
        try fixture.sql("CREATE TABLE message(id TEXT);")
        let before = try Data(contentsOf: fixture.legacy)
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas.count == 3)
        #expect(fixture.network.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-legacy")
        #expect(try Data(contentsOf: fixture.legacy) == before)
    }

    @Test func multipleActiveAccountsAreNotGuessed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        try fixture.sql("INSERT INTO credential VALUES ('opencode-go', 1, '{\"type\":\"key\",\"key\":\"synthetic-b\"}');")
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 0)
        #expect(model.rows[0].snapshot == nil)
        #expect(model.rows[0].quotaUnavailable)
    }

    @Test func inactiveGoCredentialDoesNotFallBackToLegacyAuth() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-inactive")
        try fixture.sql("UPDATE credential SET active = 0;")
        try fixture.writeLegacy()
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 0)
        #expect(model.rows[0].snapshot == nil)
        #expect(model.rows[0].quotaUnavailable)
    }

    @Test(arguments: ["xdg", "absolute-db", "relative-db"])
    func openCodePathOverridesAreRespected(_ variant: String) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let environment: [String: String]
        let database: URL
        switch variant {
        case "xdg":
            let data = fixture.home.appendingPathComponent("custom-data")
            environment = ["XDG_DATA_HOME": data.path]
            database = data.appendingPathComponent("opencode/opencode.db")
        case "absolute-db":
            database = fixture.home.appendingPathComponent("custom-store/go.db")
            environment = ["OPENCODE_DB": database.path]
        default:
            environment = ["OPENCODE_DB": "custom-go.db"]
            database = fixture.home.appendingPathComponent(".local/share/opencode/custom-go.db")
        }
        try fixture.setKey("synthetic-override", at: database)
        // A different key at the standard location must not win the override.
        try fixture.setKey("synthetic-default")
        let before = try Data(contentsOf: database)
        let model = try fixture.model(environment: environment)
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas.count == 3)
        #expect(fixture.network.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-override")
        #expect(try Data(contentsOf: database) == before)
    }

    @Test func goQuotaShowsWithoutASharedPlan() throws {
        var go = QuotaRow(id: "opencode-go")
        go.available = true
        go.snapshot = UsageSnapshot(providerId: go.id, quotas: [
            UsageQuota(percentRemaining: 20, quotaType: .weekly, providerId: go.id)
        ], capturedAt: Date())
        for make in [{ AppModel(core: QuotaModel(syntheticRows: $0)) }, AppModel.synthetic(rows:)] {
            let app = make([go])
            #expect(app.plan(for: go.id) == nil)
            #expect(app.displayPlan(for: go) == nil)
            #expect(app.shownPersonal.first?.tightest?.percentRemaining == 20)
            #expect(SourceRingReading(row: go, plan: nil).value == "20%")
        }
    }

    @Test func zenAndOtherKeysAreNeverSentAsGoCredentials() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.writeLegacy(#"{"opencode":{"type":"api","key":"synthetic-zen"},"other-gateway":{"type":"api","key":"synthetic-other"}}"#)
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 0)
        #expect(model.rows[0].quotaUnavailable)
        try fixture.setKey(nil)
        try fixture.sql("INSERT INTO credential VALUES ('other-gateway', 1, '{\"type\":\"key\",\"key\":\"synthetic-other\"}');")
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 0)
        #expect(model.rows[0].snapshot == nil)
    }
    @Test func automaticRefreshWaitsFifteenMinutesAndColdStartKeepsFreshSnapshot() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model(history: fixture.history())
        await model.refresh()
        let original = try #require(model.rows[0].snapshot)
        #expect(fixture.network.requests == 1)
        for _ in 0..<4 {
            fixture.clock.advance(180)
            await model.refresh()
            #expect(fixture.network.requests == 1)
            #expect(model.rows[0].snapshot?.capturedAt == original.capturedAt)
            #expect(model.rows[0].staleness == nil)
            #expect(model.rows[0].today == 168)
        }
        let cold = try fixture.model()
        #expect(cold.rows[0].staleness == nil)
        await cold.refresh()
        #expect(fixture.network.requests == 1)
        fixture.clock.advance(179)
        await cold.refresh()
        #expect(fixture.network.requests == 1)
        fixture.clock.advance(1)
        await cold.refresh()
        #expect(fixture.network.requests == 2)
        #expect(cold.rows[0].staleness == nil)
    }

    @Test func manualRefreshBypassesScheduleAndRestartsAutomaticInterval() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model()
        await model.refresh()
        fixture.clock.advance(180)
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 2)
        fixture.clock.advance(899)
        await model.refresh()
        #expect(fixture.network.requests == 2)
        fixture.clock.advance(1)
        await model.refresh()
        #expect(fixture.network.requests == 3)
    }

    @Test(arguments: [false, true])
    func overlappingManualCallsQueueOnlyAfterAnAutomaticPass(_ firstIsManual: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model()
        let firstGate = RequestGate()
        fixture.network.pauseNextRequest(at: firstGate)
        let first = Task { await model.refresh(manual: firstIsManual) }
        await firstGate.waitUntilEntered()
        var started = 0
        let callers = (0..<3).map { _ in
            Task { @MainActor in
                started += 1
                await model.refresh(manual: true)
            }
        }
        while started < 3 { await Task.yield() }
        #expect(fixture.network.requests == 1)
        if !firstIsManual {
            let manualGate = RequestGate()
            fixture.network.pauseNextRequest(at: manualGate)
            await firstGate.resume()
            await manualGate.waitUntilEntered()
            let late = Task { @MainActor in
                started += 1
                await model.refresh(manual: true)
            }
            while started < 4 { await Task.yield() }
            await manualGate.resume()
            await late.value
        } else {
            await firstGate.resume()
        }
        await first.value
        for caller in callers { await caller.value }
        #expect(fixture.network.requests == (firstIsManual ? 1 : 2))
        #expect(!model.isRefreshing)
        // A later click must not join a completed task or lose its request.
        await model.refresh(manual: true)
        #expect(fixture.network.requests == (firstIsManual ? 2 : 3))
    }

    @Test(arguments: ["busy", "unreadable", "deleted", "switched"])
    func scheduledWaitDoesNotReadCredentialsOrAlterTheSavedQuota(_ change: String) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model(history: fixture.history())
        await model.refresh()
        let original = try #require(model.rows[0].snapshot)
        let saved = try Data(contentsOf: fixture.snapshotURL)
        var lockHandle: OpaquePointer?
        defer {
            if let lockHandle {
                sqlite3_exec(lockHandle, "ROLLBACK", nil, nil, nil)
                sqlite3_close(lockHandle)
            }
        }
        if change == "busy" {
            #expect(sqlite3_open(fixture.database.path, &lockHandle) == SQLITE_OK)
            #expect(sqlite3_exec(lockHandle, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
        } else if change == "unreadable" {
            try fixture.sql("UPDATE credential SET value = 'not-json';")
        } else {
            try fixture.setKey(change == "deleted" ? nil : "synthetic-b")
        }
        fixture.clock.advance(180)
        await model.refresh()
        #expect(fixture.network.requests == 1)
        #expect(model.rows[0].snapshot?.capturedAt == original.capturedAt)
        #expect(model.rows[0].staleness == nil)
        #expect(!model.rows[0].quotaUnavailable)
        #expect(model.rows[0].today == 168)
        #expect(try Data(contentsOf: fixture.snapshotURL) == saved)
        // An actual manual pass must confirm the credential again.
        fixture.network.fail()
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot == nil)
        #expect(fixture.network.requests == (change == "switched" ? 2 : 1))
    }

    @Test func firstFailureAlsoPacesAutomaticRetries() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        fixture.network.fail()
        let model = try fixture.model()
        await model.refresh()
        fixture.clock.advance(899)
        await model.refresh()
        #expect(fixture.network.requests == 1)
        #expect(model.rows[0].snapshot == nil)
        fixture.clock.advance(1)
        await model.refresh()
        #expect(fixture.network.requests == 2)
    }

    @Test(arguments: [Optional<String>.none, "inf", "600", "3600", "Wed, 11 Nov 2026 13:00:00 GMT"])
    func manualAndColdRefreshCannotBypassBackoff(_ header: String?) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let model = try fixture.model()
        await model.refresh()
        let original = try #require(model.rows[0].snapshot)
        fixture.network.reply("{}", status: 429, retryAfter: header)
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 2)
        #expect(model.rows[0].staleness?.reason == .rateLimited)
        let cold = try fixture.model()
        fixture.clock.advance(899)
        fixture.network.reply(Self.answer)
        await cold.refresh(manual: true)
        await model.refresh(manual: true)
        #expect(fixture.network.requests == 2)
        #expect(cold.rows[0].snapshot?.capturedAt == original.capturedAt)
        #expect(cold.rows[0].staleness?.reason == .rateLimited)
        let expectedWait: TimeInterval
        if header == "3600" { expectedWait = 3600 }
        else if header?.contains("GMT") == true {
            expectedWait = try #require(ISO8601DateFormatter().date(from: "2026-11-11T13:00:00Z")).timeIntervalSince(original.capturedAt)
        } else { expectedWait = QuotaRefreshPolicy.automaticInterval }
        fixture.clock.advance(expectedWait - 899)
        await cold.refresh(manual: true)
        #expect(fixture.network.requests == 3)
        #expect(cold.rows[0].staleness == nil)
    }

    private func probeFailure(_ fixture: Fixture) async throws -> String {
        do {
            let provider = try fixture.provider()
            _ = try await #require(provider.dataSources(for: provider.defaultAccount).first).fetchUsage()
            Issue.record("Expected a failed offline probe")
            return ""
        } catch let error as DataSourceError {
            return error.probeDescription
        }
    }

    @Test func probeDistinguishesMissingUnreadableNetworkAndParseFailuresWithoutSecrets() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        #expect(try await probeFailure(fixture) == "未配置")
        try fixture.writeLegacy("not-json-synthetic-secret")
        #expect(try await probeFailure(fixture) == "凭据读取失败")
        try fixture.setKey("synthetic-secret")
        fixture.network.fail()
        #expect(try await probeFailure(fixture) == "网络或 DNS 失败（代码 -1009）")
        fixture.network.reply("not-json-synthetic-secret")
        #expect(try await probeFailure(fixture) == "解析失败")
        try fixture.sql("UPDATE credential SET value = 'not-json-synthetic-secret';")
        #expect(try await probeFailure(fixture) == "凭据读取失败")
    }

    @Test(arguments: [401, 403, 429, 500])
    func probeReportsTheActualHTTPStatus(_ status: Int) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-secret")
        fixture.network.reply("synthetic-secret", status: status)
        #expect(try await probeFailure(fixture) == "HTTP 状态码：\(status)")
    }

    @Test func expiredColdSnapshotRefreshesImmediatelyAndScheduledSkipsKeepRealFailure() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.setKey("synthetic-a")
        let first = try fixture.model()
        await first.refresh()
        fixture.clock.advance(QuotaRefreshPolicy.automaticInterval)
        let cold = try fixture.model()
        #expect(cold.rows[0].staleness?.reason == .restored)
        fixture.network.fail()
        await cold.refresh()
        #expect(fixture.network.requests == 2)
        #expect(cold.rows[0].staleness?.reason == .network)
        fixture.clock.advance(180)
        await cold.refresh()
        #expect(fixture.network.requests == 2)
        #expect(cold.rows[0].staleness?.reason == .network)
    }

}
