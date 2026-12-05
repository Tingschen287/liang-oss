import Foundation
import libzstd

/// `jsonLines` — one JSON object per line, in files a tool appends to.
///
/// Keeps the records read from each file between scans, so a scan reads only
/// what changed: nothing for an untouched file, the appended lines for a
/// growing one, and the whole file otherwise.
///
/// Appending is inferred from file metadata plus a hash of the bytes around
/// the already-read prefix; it is not proven. Anything that fails these checks
/// (a new inode, a shrink, coarse timestamps, changed head or tail bytes) is
/// read again from the start.
///
/// With a `LogStore` the records go to it rather than to memory, and how far
/// each file was read outlives the app: a launch reads only what was appended
/// since the last one, and a file deleted since keeps its records.
///
/// An actor, so overlapping scans run one after another and the later one
/// finds the earlier one's work already kept.
actor JSONLinesReader {
    /// What the last scan did with each file it was given.
    struct ScanSummary: Equatable, Sendable {
        var reused = 0
        var extended = 0
        var reparsed = 0
    }

    /// Records read from part of a file: the complete lines from the starting
    /// offset onward, and any final line still missing its newline.
    struct Chunk: Sendable, Equatable {
        /// Records from lines that end in a newline.
        let records: [LogRecord]
        /// Byte offset just past the last complete line; the next read resumes here.
        let endOffset: UInt64
        /// Records from a final line with no newline yet. The tool may still be
        /// writing it, so the next read parses it again instead of resuming inside it.
        let tail: [LogRecord]
        /// The last context line's, at `endOffset` — where the next read starts from.
        let context: LineContext
    }

    private struct Entry {
        let stamp: FileStamp
        let endOffset: UInt64
        let prefixGuard: Int
        /// The complete lines' records — kept here only without a store.
        let records: [LogRecord]
        let tail: [LogRecord]
        let context: LineContext

        var kept: LogStore.Kept {
            LogStore.Kept(stamp: stamp, endOffset: endOffset, prefixGuard: prefixGuard, context: context)
        }
    }

    private static let guardBytes: UInt64 = 64 * 1024
    private static let readChunkSize = 1 << 20
    private static let newline = UInt8(ascii: "\n")

    private let glob: String
    private let shapes: [RecordShape]
    /// The lines whose model and project the records after them take.
    private let context: RecordContext?
    /// A line must hold one of these before it is decoded; `nil` reads every line.
    private let fragments: [[UInt8]]?
    private var entries: [URL: Entry] = [:]
    private(set) var lastScan = ScanSummary()
    private let store: LogStore?
    /// Which files and which reading of their lines the store's rows are.
    private let key: String
    /// The key the store's rows were kept under before this log named a model.
    /// Those rows still answer for the files this reading hasn't taken — the
    /// ones gone from disk — and never for a file it has read, even an empty one.
    private let earlierKey: String?
    private let beforeImportKey: String?

    var cachedFileCount: Int { entries.count }

    init(glob: String, shapes: [RecordShape], context: RecordContext? = nil, store: LogStore? = nil, key: String = "",
         earlierKey: String? = nil, beforeImportKey: String? = nil) {
        self.beforeImportKey = beforeImportKey
        self.glob = glob
        self.shapes = shapes
        self.context = context
        self.store = store
        self.key = key
        self.earlierKey = earlierKey == key ? nil : earlierKey
        // A context line must get past the prefilter too.
        if let context {
            fragments = context.fragment.flatMap { line in shapes.fragments.map { $0 + [line] } }
        } else {
            fragments = shapes.fragments
        }
    }

    /// Records from the files this log names that changed since `since`, in file
    /// order and line order within each file. Files no longer named are forgotten;
    /// unreadable ones are skipped. With a store, every kept record from `since`
    /// on, the files' that are gone included.
    func records(since: Date) -> [LogRecord] {
        records(in: LogFileFinder.files(matching: glob, changedSince: since), since: since)
    }

    /// Records from `files`, in file order and line order within each file.
    /// Files not in `files` are forgotten; unreadable ones are skipped.
    func records(in files: [URL], since: Date = .distantPast) -> [LogRecord] {
        var summary = ScanSummary()
        var kept: [URL: Entry] = [:]
        var records: [LogRecord] = []
        var tails: [LogRecord] = []
        for url in files {
            guard let entry = refreshedEntry(for: url, summary: &summary) else { continue }
            kept[url] = entry
            records.append(contentsOf: entry.records)
            tails.append(contentsOf: entry.tail)
        }
        entries = kept
        lastScan = summary
        if let store {
            // Files this reading has not taken keep the rows an earlier one
            // kept; a file it has read — even with no records — answers alone.
            // One query answers both, so a write on another connection can't
            // land between them and leave a file answered by neither.
            let kept = earlierKey.map { store.records(key: key, since: since, carryingOver: $0) }
                ?? store.records(key: key, since: since)
            return kept + tails
        }
        return records + tails
    }

    /// Reads every file the glob names into the store, whatever its age, and
    /// returns what it did — an import of logs kept elsewhere. The records stay
    /// in the store, not in memory.
    func ingest(onlyMissing: Bool = false) -> ScanSummary {
        var summary = ScanSummary()
        for file in LogFileFinder.files(matching: glob, changedSince: .distantPast) {
            var url = file
            // A literal import can spell the enumerator's /private/var path
            // as /var. Reuse the stored path so the import sees its old rows.
            if beforeImportKey != nil, store?.kept(key: key, path: file.path) == nil,
               let path = try? file.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath {
                url = URL(fileURLWithPath: path)
            }
            if onlyMissing, store?.kept(key: key, path: url.path) != nil { continue }
            _ = autoreleasepool { refreshedEntry(for: url, summary: &summary) }
        }
        entries = [:]
        return summary
    }

    // MARK: - Reading a file

    /// Reads a file from `offset` to its end, streaming it rather than loading it whole.
    /// A zstd file (`.zst`) is read as the text it holds, and `offset` counts that text.
    nonisolated func read(_ url: URL, from offset: UInt64, context start: LineContext = LineContext()) throws -> Chunk {
        var records: [LogRecord] = []
        var endOffset = offset
        var pending = Data()
        var current = start
        func take(_ data: Data) {
            // `pending` holds no newline before this read, so only the new bytes need searching.
            let searchFrom = pending.count
            pending.append(data)
            let consumed = scanCompleteLines(in: pending, searchingFrom: searchFrom, into: &records, context: &current)
            endOffset += UInt64(consumed)
            pending.removeSubrange(pending.startIndex..<pending.startIndex + consumed)
        }

        // Each chunk and the JSON objects decoded from it are autoreleased; without
        // a pool per chunk they all live until the scan ends — as much memory as
        // the logs are long.
        if Self.isCompressed(url) {
            var skip = offset
            try Self.decompress(url) { data in
                autoreleasepool {
                    let dropped = Int(min(UInt64(data.count), skip))
                    skip -= UInt64(dropped)
                    if dropped < data.count { take(data.dropFirst(dropped)) }
                }
            }
        } else {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            while try autoreleasepool(invoking: {
                guard let data = try handle.read(upToCount: Self.readChunkSize), !data.isEmpty else { return false }
                take(data)
                return true
            }) {}
        }
        return Chunk(records: records, endOffset: endOffset, tail: parseTail(pending, context: current), context: current)
    }

    /// Whether the file is zstd-compressed: read whole whenever it changes, since
    /// its bytes and its text's offsets don't line up.
    static func isCompressed(_ url: URL) -> Bool { url.pathExtension == "zst" }

    /// The text of the zstd file at `url`, handed to `body` piece by piece.
    static func decompress(_ url: URL, _ body: (Data) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let stream = ZSTD_createDStream() else { throw CocoaError(.fileReadUnknown) }
        defer { ZSTD_freeDStream(stream) }
        ZSTD_initDStream(stream)
        var output = [UInt8](repeating: 0, count: ZSTD_DStreamOutSize())
        while let data = try autoreleasepool(invoking: { try handle.read(upToCount: ZSTD_DStreamInSize()) }), !data.isEmpty {
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var input = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: 0)
                // A full output buffer may leave more to flush after the input is used up.
                var full = false
                repeat {
                    let produced = try output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int in
                        var buffer = ZSTD_outBuffer(dst: out.baseAddress, size: out.count, pos: 0)
                        let result = ZSTD_decompressStream(stream, &buffer, &input)
                        if ZSTD_isError(result) != 0 { throw CocoaError(.fileReadCorruptFile) }
                        return buffer.pos
                    }
                    full = produced == output.count
                    if produced > 0 { body(Data(output[0..<produced])) }
                } while input.pos < input.size || full
            }
        }
    }

    /// Records in `content`, every line, the last one with or without its newline.
    nonisolated func read(content: String) -> [LogRecord] {
        let data = Data(content.utf8)
        var records: [LogRecord] = []
        var current = LineContext()
        let consumed = scanCompleteLines(in: data, searchingFrom: 0, into: &records, context: &current)
        return records + parseTail(data.dropFirst(consumed), context: current)
    }

    /// Appends a record for each newline-terminated line in `data` and returns
    /// how many bytes those lines span. The first newline is searched for from
    /// `searchFrom`, which callers set past bytes already known to hold none.
    private nonisolated func scanCompleteLines(in data: Data, searchingFrom searchFrom: Int, into records: inout [LogRecord],
                                               context: inout LineContext) -> Int {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            var lineStart = 0
            var searchStart = searchFrom
            while searchStart < buffer.count,
                  let found = memchr(base + searchStart, Int32(Self.newline), buffer.count - searchStart) {
                let lineEnd = UnsafeRawPointer(found) - base
                if let record = parseLine(UnsafeRawBufferPointer(rebasing: buffer[lineStart..<lineEnd]), context: &context) {
                    records.append(record)
                }
                lineStart = lineEnd + 1
                searchStart = lineStart
            }
            return lineStart
        }
    }

    private nonisolated func parseTail(_ data: Data, context: LineContext) -> [LogRecord] {
        var context = context
        return data.withUnsafeBytes { parseLine($0, context: &context) }.map { [$0] } ?? []
    }

    /// The record on one line, or `nil` when it holds none of the shapes'
    /// fragments, isn't JSON, or isn't a record. A context line updates
    /// `context`; a record that names no model or project takes its.
    private nonisolated func parseLine(_ line: UnsafeRawBufferPointer, context current: inout LineContext) -> LogRecord? {
        guard let base = line.baseAddress,
              fragments?.contains(where: { ByteSearch.contains($0, in: line) }) ?? true,
              let json = try? JSONSerialization.jsonObject(with: Data(bytes: base, count: line.count))
        else { return nil }
        if let context, let stated = context.read(json) {
            current = stated
            return nil
        }
        return shapes.record(from: json)?.filling(model: current.model, project: current.project)
    }

    // MARK: - Keeping what was read

    private func refreshedEntry(for url: URL, summary: inout ScanSummary) -> Entry? {
        // Stamp first: lines written while reading then show up as a change next scan.
        guard let stamp = FileStamp(url: url) else { return nil }

        // What an earlier scan, or with a store an earlier launch, read of the file.
        let previous = entries[url]?.kept ?? store?.kept(key: key, path: url.path)
        if let previous, previous.stamp.isStrong, stamp.isStrong, previous.stamp.inode == stamp.inode {
            if previous.stamp == stamp {
                summary.reused += 1
                // The tail isn't kept across launches: an unfinished line is read again.
                if let entry = entries[url] { return entry }
                return entry(previous, stamp: stamp, earlier: [],
                             chunk: try? read(url, from: previous.endOffset, context: previous.context), url: url)
            }
            if stamp.size > previous.stamp.size, !Self.isCompressed(url),
               prefixGuard(of: url, length: previous.endOffset) == previous.prefixGuard,
               let chunk = try? read(url, from: previous.endOffset, context: previous.context),
               let entry = entry(previous, stamp: stamp, earlier: entries[url]?.records ?? [], chunk: chunk, url: url) {
                summary.extended += 1
                return entry
            }
        }

        guard let chunk = try? read(url, from: 0),
              let guardHash = prefixGuard(of: url, length: chunk.endOffset)
        else { return nil }
        summary.reparsed += 1
        let entry = Entry(stamp: stamp, endOffset: chunk.endOffset, prefixGuard: guardHash,
                          records: store == nil ? chunk.records : [], tail: chunk.tail, context: chunk.context)
        store?.keep(key: key, path: url.path, entry.kept, records: chunk.records, replacing: true, beforeImportKey: beforeImportKey)
        return entry
    }

    /// The file read on from `previous`: `chunk`'s complete lines follow the
    /// `earlier` ones, and go to the store when there is one.
    private func entry(_ previous: LogStore.Kept, stamp: FileStamp, earlier: [LogRecord], chunk: Chunk?, url: URL) -> Entry? {
        guard let chunk, let guardHash = prefixGuard(of: url, length: chunk.endOffset) else { return nil }
        let entry = Entry(stamp: stamp, endOffset: chunk.endOffset, prefixGuard: guardHash,
                          records: store == nil ? earlier + chunk.records : [], tail: chunk.tail, context: chunk.context)
        if !chunk.records.isEmpty || entry.kept != previous {
            store?.keep(key: key, path: url.path, entry.kept, records: chunk.records, replacing: false, beforeImportKey: beforeImportKey)
        }
        return entry
    }

    /// Hash of the first and last `guardBytes` of the file's first `length`
    /// bytes. A bounded spot check, not a proof: it catches truncate-and-rewrite
    /// and changed edges, but not a same-length edit in the middle of a prefix
    /// over 128 KB, which the append-only assumption above rules out.
    ///
    /// FNV-1a rather than `Hasher`, whose seed changes every launch: the store
    /// compares a guard written by an earlier one.
    private func prefixGuard(of url: URL, length: UInt64) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func combine<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
            for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        }
        withUnsafeBytes(of: length.littleEndian) { combine($0) }
        let headLength = min(length, Self.guardBytes)
        let tailStart = max(headLength, length - min(length, Self.guardBytes))
        do {
            try autoreleasepool {
                combine(try handle.read(upToCount: Int(headLength)) ?? Data())
                try handle.seek(toOffset: tailStart)
                combine(try handle.read(upToCount: Int(length - tailStart)) ?? Data())
            }
        } catch {
            return nil
        }
        return Int(bitPattern: UInt(hash))
    }
}

/// File metadata that changes whenever the file's content does. Each
/// platform reads it its own way (`FileStamp+macOS`, `FileStamp+Windows`).
struct FileStamp: Equatable, Sendable {
    let inode: UInt64
    let size: UInt64
    let modifiedNanos: Int64
    let changedNanos: Int64

    /// Whether the stamp can tell two versions of a file apart. A filesystem
    /// that keeps whole-second times could change a file twice with an
    /// identical stamp.
    var isStrong: Bool {
        inode != 0 && changedNanos % 1_000_000_000 != 0
    }
}
