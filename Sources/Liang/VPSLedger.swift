import Foundation

/// What each VPS account used per day. 3x-ui keeps only running counters,
/// so every read's growth since the last is added to the day of the read;
/// a counter that went down was reset, and its new value is all growth.
/// Kept on this Mac only, in `~/.liang/vps-clients.json`.
@MainActor
final class VPSLedger {
    struct Bytes: Codable, Hashable {
        var up: Double = 0
        var down: Double = 0
        var total: Double { up + down }
    }

    private struct Stored: Codable {
        /// The counters at the last read.
        var last: [String: Bytes] = [:]
        /// Date (yyyy-MM-dd, this Mac's zone) → account → growth that day.
        var days: [String: [String: Bytes]] = [:]
        /// The first read: counting starts here, so its day is only partly known.
        var since: Date?
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".liang/vps-clients.json")
    /// Days kept: two billing cycles.
    private static let kept = 62

    private var stored: Stored

    init() {
        stored = (try? JSONDecoder().decode(Stored.self, from: Data(contentsOf: Self.url))) ?? Stored()
    }

    /// A ledger of made-up days for offscreen pictures: reads no file and writes none.
    init(days: [String: [String: Bytes]], since: Date?) {
        stored = Stored(last: [:], days: days, since: since)
    }

    /// Account → bytes on `day`; empty when nothing was read that day.
    func day(_ day: String) -> [String: Bytes] { stored.days[day] ?? [:] }

    /// When counting began, on the day it began; `nil` on any other day,
    /// which is either whole or not counted at all.
    func started(on day: String) -> Date? {
        guard let since = stored.since, Self.key(since) == day else { return nil }
        return since
    }

    func record(_ clients: [VPSMonitor.Client], at date: Date) {
        guard !clients.isEmpty else { return }
        let first = stored.last.isEmpty
        if first || stored.since == nil { stored.since = date }
        let key = Self.key(date)
        for client in clients {
            let now = Bytes(up: client.up, down: client.down)
            defer { stored.last[client.name] = now }
            // The first read only sets where counting starts.
            guard !first else { continue }
            let before = stored.last[client.name] ?? Bytes()
            let grown = Bytes(up: now.up >= before.up ? now.up - before.up : now.up,
                              down: now.down >= before.down ? now.down - before.down : now.down)
            guard grown.total > 0 else { continue }
            stored.days[key, default: [:]][client.name, default: Bytes()].up += grown.up
            stored.days[key, default: [:]][client.name, default: Bytes()].down += grown.down
        }
        let oldest = Self.key(date.addingTimeInterval(-Double(Self.kept) * 86_400))
        stored.days = stored.days.filter { $0.key >= oldest }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(stored).write(to: Self.url, options: .atomic)
    }

    static func key(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
