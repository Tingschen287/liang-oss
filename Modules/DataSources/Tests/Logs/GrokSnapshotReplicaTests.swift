import Foundation
import Testing
@testable import DataSources

@Suite
struct GrokSnapshotReplicaTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let yesterday = "2026-03-10T09:00:00Z"
    private let today = "2026-03-11T09:00:00Z"
    private let tomorrow = "2026-03-12T09:00:00Z"

    private func reader(persistent: Bool) throws -> GrokSnapshotReader {
        let store = persistent ? try #require(LogStore(url: root.appendingPathComponent("cache.sqlite"))) : nil
        return GrokSnapshotReader(glob: root.appendingPathComponent("sessions/*/usage.json").path, store: store)
    }

    private func directory(_ name: String) -> URL { root.appendingPathComponent("sessions/" + name) }

    @discardableResult
    private func write(_ name: String, session: String = "original", updated: String?, ended: String,
                       models: [String: Int], mtime: TimeInterval = 100) throws -> URL {
        let dir = directory(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("usage.json")
        let turn: [String: Any] = ["turnId": "one", "endedAt": ended,
                                   "modelUsage": models.mapValues { ["inputTokens": $0] }]
        var body: [String: Any] = ["sessionId": session, "turns": models.isEmpty ? [] : [turn]]
        if let updated { body["updatedAt"] = updated }
        try JSONSerialization.data(withJSONObject: body).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: mtime)],
                                              ofItemAtPath: url.path)
        return url
    }

    @Test(arguments: [false, true])
    func renameReplacesAllOldModelsAndMovesTheTurn(persistent: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try reader(persistent: persistent)
        try write("original", updated: yesterday, ended: yesterday, models: ["old": 80])
        #expect(await source.records(since: .distantPast).map(\.tokens) == [80])

        try FileManager.default.moveItem(at: directory("original"), to: directory("renamed"))
        try write("renamed", updated: today, ended: today, models: ["new": 5])
        let records = await source.records(since: .distantPast)
        let instant = try #require(ISO8601Instant.parse(today))
        #expect(records.map(\.model) == ["new"])
        #expect(records.map(\.tokens) == [5])
        #expect(records.map(\.at) == [instant])
    }

    @Test(arguments: [false, true])
    func freshestCompleteCopyWinsBeforeTheDateFilter(persistent: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try reader(persistent: persistent)
        // The stale backup sorts last, was copied later and still puts the turn today.
        try write("z-backup", updated: yesterday, ended: today, models: ["stale": 80], mtime: 300)
        let newest = try write("a-copy", updated: today, ended: yesterday, models: ["A": 2, "B": 3])
        try write("other", session: "other", updated: yesterday, ended: today, models: ["other": 7])
        let boundary = try #require(ISO8601Instant.parse(today))
        let all = await source.records(since: .distantPast)
        #expect(all.compactMap(\.model).sorted() == ["A", "B", "other"])
        #expect(all.map(\.tokens).sorted() == [2, 3, 7])
        #expect(await source.records(since: boundary).map(\.model) == ["other"])

        try Data("{".utf8).write(to: newest, options: .atomic)
        #expect(await source.records(since: .distantPast).map(\.tokens).sorted() == [2, 3, 7])
        try write("a-copy", updated: tomorrow, ended: today, models: [:])
        #expect(await source.records(since: .distantPast).map(\.model) == ["other"])
        try FileManager.default.removeItem(at: newest)
        let reread = persistent ? try reader(persistent: true) : source
        #expect(await reread.records(since: .distantPast).map(\.model) == ["other"])
    }

    @Test(arguments: [false, true])
    func missingRevisionUsesMtimeAndAnExactTiePrefersTheSessionDirectory(persistent: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try reader(persistent: persistent)
        try write("original", updated: nil, ended: today, models: ["canonical": 4], mtime: 100)
        try write("a-copy", updated: nil, ended: today, models: ["copy": 9], mtime: 200)
        #expect(await source.records(since: .distantPast).map(\.model) == ["copy"])
        try write("original", updated: nil, ended: today, models: ["canonical": 4], mtime: 200)
        #expect(await source.records(since: .distantPast).map(\.model) == ["canonical"])
        #expect(await source.records(since: .distantPast).map(\.tokens) == [4])
    }
}
