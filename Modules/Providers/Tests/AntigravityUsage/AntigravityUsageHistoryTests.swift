@testable import DataSources
import Foundation
import Providers
import Testing

/// Antigravity CLI usage: `antigravity.json`'s `usageHistory` reads each
/// session's main `transcript.jsonl`. The same lines also sit under `chunks`
/// and in `transcript_full.jsonl`; those are not a second copy of the usage.
/// `thinking` is prose, so a string there is not output. Two sessions can
/// share a `step_index`, so that field is not the identity — the ledger keeps
/// a line by its file and line.
@MainActor
@Suite
struct AntigravityUsageHistoryTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("antigravity-cli-\(UUID().uuidString)", isDirectory: true)

    private func historyDefinition() throws -> UsageLog.Definition {
        try #require(try ProviderFactory.builtIn("antigravity").usageHistory)
    }

    /// Noon on the machine's today and yesterday, written as UTC instants.
    private func instants() -> (now: Date, today: String, yesterday: String) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        return (today, format.string(from: today), format.string(from: yesterday))
    }

    private func line(step: Int, at: String, input: Int, output: Int, cacheRead: Int, thinking: String,
                      model: String = "gemini-3.8-flash-high") -> String {
        #"{"type":"PLANNER_RESPONSE","step_index":\#(step),"model":"\#(model)","created_at":"\#(at)","input_tokens":\#(input),"output_tokens":\#(output),"cache_read_tokens":\#(cacheRead),"thinking":"\#(thinking)"}"#
    }

    private func write(_ text: String, to relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func `should read the session file once across days and ignore chunk copies and text reasoning`() async throws {
        let definition = try historyDefinition()
        guard case .files(let glob, _) = definition.records.source else {
            Issue.record("Antigravity usage is not read from transcript files")
            return
        }
        let shape = try #require(definition.records.shapes.first)
        #expect(glob == "~/.gemini/antigravity-cli/**/transcript.jsonl")
        #expect(shape.id.isEmpty)
        #expect(shape.model == "$.model")
        #expect(shape.modelOptional == true)
        #expect(definition.records.carryOverEarlierRead == true)
        #expect(shape.tokens.inputIncludesCacheRead == false)
        #expect(shape.tokens.reasoningOutput == "$.thinking")

        let when = instants()
        let today = line(step: 1, at: when.today, input: 100, output: 40, cacheRead: 7, thinking: "plan the edit")
        let yesterday = line(step: 2, at: when.yesterday, input: 11, output: 3, cacheRead: 2, thinking: "step 40 was prose")
        let prose = line(step: 1, at: when.today, input: 5, output: 1, cacheRead: 0, thinking: "look at the logs")
        let noise = #"{"type":"USER_INPUT","step_index":9,"created_at":"\#(when.today)","input_tokens":999,"output_tokens":999,"cache_read_tokens":999}"#
        let session = [today, yesterday, noise].joined(separator: "\n") + "\n"

        let home = root.deletingLastPathComponent()
        let base = "gemini/antigravity-cli/brain"
        defer { try? FileManager.default.removeItem(at: root) }
        try write(session, to: "\(base)/sess-a/.system_generated/logs/transcript.jsonl")
        try write(prose + "\n", to: "\(base)/sess-b/.system_generated/logs/transcript.jsonl")
        try write(session, to: "\(base)/sess-a/.system_generated/logs/transcript_full.jsonl")
        try write(session, to: "\(base)/sess-a/.system_generated/logs/chunks/transcript.jsonl")
        try write(session, to: "\(base)/sess-a/.system_generated/logs/chunks/transcript/00000000.jsonl")
        try write(session, to: "\(base)/sess-a/.other/transcript.jsonl")

        // The built-in glob is under `~/.gemini/...`. Point the same shape at this tree.
        let records = UsageLog.Records(
            files: root.path + "/gemini/antigravity-cli/**/transcript.jsonl",
            where: shape.where, at: shape.at, id: shape.id, model: shape.model, modelOptional: shape.modelOptional,
            tokens: shape.tokens
        )
        let log = DataSources.makeUsageLog(
            UsageLog.Definition(records: records),
            environment: { _ in nil },
            homeDirectory: home,
            now: { when.now }
        )
        let days = await log.days(last: 2)
        #expect(days.count == 2)
        #expect(days[0].inputTokens == 11)
        #expect(days[0].outputTokens == 3)
        #expect(days[0].cacheReadTokens == 2)
        #expect(days[0].totalTokens == 14)
        // 100 + 5 from two sessions that share step_index 1. Cache read stays out of input.
        #expect(days[1].inputTokens == 105)
        #expect(days[1].outputTokens == 41)
        #expect(days[1].cacheReadTokens == 7)
        #expect(days[1].totalTokens == 146)
    }

    @Test func `should enter the spelled hidden log directory and leave chunk copies and other hidden directories`() throws {
        let cli = root.appendingPathComponent("antigravity-cli")
        defer { try? FileManager.default.removeItem(at: root) }
        let body = Data("{\"type\":\"PLANNER_RESPONSE\"}\n".utf8)
        for relative in [
            "antigravity-cli/brain/sess/.system_generated/logs/transcript.jsonl",
            "antigravity-cli/brain/sess/.system_generated/logs/transcript_full.jsonl",
            "antigravity-cli/brain/sess/.system_generated/logs/chunks/transcript.jsonl",
            "antigravity-cli/brain/sess/.system_generated/logs/chunks/transcript/00000000.jsonl",
            "antigravity-cli/brain/sess/.other/transcript.jsonl",
            "antigravity-cli/visible/session.jsonl",
        ] {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url)
        }

        let main = LogFileFinder.files(matching: cli.path + "/**/transcript.jsonl", changedSince: .distantPast)
        #expect(main.map { $0.path.replacingOccurrences(of: cli.path + "/", with: "") } == [
            "brain/sess/.system_generated/logs/transcript.jsonl",
        ])

        // A log that does not name this CLI still skips hidden directories.
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("plain-logs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: plain) }
        let hidden = plain.appendingPathComponent("proj/.system_generated/logs")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plain.appendingPathComponent("visible"), withIntermediateDirectories: true)
        try body.write(to: hidden.appendingPathComponent("transcript.jsonl"))
        try body.write(to: plain.appendingPathComponent("visible/session.jsonl"))
        let wide = LogFileFinder.files(matching: plain.path + "/**/*.jsonl", changedSince: .distantPast)
        #expect(wide.map(\.lastPathComponent) == ["session.jsonl"])
    }
}
