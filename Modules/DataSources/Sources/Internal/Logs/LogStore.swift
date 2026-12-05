import CSQLite
import Diagnostics
import Foundation

/// `~/.liang/logs.sqlite` — what `JSONLinesReader` has read of each log file,
/// kept across launches: how far into the file it got, the guard on that
/// prefix, and the records of its complete lines. A launch then reads only
/// what was appended since, and a file its tool has deleted or compressed
/// keeps its records.
///
/// Records are kept per read: `key` names the files and how their lines read,
/// so a change to either starts that log over and never mixes two readings.
/// It is a cache of the logs, not a record of its own — deleting the file
/// reads the logs again.
public final class LogStore: @unchecked Sendable {
    /// The app's store; `nil` when it can't be opened, which reads every log
    /// in full as before.
    public static let shared: LogStore? = LogStore(url: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".liang/logs.sqlite"))

    /// Bumped when what a row holds changes.
    static let schemaVersion: Int32 = 2

    /// How far a file was read, and the guard on what was read.
    struct Kept: Equatable {
        let stamp: FileStamp
        let endOffset: UInt64
        let prefixGuard: Int
        /// The last context line's, at `endOffset`.
        var context = LineContext()
    }

    private var database: OpaquePointer?
    private let lock = NSLock()

    public init?(url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              prepareSchema() else {
            AppLog.probes.warning("Usage history: couldn't open \(url.path), so logs are read in full")
            sqlite3_close(database)
            return nil
        }
    }

    deinit { sqlite3_close(database) }

    // MARK: - Reading

    /// How far the file at `path` was read for `key`, if it was.
    func kept(key: String, path: String) -> Kept? {
        locked {
            var kept: Kept?
            query("""
                SELECT inode, size, modified, changed, end_offset, guard, context_model, context_project
                FROM files WHERE key = ? AND path = ?
                """, [.text(key), .text(path)]) { row in
                kept = Kept(stamp: FileStamp(inode: UInt64(bitPattern: row.int(0)), size: UInt64(row.int(1)),
                                             modifiedNanos: row.int(2), changedNanos: row.int(3)),
                            endOffset: UInt64(row.int(4)), prefixGuard: Int(row.int(5)),
                            context: LineContext(model: row.text(6), project: row.text(7)))
            }
            return kept
        }
    }

    func hasFiles(key: String) -> Bool {
        locked {
            var found = false
            query("SELECT 1 FROM files WHERE key = ? LIMIT 1", [.text(key)]) { _ in found = true }
            return found
        }
    }

    /// Every record kept for `key` at or after `since`, in path order and line
    /// order within each file — the order the files would be read in.
    func records(key: String, since: Date) -> [LogRecord] {
        records("""
            SELECT at, id, model, project, input, output, cache_write, cache_write_1h, cache_read, total, cost
            FROM records WHERE key = ? AND at >= ? ORDER BY path, line
            """, [.text(key), .real(since.timeIntervalSince1970)])
    }

    /// The records kept for `key` and, for the files it holds no reading of,
    /// those kept for `earlier` — one query, one snapshot, so a write on
    /// another connection can't land between the two and leave a file answered
    /// by neither. A path `key` has a row for, in `files` or `records`, is
    /// answered by its own rows alone — even a file it read to no records —
    /// and the earlier rows come first, so a line written twice still counts
    /// the reading's own.
    func records(key: String, since: Date, carryingOver earlier: String, inPathOrder: Bool = false) -> [LogRecord] {
        records("""
            SELECT at, id, model, project, input, output, cache_write, cache_write_1h, cache_read, total, cost
            FROM records r
            WHERE r.at >= ?
            AND (r.key = ?
                 OR (r.key = ?
                     AND NOT EXISTS (SELECT 1 FROM files f WHERE f.key = ? AND f.path = r.path)
                     AND NOT EXISTS (SELECT 1 FROM records o WHERE o.key = ? AND o.path = r.path)))
            ORDER BY CASE WHEN ? THEN 0 ELSE r.key = ? END DESC, r.path, r.line
            """, [.real(since.timeIntervalSince1970), .text(key), .text(earlier),
                  .text(key), .text(key), .int(inPathOrder ? 1 : 0), .text(earlier)])
    }

    private func records(_ sql: String, _ values: [Value]) -> [LogRecord] {
        locked {
            var records: [LogRecord] = []
            query(sql, values) { row in
                records.append(LogRecord(at: Date(timeIntervalSince1970: row.double(0)), id: row.text(1),
                                         model: row.text(2), project: row.text(3),
                                         input: Int(row.int(4)), output: Int(row.int(5)),
                                         cacheWrite: Int(row.int(6)), cacheWrite1h: Int(row.int(7)),
                                         cacheRead: Int(row.int(8)), total: row.isNull(9) ? nil : Int(row.int(9)),
                                         cost: row.text(10).flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }))
            }
            return records
        }
    }

    // MARK: - Writing

    /// Keeps `records` as the file's lines after those already kept, or, when
    /// `replacing`, as all of them.
    func keep(key: String, path: String, _ kept: Kept, records: [LogRecord], replacing: Bool, beforeImportKey: String? = nil) {
        locked {
            execute("BEGIN IMMEDIATE")
            if let beforeImportKey {
                // The first import of a path saves its original rows (possibly
                // none) in this same transaction. Reimports keep that baseline.
                run("""
                    INSERT OR IGNORE INTO files (key, path, inode, size, modified, changed, end_offset, guard)
                    VALUES (?, ?, 0, 0, 0, 0, 0, 0)
                    """, [.text(beforeImportKey), .text(path)])
                if sqlite3_changes(database) == 1 {
                    run("""
                        INSERT INTO records (key, path, line, at, id, model, project, input, output,
                                             cache_write, cache_write_1h, cache_read, total, cost)
                        SELECT ?, path, line, at, id, model, project, input, output,
                               cache_write, cache_write_1h, cache_read, total, cost
                        FROM records WHERE key = ? AND path = ?
                        """, [.text(beforeImportKey), .text(key), .text(path)])
                }
            }
            var line: Int64 = 0
            if replacing {
                run("DELETE FROM records WHERE key = ? AND path = ?", [.text(key), .text(path)])
            } else {
                query("SELECT COALESCE(MAX(line) + 1, 0) FROM records WHERE key = ? AND path = ?",
                      [.text(key), .text(path)]) { line = $0.int(0) }
            }
            let insert = prepare("""
                INSERT INTO records (key, path, line, at, id, model, project, input, output, cache_write,
                                     cache_write_1h, cache_read, total, cost)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            for record in records {
                step(insert, [.text(key), .text(path), .int(line), .real(record.at.timeIntervalSince1970),
                              .optionalText(record.id), .optionalText(record.model), .optionalText(record.project),
                              .int(Int64(record.input)), .int(Int64(record.output)), .int(Int64(record.cacheWrite)),
                              .int(Int64(record.cacheWrite1h)), .int(Int64(record.cacheRead)),
                              record.total.map { .int(Int64($0)) } ?? .null,
                              .optionalText(record.cost.map { NSDecimalNumber(decimal: $0).stringValue })])
                line += 1
            }
            sqlite3_finalize(insert)
            run("""
                INSERT OR REPLACE INTO files (key, path, inode, size, modified, changed, end_offset, guard,
                                              context_model, context_project)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(key), .text(path), .int(Int64(bitPattern: kept.stamp.inode)), .int(Int64(kept.stamp.size)),
                      .int(kept.stamp.modifiedNanos), .int(kept.stamp.changedNanos), .int(Int64(kept.endOffset)),
                      .int(Int64(kept.prefixGuard)), .optionalText(kept.context.model), .optionalText(kept.context.project)])
            execute("COMMIT")
        }
    }

    // MARK: - SQLite

    private func prepareSchema() -> Bool {
        execute("PRAGMA journal_mode = WAL")
        execute("PRAGMA synchronous = NORMAL")
        sqlite3_busy_timeout(database, 2000)
        var version: Int32 = 0
        query("PRAGMA user_version", []) { version = Int32($0.int(0)) }
        if version != Self.schemaVersion {
            execute("DROP TABLE IF EXISTS records")
            execute("DROP TABLE IF EXISTS files")
        }
        let created = execute("""
            CREATE TABLE IF NOT EXISTS files (
                key TEXT NOT NULL, path TEXT NOT NULL,
                inode INTEGER NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL, changed INTEGER NOT NULL,
                end_offset INTEGER NOT NULL, guard INTEGER NOT NULL,
                context_model TEXT, context_project TEXT,
                PRIMARY KEY (key, path)) WITHOUT ROWID
            """) && execute("""
            CREATE TABLE IF NOT EXISTS records (
                key TEXT NOT NULL, path TEXT NOT NULL, line INTEGER NOT NULL, at REAL NOT NULL,
                id TEXT, model TEXT, project TEXT,
                input INTEGER NOT NULL, output INTEGER NOT NULL, cache_write INTEGER NOT NULL,
                cache_write_1h INTEGER NOT NULL, cache_read INTEGER NOT NULL, total INTEGER, cost TEXT,
                PRIMARY KEY (key, path, line))
            """) && execute("CREATE INDEX IF NOT EXISTS records_by_time ON records (key, at)")
        execute("PRAGMA user_version = \(Self.schemaVersion)")
        return created
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private enum Value {
        case text(String), optionalText(String?), int(Int64), real(Double), null
    }

    private struct Row {
        let statement: OpaquePointer?
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
    }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(database, sql, -1, &statement, nil) != SQLITE_OK {
            AppLog.probes.warning("Usage history: the log store refused a statement (\(String(cString: sqlite3_errmsg(database))))")
        }
        return statement
    }

    private func bind(_ statement: OpaquePointer?, _ values: [Value]) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        // SQLITE_TRANSIENT: SQLite copies the text before the Swift string goes.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, transient)
            case .optionalText(let text?): sqlite3_bind_text(statement, index, text, -1, transient)
            case .optionalText(nil), .null: sqlite3_bind_null(statement, index)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            case .real(let number): sqlite3_bind_double(statement, index, number)
            }
        }
    }

    private func step(_ statement: OpaquePointer?, _ values: [Value]) {
        bind(statement, values)
        if sqlite3_step(statement) != SQLITE_DONE {
            AppLog.probes.warning("Usage history: the log store failed a write (\(String(cString: sqlite3_errmsg(database))))")
        }
    }

    private func run(_ sql: String, _ values: [Value]) {
        let statement = prepare(sql)
        step(statement, values)
        sqlite3_finalize(statement)
    }

    private func query(_ sql: String, _ values: [Value], row: (Row) -> Void) {
        let statement = prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, values)
        while sqlite3_step(statement) == SQLITE_ROW { row(Row(statement: statement)) }
    }
}

extension LogStore {
    /// Snapshot sources, including the last complete copy of a file no longer on disk.
    func snapshotFiles(key: String) -> [String: Kept] {
        locked {
            var files: [String: Kept] = [:]
            query("""
                SELECT path, inode, size, modified, changed, end_offset, guard, context_model, context_project
                FROM files WHERE key = ?
                """, [.text(key)]) { row in
                guard let path = row.text(0) else { return }
                let stamp = FileStamp(inode: UInt64(bitPattern: row.int(1)), size: UInt64(row.int(2)),
                                      modifiedNanos: row.int(3), changedNanos: row.int(4))
                files[path] = Kept(stamp: stamp, endOffset: UInt64(row.int(5)), prefixGuard: Int(row.int(6)),
                                   context: LineContext(model: row.text(7), project: row.text(8)))
            }
            return files
        }
    }

    func records(key: String, path: String, since: Date) -> [LogRecord] {
        records("""
            SELECT at, id, model, project, input, output, cache_write, cache_write_1h, cache_read, total, cost
            FROM records WHERE key = ? AND path = ? AND at >= ? ORDER BY line
            """, [.text(key), .text(path), .real(since.timeIntervalSince1970)])
    }
}
