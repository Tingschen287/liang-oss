import DataSources
import Foundation
import LiangUI
import Providers
import Quotas
import Testing

struct CodexQuotaWindowTests {
    enum Source: String, CaseIterable {
        case rpc, api

        func response(primary: String = "null", secondary: String = "null") -> String {
            switch self {
            case .rpc:
                #"{"id":2,"result":{"rateLimits":{"primary":\#(primary),"secondary":\#(secondary)}}}"#
            case .api:
                #"{"rate_limit":{"primary_window":\#(primary),"secondary_window":\#(secondary)}}"#
            }
        }

        func window(minutes: Int, used: Int = 22) -> String {
            switch self {
            case .rpc:
                #"{"usedPercent":\#(used),"windowDurationMins":\#(minutes),"resetsAt":1795776807}"#
            case .api:
                #"{"used_percent":\#(used),"limit_window_seconds":\#(minutes * 60),"reset_at":1795776807}"#
            }
        }
    }

    private struct Offline: CLIExecutor, NetworkClient {
        func locate(_ binary: String) -> String? { nil }

        func execute(binary: String, args: [String], input: String?, timeout: TimeInterval,
                     workingDirectory: URL?, autoResponses: [String: String]) async throws -> CLIResult {
            throw UsageError.noData
        }

