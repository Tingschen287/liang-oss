import Foundation

/// Each agent-host/sessions/<session>/usage.json is the complete state of one
/// session. Replace its rows together, including rows that moved to another
/// day or whose model disappeared in the next snapshot.
actor GrokSnapshotReader {
    let key: String
    private let glob: String
    private let store: LogStore?
    private var memory: [String: (kept: LogStore.Kept, rows: [LogRecord])] = [:]

    init(glob: String, store: LogStore?) {
        self.glob = glob
        self.store = store
        key = "grok-turns-v1:" + glob
    }

    func records(since: Date) -> [LogRecord] {
        var files = store?.snapshotFiles(key: key) ?? memory.mapValues { $0.kept }
        for url in LogFileFinder.files(matching: glob, changedSince: .distantPast) {
            guard let stamp = FileStamp(url: url) else { continue }
            if stamp.isStrong, files[url.path]?.stamp == stamp { continue }
            // A partial or changing write leaves the last complete copy eligible.
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
                  FileStamp(url: url) == stamp else { continue }
            let session = snapshot.sessionId ?? url.deletingLastPathComponent().lastPathComponent
            // This key's two file-context strings hold sessionId and updatedAt.
            // They are committed with the rows, even when a rewrite has zero turns.
            let kept = LogStore.Kept(stamp: stamp, endOffset: stamp.size, prefixGuard: 0,
                                     context: LineContext(model: session, project: snapshot.updatedAt))
            let rows = LogRecord.deduplicated(snapshot.records(session: session))
            if let store {
                store.keep(key: key, path: url.path, kept, records: rows, replacing: true)
            } else {
                memory[url.path] = (kept, rows)
            }
            files[url.path] = kept
        }

        // Choose the complete session before cutting by date or reading any
        // model rows. A winning empty copy also supersedes all older copies.
        var winners: [String: Copy] = [:]
        for (path, kept) in files {
            guard let session = kept.context.model else { continue }
            let copy = Copy(path: path, session: session, kept: kept)
            if let other = winners[session], !copy.isNewer(than: other) { continue }
            winners[session] = copy
        }
        return winners.values.sorted { $0.session < $1.session }.flatMap { copy -> [LogRecord] in
            if let store { return store.records(key: key, path: copy.path, since: since) }
            return memory[copy.path]?.rows.filter { $0.at >= since } ?? []
        }
    }

    private struct Copy {
        let path: String
        let session: String
        let kept: LogStore.Kept

        private var revision: Date {
            kept.context.project.flatMap(ISO8601Instant.parse)
                ?? Date(timeIntervalSince1970: Double(kept.stamp.modifiedNanos) / 1_000_000_000)
        }

        func isNewer(than other: Copy) -> Bool {
            let lhs = revision, rhs = other.revision
            if lhs != rhs { return lhs > rhs }
            if kept.stamp.modifiedNanos != other.kept.stamp.modifiedNanos {
                return kept.stamp.modifiedNanos > other.kept.stamp.modifiedNanos
            }
            let canonical = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent == session
            let otherCanonical = URL(fileURLWithPath: other.path).deletingLastPathComponent().lastPathComponent == session
            return canonical != otherCanonical ? canonical : path < other.path
        }
    }

    private struct Snapshot: Decodable {
        let sessionId: String?
        let updatedAt: String?
        let turns: [Turn]

        func records(session: String) -> [LogRecord] {
            // A turn may first appear with only its number. Resolve both forms
            // before picking the last version, then split that version by model.
            var idsByNumber: [Int: String] = [:]
            for turn in turns {
                if let number = turn.turnNumber, let id = turn.turnId, !id.isEmpty { idsByNumber[number] = id }
            }
            var latest: [String: [LogRecord]] = [:]
            for turn in turns {
                guard let endedAt = turn.endedAt, let at = ISO8601Instant.parse(endedAt) else { continue }
                let identity: String
                if let id = turn.turnId, !id.isEmpty { identity = "id:" + id }
                else if let number = turn.turnNumber {
                    identity = idsByNumber[number].map { "id:" + $0 } ?? "number:\(number)"
                } else { continue }
                let prefix = [session, identity].joined(separator: "\u{1F}") + "\u{1F}"
                if let models = turn.modelUsage, !models.isEmpty {
                    latest[identity] = models.compactMap { $1.record(at: at, prefix: prefix, model: $0) }
                } else {
                    latest[identity] = [turn.totals.record(at: at, prefix: prefix, model: turn.primaryModelId)].compactMap { $0 }
                }
            }
            return latest.values.flatMap { $0 }
        }
    }

    private struct Turn: Decodable {
        let turnId: String?
        let turnNumber: Int?
        let endedAt: String?
        let primaryModelId: String?
        let modelUsage: [String: Counts]?
        let totals: Counts

        enum CodingKeys: CodingKey { case turnId, turnNumber, endedAt, primaryModelId, modelUsage }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            turnId = try fields.decodeIfPresent(String.self, forKey: .turnId)
            turnNumber = try fields.decodeIfPresent(Int.self, forKey: .turnNumber)
            endedAt = try fields.decodeIfPresent(String.self, forKey: .endedAt)
            primaryModelId = try fields.decodeIfPresent(String.self, forKey: .primaryModelId)
            modelUsage = try fields.decodeIfPresent([String: Counts].self, forKey: .modelUsage)
            totals = try Counts(from: decoder)
        }
    }

    private struct Counts: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cachedReadTokens: Int?
        let cacheCreationTokens: Int?

        func record(at: Date, prefix: String, model: String?) -> LogRecord? {
            let input = inputTokens ?? 0, output = outputTokens ?? 0
            let read = cachedReadTokens ?? 0, write = cacheCreationTokens ?? 0
            guard read >= 0, write >= 0, read <= input, write <= input - read,
                  output >= 0, input > 0 || output > 0 else { return nil }
            let name = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return LogRecord(at: at, id: prefix + name, model: name.isEmpty ? nil : name,
                             input: input - read - write, output: output, cacheWrite: write, cacheRead: read)
        }
    }
}
