import Foundation
import Testing
@testable import DataSources

/// A log that named a model after its rows were kept reads under a new key.
/// The rows of a file that key has not taken — one gone from disk — stay
/// visible under the earlier key, unnamed; a file it has read, even one
/// holding no records, is answered by its own lines alone.
@Suite
struct StoreCarryOverTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private static let whereItCounts = Match(path: "$.kind", equals: .string("reply"))
    private static let tokens = UsageLog.Tokens(input: "$.in", output: "$.out")
    private static let before = UsageLog.Records(files: "~/logs/*.jsonl", where: whereItCounts, at: "$.at", tokens: tokens)
    private static let after = UsageLog.Records(files: "~/logs/*.jsonl", where: whereItCounts, at: "$.at",
                                                model: "$.model", tokens: tokens)

    private static func line(_ model: String, at: String = "2026-03-11T10:00:00.000Z") -> String {
        #"{"kind":"reply","model":"\#(model)","in":10,"out":5,"at":"\#(at)"}"#
    }

    private static func noise() -> String {
        #"{"kind":"note","text":"nothing spent"}"#
    }

    private func makeFile(_ name: String, _ content: String) throws -> URL {
        let url = home.appendingPathComponent("logs").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func store() throws -> LogStore {
        try #require(LogStore(url: home.appendingPathComponent("logs.sqlite")))
    }

    /// An earlier reading: the same log before it named a model.
    private func earlierReader(_ store: LogStore) -> JSONLinesReader {
        JSONLinesReader(glob: "", shapes: Self.before.shapes.map { RecordShape($0, zone: Zones.seoul) },
                        store: store, key: "before")
    }

    private func reader(_ store: LogStore, key: String, earlierKey: String? = nil) -> JSONLinesReader {
        JSONLinesReader(glob: "", shapes: Self.after.shapes.map { RecordShape($0, zone: Zones.seoul) },
                        store: store, key: key, earlierKey: earlierKey)
    }

    @Test func `should count a gone file's rows under the earlier key for the files this reading has not taken`() async throws {
        let store = try store()
        let kept = try makeFile("kept.jsonl", Self.line("m-large") + "\n")
        let gone = try makeFile("gone.jsonl", Self.line("m-small") + "\n")
        _ = await earlierReader(store).records(in: [kept, gone])
        try FileManager.default.removeItem(at: gone)

        let records = await reader(store, key: "after", earlierKey: "before").records(in: [kept])

        #expect(records.map(\.model) == [nil, "m-large"])
        #expect(records.map(\.tokens) == [15, 15])
    }

    @Test func `should answer a file this reading has read alone even when its lines hold no records`() async throws {
        let store = try store()
        let kept = try makeFile("kept.jsonl", Self.line("m-large") + "\n")
        let emptied = try makeFile("emptied.jsonl", Self.line("m-small") + "\n")
        _ = await earlierReader(store).records(in: [kept, emptied])
        _ = try makeFile("emptied.jsonl", Self.noise() + "\n")

        let records = await reader(store, key: "after", earlierKey: "before").records(in: [kept, emptied])

        #expect(records.map(\.model) == ["m-large"])
    }

    @Test func `should leave a log that asks for no carry-over reading only its own rows`() async throws {
        let store = try store()
        let kept = try makeFile("kept.jsonl", Self.line("m-large") + "\n")
        let gone = try makeFile("gone.jsonl", Self.line("m-small") + "\n")
        _ = await earlierReader(store).records(in: [kept, gone])
        try FileManager.default.removeItem(at: gone)

        let records = await reader(store, key: "after").records(in: [kept])

        #expect(records.map(\.model) == ["m-large"])
    }

    /// Both readings are answered by one store query: a file this reading has
    /// not taken answers from the earlier key, and once it takes the file its
    /// own rows answer alone — never both, never neither.
    @Test func `should answer both readings from one store query without counting a file twice`() async throws {
        let store = try store()
        let taken = try makeFile("taken.jsonl", Self.line("m-large") + "\n")
        let gone = try makeFile("gone.jsonl", Self.line("m-small") + "\n")
        _ = await earlierReader(store).records(in: [gone])
        _ = await reader(store, key: "after").records(in: [taken])

        let answered = store.records(key: "after", since: .distantPast, carryingOver: "before")
        #expect(answered.map(\.model) == [nil, "m-large"])
        #expect(answered.map(\.tokens) == [15, 15])

        // The file comes back and this reading takes it: its earlier rows go,
        // and its own answer once.
        _ = await reader(store, key: "after", earlierKey: "before").records(in: [taken, gone])
        let takenOver = store.records(key: "after", since: .distantPast, carryingOver: "before")
        #expect(takenOver.compactMap(\.model).sorted() == ["m-large", "m-small"])
        #expect(takenOver.count == 2)
    }

    /// Another connection can commit this reading's rows at any moment: one
    /// query sees the earlier rows or its own, never a file left out of both.
    @Test func `should never leave a file unanswered while another connection takes it over`() async throws {
        let url = home.appendingPathComponent("logs.sqlite")
        let store = try #require(LogStore(url: url))
        let file = try makeFile("session.jsonl", Self.line("m-large") + "\n")
        _ = await earlierReader(store).records(in: [file])
        let other = try #require(LogStore(url: url))
        let record = LogRecord(at: try #require(ISO8601Instant.parse("2026-03-11T10:00:00.000Z")),
                               model: "m-large", input: 10, output: 5)

        let committed = Task.detached {
            let kept = LogStore.Kept(stamp: FileStamp(inode: 1, size: 1, modifiedNanos: 1, changedNanos: 2),
                                     endOffset: 0, prefixGuard: 0)
            for _ in 0..<100 {
                other.keep(key: "after", path: file.path, kept, records: [record], replacing: true)
            }
        }
        var answers: Set<Int> = []
        for _ in 0..<100 {
            let answered = store.records(key: "after", since: .distantPast, carryingOver: "before")
            answers.insert(answered.reduce(0) { $0 + $1.tokens })
        }
        await committed.value

        #expect(answers == [15])
    }

    /// The switch is the definition's own; a log that doesn't ask keeps the
    /// read it always had. `makeUsageLog` is where the key and the earlier one
    /// are made, so the same check runs through it.
    @Test func `should carry rows over only when the definition asks, and keep both readings' keys apart`() async throws {
        let store = try store()
        _ = try makeFile("kept.jsonl", Self.line("m-large") + "\n")
        let gone = try makeFile("gone.jsonl", Self.line("m-small") + "\n")
        let noon = try #require(ISO8601Instant.parse("2026-03-11T12:00:00.000Z"))
        let before = DataSources.makeUsageLog(UsageLog.Definition(records: Self.before), environment: { _ in nil },
                                              homeDirectory: home, store: store, now: { noon })
        #expect(await before.hoursOfToday().reduce(0) { $0 + $1.total } == 30)
        try FileManager.default.removeItem(at: gone)

        let carrying = DataSources.makeUsageLog(UsageLog.Definition(records: UsageLog.Records(
            source: Self.after.source, shapes: Self.after.shapes, carryOverEarlierRead: true)),
            environment: { _ in nil }, homeDirectory: home, store: store, now: { noon })
        let plain = DataSources.makeUsageLog(UsageLog.Definition(records: Self.after), environment: { _ in nil },
                                             homeDirectory: home, store: store, now: { noon })

        #expect(carrying.fingerprint != plain.fingerprint)
        let carried = await carrying.hoursOfToday()
        let own = await plain.hoursOfToday()
        let again = await carrying.hoursOfToday()
        #expect(carried.reduce(0) { $0 + $1.total } == 30)
        #expect(own.reduce(0) { $0 + $1.total } == 15)
        #expect(again == carried)
    }
}
