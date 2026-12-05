import DataSources
import Foundation
import LiangCore
import LiangSupport
import LiangUI
import Observation
import Providers
import Quotas
import Testing
@testable import Liang

/// Exercises the public shared model with shipped provider definitions. All
/// connections are substitutes and all files live under a fresh temporary home.
@MainActor
struct SharedQuotaModelTests {
    private final class Keychain: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        private var count = 0
        private(set) var unexpectedCalls = 0

        /// The Other-group Kimi key (service "Liang Coding Plan", account "kimi").
        func set(_ value: String?) { lock.withLock { self.value = value } }
        func setOtherKimi(_ value: String?) { set(value) }
        var reads: Int { lock.withLock { count } }

        func call(_ arguments: [String]) -> (status: Int32, output: String) {
            lock.withLock {
                guard arguments == ["find-generic-password", "-s", "Liang Coding Plan", "-a", "kimi", "-w"] else {
                    unexpectedCalls += 1
                    return (44, "")
                }
                count += 1
                guard let value else { return (44, "") }
                return (0, value)
            }
        }
    }

    private final class Network: NetworkClient, @unchecked Sendable {
        private let lock = NSLock()
        private var failing = false
        private var otherRequests: [URLRequest] = []
        private var otherResponse = (status: 200, body: """
            {"membership":{"level":"Andante"},"usages":{
                "limit_5h":{"used_ratio":0.25,"reset_time":"2026-11-08T18:30:00.123Z"},
                "limit_7d":{"used_ratio":"0.50","reset_time":"2026-11-16T00:00:00+08:00"},
                "limit_month_total":{"used_ratio":"0.10","reset_time":"2026-12-01T00:00:00Z"}
            }}
            """, headers: [String: String]())

        func setFailing(_ value: Bool) { lock.withLock { failing = value } }
        var requests: Int { lock.withLock { otherRequests.count } }
        var kimiRequests: [URLRequest] { lock.withLock { otherRequests } }

        func setOtherResponse(_ status: Int, body: String = "", headers: [String: String] = [:]) {
            lock.withLock { otherResponse = (status, body, headers) }
        }

        func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
            guard let url = request.url, url.host == "api.kimi.com" else {
                Issue.record("Unexpected request host")
                throw URLError(.unsupportedURL)
            }
            let reply = try lock.withLock {
                otherRequests.append(request)
                if failing { throw URLError(.timedOut) }
                return otherResponse
            }
            return (Data(reply.body.utf8), HTTPURLResponse(url: url, statusCode: reply.status,
                                                          httpVersion: nil, headerFields: reply.headers)!)
        }
    }

    private struct CLI: CLIExecutor {
        func locate(_ binary: String) -> String? { nil }
        func execute(binary: String, args: [String], input: String?, timeout: TimeInterval,
                     workingDirectory: URL?, autoResponses: [String: String]) async throws -> CLIResult {
            throw UsageError.noData
        }
    }

    private struct Transport: RPCTransport {
        func send(_ data: Data) throws {}
        func receive() async throws -> Data { Data() }
        func close() {}
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_793_708_000)
        func now() -> Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    @MainActor
    private final class Fixture {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("liang-core-\(UUID().uuidString)")
        let keychain = Keychain()
        let network = Network()
        let clock = Clock()
        var snapshotURL: URL { home.appendingPathComponent("state/quota-snapshots.json") }


        func provider(id: String = "kimi-other", history: UsageHistory? = nil) throws -> Provider {
            let definition = try ProviderFactory.builtIn(id)
            let keychain = keychain, network = network, home = home, clock = clock
            return Provider(
                definition: definition,
                settings: InMemoryProviderSettings(),
                makeDataSource: { source, _ in
                    DataSources.make(source, providerId: definition.id, cliExecutor: CLI(), network: network,
                                     makeTransport: { _, _, _, _ in Transport() },
                                     security: { keychain.call($0) }, scripts: ProviderFactory.builtInScripts,
                                     environment: { _ in nil }, homeDirectory: home, now: { clock.now() })
                },
                usageHistory: history,
                isExecutable: { _ in false }, locate: { _ in nil }
            )
        }

        func model(id: String = "kimi-other", history: UsageHistory? = nil) throws -> QuotaModel {
            let provider = try provider(id: id, history: history)
            return QuotaModel(providers: [id: provider], sourceIDs: [id],
                              snapshots: LastSuccessfulSnapshots(url: snapshotURL), now: { [clock] in clock.now() })
        }

        func history() throws -> UsageHistory {
            let directory = home.appendingPathComponent("logs")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let timestamp = ISO8601DateFormatter().string(from: clock.now().addingTimeInterval(-600))
            let line = #"{"at":"\#(timestamp)","model":"test-model","in":1000,"out":500,"cache":50}"#
            try line.write(to: directory.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)
            let definition = UsageLog.Definition(records: .init(files: "~/logs/*.jsonl", at: "$.at", model: "$.model",
                                                               tokens: .init(input: "$.in", output: "$.out", cacheWrite: "$.cache")))
            let log = DataSources.makeUsageLog(definition, environment: { _ in nil }, homeDirectory: home,
                                               now: { [clock] in clock.now() })
            return UsageHistory(log: log)
        }
    }

    @Test func otherKimiDefinitionHasOneKeychainSourceAndNoPersonalHistory() throws {
        let definition = try #require(ProviderFactory.builtInDefinitions["kimi-other"])
        #expect(QuotaModel.other.contains(definition.id))
        #expect(!QuotaModel.personal.contains(definition.id))
        #expect(QuotaModel.usageOnly == ["kimi"])
        #expect(definition.usageHistory == nil)
        #expect(definition.dataSources.map(\.kind) == ["api"])
        let source = try #require(definition.dataSource("api"))
        #expect(source.fallback == nil && source.fallbackOn.isEmpty)
        #expect(source.credential == .keychain(.init(service: "Liang Coding Plan", account: "kimi", fields: ["token": "$"])))
    }

    @Test func otherKimiReadsTheReportedFiveHourAndWeeklyWindows() async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        fixture.network.setOtherResponse(200, body: """
            {
                "usages": {
                    "limit_5h": {"used_ratio": 0, "reset_time": "2026-11-10T14:20:30Z"},
                    "limit_7d": {"used_ratio": 0, "reset_time": "2026-11-16T00:00:00Z"}
                },
                "usage": {"remaining": "100", "limit": "100", "resetTime": "2026-11-16T00:00:00.912345Z"},
                "limits": [{
                    "window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                    "detail": {"remaining": "100", "limit": "100", "resetTime": "2026-11-10T14:20:30.912345Z"}
                }]
            }
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        let quotas = QuotaText.quotas(of: model.rows[0])
        #expect(fixture.network.kimiRequests.count == 1)
        #expect(quotas.map(Format.quotaLabel) == ["5 小时", "本周"])
        #expect(quotas.map(\.percentRemaining) == [100, 100])
        #expect(quotas.map(\.windowDuration) == [18_000, 604_800])
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        #expect(quotas.map(\.resetsAt) == [
            formatter.date(from: "2026-11-10T14:20:30.912Z"),
            formatter.date(from: "2026-11-16T00:00:00.912Z"),
        ])
    }

    @Test(arguments: [true, false])
    func otherKimiUsesCountsWhenTheSummaryReportsZeroUsed(_ weeklyExhausted: Bool) async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        let weeklyUsed = weeklyExhausted ? 100 : 25
        let sessionRemaining = weeklyExhausted ? 60 : 0
        fixture.network.setOtherResponse(200, body: """
            {
                "usages": {
                    "limit_5h": {"used_ratio": 0},
                    "limit_7d": {"used_ratio": "0", "reset_time": "2026-11-16T00:00:01Z"}
                },
                "usage": {"used": "\(weeklyUsed)", "limit": "100", "resetTime": "2026-11-16T00:00:00.912345Z"},
                "limits": [{
                    "window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                    "detail": {"remaining": \(sessionRemaining), "limit": 100, "resetTime": "2026-11-10T14:20:30Z"}
                }]
            }
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        let quotas = QuotaText.quotas(of: model.rows[0])
        #expect(quotas.map(\.quotaType) == [.session, .weekly])
        #expect(quotas.map(\.percentRemaining) == (weeklyExhausted ? [60, 0] : [0, 75]))
        #expect(quotas.first?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-10T14:20:30Z"))
    }

    @Test func otherKimiKeepsTheNewFiveHourSummaryWhenTheOnlyCountIsOld() async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        fixture.network.setOtherResponse(200, body: """
            {
                "usages": {"limit_5h": {"used_ratio": 0, "reset_time": "2026-11-25T14:00:00Z"}},
                "limits": [{
                    "window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                    "detail": {"remaining": 0, "limit": 100, "resetTime": "2026-11-25T09:00:00Z"}
                }]
            }
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        let quotas = QuotaText.quotas(of: model.rows[0])
        #expect(quotas.map(\.quotaType) == [.session])
        #expect(quotas.map(\.percentRemaining) == [100])
        #expect(quotas.map(\.resetsAt) == [ISO8601DateFormatter().date(from: "2026-11-25T14:00:00Z")])
    }

    @Test(arguments: [
        ("2026-11-25T14:00:00Z", ["2026-11-25T14:00:01Z"], 25.0, "2026-11-25T14:00:01.000Z"),
        ("2026-11-25T14:00:00Z", ["2026-11-25T14:00:01.001Z"], 100.0, "2026-11-25T14:00:00.000Z"),
        ("2026-11-25T14:00:00Z", ["2026-11-25T09:00:00Z", "2026-11-25T14:00:00.912345Z"], 25.0, "2026-11-25T14:00:00.912Z"),
        ("2026-11-25T14:00:00Z", ["2026-11-25T14:00:00.912345Z", "2026-11-25T09:00:00Z"], 25.0, "2026-11-25T14:00:00.912Z"),
        (nil, ["2026-11-25T14:00:00Z"], 25.0, "2026-11-25T14:00:00.000Z"),
        ("2026-11-25T14:00:00Z", [nil], 25.0, "2026-11-25T14:00:00.000Z"),
        ("2026-11-25T14:00:00Z", ["2026-11-25T09:00:00Z", nil], 100.0, "2026-11-25T14:00:00.000Z"),
        ("2026-11-25T14:00:00Z", ["2026-11-25T14:00:00Z", "2026-11-25T14:00:01Z"], 100.0, "2026-11-25T14:00:00.000Z"),
    ] as [(String?, [String?], Double, String)])
    func otherKimiKeepsFiveHourCountPrecedence(_ summaryReset: String?, _ detailResets: [String?],
                                                 _ expectedRemaining: Double, _ expectedReset: String) async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        let summaries = summaryReset.map { #"{"limit_5h":{"used_ratio":0,"reset_time":"\#($0)"}}"# } ?? "{}"
        let limits = detailResets.map { reset in
            let resetField = reset.map { #", "resetTime": "\#($0)""# } ?? ""
            let remaining = reset == "2026-11-25T09:00:00Z" ? 0 : 25
            return """
                {"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                 "detail": {"remaining": \(remaining), "limit": 100\(resetField)}}
                """
        }
        fixture.network.setOtherResponse(200, body: """
            {"usages": \(summaries), "limits": [\(limits.joined(separator: ","))]}
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        let quotas = QuotaText.quotas(of: model.rows[0])
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        let reset = try #require(formatter.date(from: expectedReset))
        #expect(quotas.map(\.quotaType) == [.session])
        #expect(quotas.map(\.percentRemaining) == [expectedRemaining])
        #expect(quotas.map(\.resetsAt) == [reset])
    }

    @Test(arguments: [
        ("2026-11-16T00:00:02Z", "2026-12-01T00:00:00Z", 80.0),
        ("2026-12-01T00:00:00Z", "2026-12-01T00:00:00Z", 0.0),
        ("2026-11-16T00:00:00Z", "2026-11-16T00:00:00Z", 80.0),
    ])
    func otherKimiMatchesAnUnlabelledBucketOnlyToItsReset(_ reset: String, _ monthReset: String,
                                                           _ monthRemaining: Double) async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        fixture.network.setOtherResponse(200, body: """
            {
                "usages": {
                    "limit_7d": {"used_ratio": 0.25, "reset_time": "2026-11-16T00:00:00Z"},
                    "limit_month_total": {"used_ratio": 0.20, "reset_time": "\(monthReset)"}
                },
                "usage": {"used": "100", "limit": "100", "resetTime": "\(reset)"},
                "limits": [{
                    "window": {"duration": 60, "timeUnit": "TIME_UNIT_MINUTE"},
                    "detail": {"remaining": 0, "limit": 100, "resetTime": "2026-11-16T00:00:00Z"}
                }]
            }
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        let quotas = QuotaText.quotas(of: model.rows[0])
        #expect(quotas.map(\.quotaType) == [.weekly, .timeLimit("本月")])
        #expect(quotas.map(\.percentRemaining) == [75, monthRemaining])
    }

    @Test func otherKimiLeavesAnUnidentifiedBucketUnknown() async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        fixture.network.setOtherResponse(200, body: """
            {"usages": {}, "usage": {"used": "100", "limit": "100", "resetTime": "2026-11-16T00:00:00Z"}}
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        #expect(model.rows[0].snapshot == nil)
        #expect(QuotaText.summary(of: model.rows[0]) == "读取失败")
    }

    @Test func otherKimiFallsBackToRatiosForInvalidCounts() async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-kimi")
        fixture.network.setOtherResponse(200, body: """
            {
                "usages": {
                    "limit_5h": {"used_ratio": 0.40},
                    "limit_7d": {"used_ratio": 0.25, "reset_time": "2026-11-16T00:00:00Z"}
                },
                "usage": {"used": "100", "limit": "0", "resetTime": "2026-11-16T00:00:00Z"},
                "limits": [{
                    "window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                    "detail": {"used": " ", "remaining": -1, "limit": "100"}
                }]
            }
            """)
        let model = try fixture.model(id: "kimi-other")
        await model.refresh()

        let quotas = QuotaText.quotas(of: model.rows[0])
        #expect(quotas.map(\.quotaType) == [.session, .weekly])
        #expect(quotas.map(\.percentRemaining) == [60, 75])
    }

    @Test func otherKimiKeepsOnlyTheCurrentKeySnapshotAndHonorsRetryAfter() async throws {
        let fixture = Fixture()
        fixture.keychain.setOtherKimi("synthetic-other-a")
        let model = try fixture.model(id: "kimi-other")
        let app = AppModel(core: model, now: { fixture.clock.now() })
        await model.refresh()
        let original = try #require(model.rows.first?.snapshot)
        let cold = try fixture.model(id: "kimi-other")
        #expect(cold.rows[0].staleness?.reason == .restored)
        #expect(cold.rows[0].snapshot?.quotas == original.quotas)

        fixture.network.setOtherResponse(429, headers: ["Retry-After": "600"])
        await model.refresh(manual: true)
        #expect(app.showsOther)
        #expect(model.rows[0].snapshot?.quotas == original.quotas)
        #expect(model.rows[0].staleness?.reason == .rateLimited)
        fixture.clock.advance(599)
        await model.refresh()
        #expect(fixture.network.kimiRequests.count == 2)
        #expect(app.otherTightest?.percentRemaining == 50)

        fixture.keychain.setOtherKimi("synthetic-other-b")
        await model.refresh(manual: true)
        #expect(fixture.network.kimiRequests.count == 2)
        #expect(model.rows[0].snapshot == nil && model.rows[0].staleness == nil)
        #expect(app.showsOther && app.otherTightest == nil)
        #expect(try fixture.model(id: "kimi-other").rows[0].snapshot == nil)

        fixture.clock.advance(1)
        fixture.network.setOtherResponse(401, body: "synthetic-private-response")
        await model.refresh(manual: true)
        #expect(fixture.network.kimiRequests.count == 3)
        #expect(fixture.network.kimiRequests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-other-b")
        #expect(QuotaText.summary(of: model.rows[0]) == "其他 key 无效")
        #expect(model.rows[0].error?.contains("synthetic-private-response") == false)

        fixture.network.setOtherResponse(200, body: "synthetic-private-response")
        await model.refresh()
        #expect(model.rows[0].snapshot == nil)
        #expect(QuotaText.summary(of: model.rows[0]) == "读取失败")
        #expect(model.rows[0].error?.contains("synthetic-private-response") == false)

        fixture.network.setOtherResponse(200, body: #"{"usages":{"limit_5h":{"used_ratio":-1},"limit_7d":{"reset_time":"2026-11-16T00:00:00+08:00"}}}"#)
        await model.refresh()
        #expect(model.rows[0].snapshot == nil && app.otherTightest == nil)
        #expect(QuotaText.summary(of: model.rows[0]) == "读取失败")

        fixture.network.setOtherResponse(200, body: #"{"usages":{"limit_5h":{"used_ratio":" "},"limit_month_total":{"used_ratio":"1.2"}}}"#)
        await model.refresh()
        let windows = QuotaText.quotas(of: model.rows[0])
        #expect(windows.map(Format.quotaLabel) == ["本月"])
        #expect(windows.map(\.percentRemaining) == [0])
        #expect(windows.first?.resetsAt == nil)
        #expect(model.rows[0].staleness == nil)

        fixture.keychain.setOtherKimi(nil)
        let requests = fixture.network.kimiRequests.count
        await model.refresh(manual: true)
        #expect(fixture.network.kimiRequests.count == requests)
        #expect(!app.showsOther && model.rows[0].snapshot == nil && model.rows[0].quotaUnavailable)
        #expect(try fixture.model(id: "kimi-other").rows[0].snapshot == nil)
        #expect(fixture.keychain.unexpectedCalls == 0)
    }

    @Test func switchingAccountInTheRunningModelNeverShowsTheOldQuota() async throws {
        let fixture = Fixture()
        fixture.keychain.set("synthetic-account-a")
        let model = try fixture.model()
        await model.refresh(manual: true)
        let a = try #require(model.rows[0].snapshot)
        #expect(!a.quotas.isEmpty)
        #expect(model.lastRefresh == fixture.clock.now())

        fixture.clock.advance(60)
        fixture.keychain.set("synthetic-account-b")
        fixture.network.setFailing(true)
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot == nil)
        #expect(model.rows[0].staleness == nil)
        #expect(model.lastAttempt == fixture.clock.now())
        #expect(model.lastRefresh == a.capturedAt)
        let coldB = try fixture.model()
        #expect(coldB.rows[0].snapshot == nil)
        await coldB.refresh(manual: true)
        #expect(coldB.rows[0].snapshot == nil)

        fixture.keychain.set("synthetic-account-a")
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot?.quotas == a.quotas)
        #expect(model.rows[0].staleness != nil)
        #expect(fixture.keychain.unexpectedCalls == 0)
    }

    @Test func deletingCredentialIsolatesCacheInTheRunningModelAndAfterRestart() async throws {
        let fixture = Fixture()
        fixture.keychain.set("synthetic-account-a")
        let model = try fixture.model()
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot != nil)
        let saved = try Data(contentsOf: fixture.snapshotURL)
        let requests = fixture.network.requests

        fixture.keychain.set(nil)
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot == nil)
        #expect(!model.rows[0].available)
        #expect(fixture.network.requests == requests)
        #expect(try Data(contentsOf: fixture.snapshotURL) == saved)
        let cold = try fixture.model()
        #expect(cold.rows[0].snapshot == nil)
        await cold.refresh(manual: true)
        #expect(cold.rows[0].snapshot == nil)
        #expect(fixture.keychain.unexpectedCalls == 0)
    }

    @Test func deletingCredentialPreservesLocalHistoryButNotTheOldQuota() async throws {
        let fixture = Fixture()
        fixture.keychain.set("synthetic-account-a")
        let model = try fixture.model(history: fixture.history())
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot != nil)
        fixture.keychain.set(nil)
        await model.refresh(manual: true)
        #expect(model.rows[0].snapshot == nil)
        #expect(model.rows[0].available)
        #expect(model.rows[0].today == 1550)
    }

    @Test func onlyConfiguredProvidersAreReadAndRowsAreObservable() async throws {
        let chosen = Fixture(), unused = Fixture()
        chosen.keychain.set("synthetic-account-a")
        unused.keychain.set("synthetic-account-b")
        let model = try QuotaModel(providers: ["kimi-other": chosen.provider(), "unused": unused.provider()],
                                   sourceIDs: ["kimi-other"], snapshots: LastSuccessfulSnapshots(url: nil),
                                   now: { [clock = chosen.clock] in clock.now() })
        let changed = Flag()
        withObservationTracking { _ = model.rows } onChange: { changed.set() }
        await model.refresh(manual: true)
        #expect(changed.isSet)
        #expect(model.rows[0].snapshot != nil)
        #expect(unused.keychain.reads == 0)
        #expect(unused.network.requests == 0)
    }

    @Test func appFacadeObservesAndRefreshesTheSameSharedModel() async throws {
        let fixture = Fixture()
        fixture.keychain.set("synthetic-account-a")
        let shared = try fixture.model()
        let app = AppModel(core: shared)
        let changed = Flag()
        withObservationTracking { _ = app.rows } onChange: { changed.set() }
        await app.refresh()
        #expect(changed.isSet)
        #expect(app.rows[0].snapshot?.quotas == shared.rows[0].snapshot?.quotas)
        #expect(app.rows[0].snapshot != nil)
        #expect(app.lastRefresh == shared.lastRefresh)
    }

    @Test func ageBasedStalenessCanUseTheInjectedClock() async throws {
        let fixture = Fixture()
        fixture.keychain.set("synthetic-account-a")
        let model = try fixture.model()
        await model.refresh(manual: true)
        let row = model.rows[0]
        #expect(!row.isStale(at: fixture.clock.now()))
        fixture.clock.advance(6 * 3600)
        #expect(!row.isStale(at: fixture.clock.now()))
        fixture.clock.advance(1)
        #expect(row.isStale(at: fixture.clock.now()))
    }

    @Test func refreshAndShowYearReadNonzeroLocalHistoryUsingTheInjectedClock() async throws {
        let fixture = Fixture()
        fixture.keychain.set("synthetic-account-a")
        let model = try fixture.model(history: fixture.history())
        await model.refresh(manual: true)
        let row = model.rows[0]
        #expect(row.today == 1550)
        #expect(row.days.contains { $0.inputTokens == 1000 && $0.outputTokens == 500 })
        #expect(row.hours.reduce(0) { $0 + $1.total } == 1550)
        #expect(row.year.isEmpty)
        await model.showYear()
        #expect(model.wantsYear)
        #expect(model.rows[0].year.contains { $0.inputTokens == 1000 && $0.outputTokens == 500 })
        #expect(fixture.keychain.unexpectedCalls == 0)
    }

}