        func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
            throw UsageError.noData
        }
    }

    private func read(_ kind: String, _ text: String) throws -> QuotaRow {
        let codex = try ProviderFactory.builtIn("codex")
        let source = try #require(codex.dataSource(kind))
        let reader = DataSources.make(source, providerId: codex.id, cliExecutor: Offline(), network: Offline(),
                                      makeTransport: { _, _, _, _ in throw UsageError.noData },
                                      environment: { _ in nil },
                                      homeDirectory: URL(fileURLWithPath: "/dev/null", isDirectory: true),
                                      now: { Date() })
        var row = QuotaRow(id: codex.id)
        row.available = true
        row.snapshot = try reader.read(Response(text: text))
        return row
    }

    @Test(arguments: Source.allCases)
    func weeklyOnlyUsesReportedDurationInCardAndHover(_ source: Source) throws {
        let row = try read(source.rawValue, source.response(primary: source.window(minutes: 10_080)))
        let snapshot = try #require(row.snapshot)
        #expect(snapshot.quotas.map(\.quotaType) == [.weekly])
        #expect(snapshot.sessionQuota == nil)
        let weekly = try #require(snapshot.weeklyQuota)
        let reset = try #require(weekly.resetsAt)
        #expect(weekly.windowDuration == 604_800)
        #expect(weekly.percentRemaining == 78)
        #expect(reset == Date(timeIntervalSince1970: 1_795_776_807))
        let card = QuotaText.quotas(of: row)
        #expect(card.map(Format.quotaLabel) == ["本周"])
        #expect(card.map(\.percentRemaining) == [78])
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        #expect(Format.reset(weekly, now: reset.addingTimeInterval(-172_800)) == formatter.string(from: reset))
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei")
        formatter.dateFormat = "M/d HH:mm:ss"
        #expect(formatter.string(from: reset) == "11/27 18:53:27")
        #expect(QuotaText.hoverText(row: row, plan: nil) == "Codex · 本周 78%")
        #expect(QuotaText.label(of: row) == "Codex，剩余 78%")
    }

    @Test(arguments: Source.allCases)
    func classifiesSessionAndWeeklyInEitherSlot(_ source: Source) throws {
        let cases: [(primary: Int?, secondary: Int?, types: [QuotaType])] = [
            (300, 10_080, [.session, .weekly]), (10_080, 300, [.weekly, .session]),
            (300, nil, [.session]), (nil, 300, [.session]), (nil, 10_080, [.weekly]),
        ]
        for (primary, secondary, types) in cases {
            let body = source.response(primary: primary.map { source.window(minutes: $0) } ?? "null",
                                       secondary: secondary.map { source.window(minutes: $0, used: 41) } ?? "null")
            let row = try read(source.rawValue, body)
            let quotas = try #require(row.snapshot?.quotas)
            let remaining: [Double?] = [primary == nil ? nil : 78, secondary == nil ? nil : 59]
            #expect(quotas.map(\.quotaType) == types)
            #expect(quotas.compactMap(\.windowDuration) == [primary, secondary].compactMap { $0.map { Double($0 * 60) } })
            #expect(quotas.map(\.percentRemaining) == remaining.compactMap { $0 })
        }
    }

    @Test(arguments: Source.allCases)
    func keepsBothRowsForOtherEqualAndInvalidDurations(_ source: Source) throws {
        let equal = try read(source.rawValue, source.response(primary: source.window(minutes: 10_080),
                                                              secondary: source.window(minutes: 10_080, used: 41)))
        #expect(QuotaText.quotas(of: equal).map(\.quotaType) == [.weekly, .weekly])
        #expect(QuotaText.hoverText(row: equal, plan: nil) == "Codex · 本周 78% · 本周 59%")

        let other = try read(source.rawValue, source.response(primary: source.window(minutes: 390),
                                                              secondary: source.window(minutes: 390, used: 41)))
        #expect(QuotaText.quotas(of: other).map(\.quotaType) == [.timeLimit("390 分钟"), .timeLimit("390 分钟")])
        #expect(QuotaText.quotas(of: other).compactMap(\.windowDuration) == [23_400, 23_400])
        #expect(QuotaText.hoverText(row: other, plan: nil) == "Codex · 390 分钟 78% · 390 分钟 59%")

        let missing = source == .rpc ? #"{"usedPercent":22}"# : #"{"used_percent":22}"#
        let malformed = source == .rpc
            ? #"{"usedPercent":41,"windowDurationMins":"unknown"}"#
            : #"{"used_percent":41,"limit_window_seconds":"unknown"}"#
        let invalid = [(source.window(minutes: 0), source.window(minutes: -1, used: 41)), (missing, malformed)]
        for (primary, secondary) in invalid {
            let row = try read(source.rawValue, source.response(primary: primary, secondary: secondary))
            let quotas = QuotaText.quotas(of: row)
            #expect(quotas.map(\.quotaType) == [.timeLimit("额度窗口 1"), .timeLimit("额度窗口 2")])
            #expect(quotas.allSatisfy { $0.windowDuration == nil })
            #expect(QuotaText.hoverText(row: row, plan: nil) == "Codex · 额度窗口 1 78% · 额度窗口 2 59%")
        }
    }

    @Test func preservesModelWindowsFreePlaceholderAndTerminalLabels() throws {
        let rpc = #"{"result":{"rateLimits":{"primary":{"usedPercent":22,"windowDurationMins":10080}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":22,"windowDurationMins":10080}},"codex_spark":{"primary":{"usedPercent":30,"windowDurationMins":300},"secondary":{"usedPercent":40}}}}}"#
        let http = #"{"rate_limit":{"primary_window":{"used_percent":22,"limit_window_seconds":604800}},"additional_rate_limits":[{"limit_name":"codex_spark","rate_limit":{"primary_window":{"used_percent":30,"limit_window_seconds":18000},"secondary_window":{"used_percent":40}}}]}"#
        for (kind, body) in [("rpc", rpc), ("api", http)] {
            let row = try read(kind, body)
            #expect(QuotaText.quotas(of: row).map(\.quotaType) == [.weekly, .timeLimit("Spark"), .timeLimit("Spark 7d")])
            #expect(QuotaText.quotas(of: row).compactMap(\.windowDuration) == [604_800, 18_000, 604_800])
        }

        let free = try read("rpc", #"{"result":{"rateLimits":{"planType":"free","primary":null,"secondary":null}}}"#)
        let placeholder = try #require(free.snapshot?.sessionQuota)
        #expect(placeholder.percentRemaining == 100 && placeholder.resetText == "Free plan")
        let tty = try read("tty", "5h limit: 78% left\nWeekly limit: 59% left")
        #expect(tty.snapshot?.quotas.map(\.quotaType) == [.session, .weekly])
        #expect(QuotaText.hoverText(row: tty, plan: nil) == "Codex · 5 小时 78% · 本周 59%")
    }
}
