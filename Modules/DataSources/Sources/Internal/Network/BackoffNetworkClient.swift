import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Shared persistent 429 handling for a quota service that rate-limits its
/// usage endpoint: a 429 starts an exponential backoff, persisted on disk so
/// every process (and a restart) waits it out before asking again.
struct BackoffNetworkClient: NetworkClient {
    static let minimumBackoff = QuotaRefreshPolicy.automaticInterval
    static let maximumBackoff: TimeInterval = 1800

    /// The rate-limited endpoint of each paced source.
    static let limitedPathsBySource: [String: Set<String>] = ["opencode-go": ["/zen/go/v1/usage"]]

    let base: any NetworkClient
    let throttle: BackoffThrottle
    let limitedPaths: Set<String>

    static func wrap(_ network: any NetworkClient, providerId: String, homeDirectory: URL,
                     now: @escaping @Sendable () -> Date) -> any NetworkClient {
        guard QuotaRefreshPolicy.sources.contains(providerId),
              let paths = limitedPathsBySource[providerId] else { return network }
        let url = homeDirectory.appendingPathComponent("Library/Application Support/Liang/\(providerId)-throttle.json")
        return BackoffNetworkClient(base: network, throttle: BackoffThrottle(url: url, now: now), limitedPaths: paths)
    }

    func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, limitedPaths.contains(url.path) else { return try await base.request(request) }
        if let retryAt = throttle.reserve() {
            return (Data(), Self.response(429, to: url, retryAt: retryAt, now: throttle.now()))
        }
        let (data, response) = try await base.request(request)
        guard let http = response as? HTTPURLResponse else { return (data, response) }
        guard http.statusCode == 429 else {
            // 只有真正成功的响应才能证明限流已解除；500、401 等失败响应对退避历史没有信息量。
            if (200..<300).contains(http.statusCode) { throttle.recordSuccess() }
            return (data, response)
        }
        let retryAfter = HTTPFetcher.retryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: throttle.now())
            .map(Self.sanitizedWait)
        let retryAt = throttle.recordRateLimit(retryAfter: retryAfter)
        return (data, Self.response(429, to: url, retryAt: retryAt, now: throttle.now()))
    }

    /// 服务端给的等待再长也只是「很久以后」：超出整秒可表示范围的等待既写不回
    /// `Retry-After` 头，也无法验证，按现有退避上限处理。正常值（如 3600）原样保留，
    /// 仍不受 30 分钟指数封顶影响。
    static func sanitizedWait(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return maximumBackoff }
        return seconds
    }

    private static func response(_ status: Int, to url: URL, retryAt: Date, now: Date) -> URLResponse {
        let wait = waitSeconds(until: retryAt, from: now)
        return HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                               headerFields: ["Retry-After": String(wait)])!
    }

    /// 期限到现在的整秒数，永远落在 `Int` 内：非有限或超范围的期限按现有上限算，
    /// 免得 `Int(ceil(...))` 在异常记录上 trap。
    static func waitSeconds(until retryAt: Date, from now: Date) -> Int {
        let interval = retryAt.timeIntervalSince(now)
        guard interval.isFinite else { return Int(maximumBackoff) }
        guard interval >= 1 else { return 1 }
        guard interval < Double(Int.max) else { return Int.max }
        return Int(ceil(interval))
    }
}

struct BackoffThrottle: Sendable {
    struct State: Codable, Sendable {
        var limitedAt: Date?
        var retryAt: Date?
    }

    let url: URL
    let now: @Sendable () -> Date
    private let memory: BackoffMemory

    init(url: URL, now: @escaping @Sendable () -> Date) {
        self.url = url
        self.now = now
        memory = Self.memories.memory(for: url)
    }

    /// 按记录文件共享的进程内退避事务。文件锁总在内存锁之前取得；异常路径只拿内存锁，
    /// 绝不持内存锁再等文件锁。小 JSON 的写入也在内存锁内完成，避免锁外补丁的交错窗口。
    final class BackoffMemory: @unchecked Sendable {
        private let lock = NSLock()
        private struct Backoff {
            var limitedAt: Date?
            var retryAt: Date?
            var clearedThrough: Date? = nil
        }
        /// nil 表示磁盘已同步；非 nil 是尚未同步的完整退避状态。
        /// 无期限的 Backoff 是成功解除的墓碑：清理写盘失败也不能再合入磁盘的旧历史。
        private var pending: Backoff?

        var deadline: Date? { lock.withLock { pending?.retryAt } }

        /// Reading an atomically replaced backoff file needs no write or new
        /// lock file on a successful request.
        func deadline(merging state: State) -> Date? {
            lock.withLock {
                if let retryAt = pending?.retryAt { return max(state.retryAt ?? retryAt, retryAt) }
                if let cleared = pending?.clearedThrough, let disk = state.retryAt, disk <= cleared { return nil }
                return state.retryAt
            }
        }

        /// 不变式：合并快照、状态变更、写盘结果与内存清理属于同一次加锁，故不需要清理令牌。
        /// 1. 合并时，未落盘期限只能延长磁盘期限；解除墓碑则屏蔽磁盘旧历史。
        /// 2. body 及 persist 期间，异常路径的新 429 不能插入这次快照与清理之间。
        /// 3. 写盘成功才清空 pending；失败保存 body 的最终状态（包括解除墓碑），
        ///    reserve 的失败写入不会把成功已解除的旧历史重新缓存。
        /// 4. 放开内存锁后不再清理；随后到达的 429 必然属于下一次事务，不能被本次作废。
        func transaction<T>(state: inout State, body: (inout State) -> T,
                            persist: (State) -> Bool) -> (value: T, persisted: Bool) {
            lock.withLock {
                if let pending {
                    if let retryAt = pending.retryAt {
                        state.retryAt = max(state.retryAt ?? retryAt, retryAt)
                        if state.limitedAt == nil { state.limitedAt = pending.limitedAt }
                    } else if let cleared = pending.clearedThrough,
                              let diskDeadline = state.retryAt, diskDeadline <= cleared {
                        state.limitedAt = nil
                        state.retryAt = nil
                    }
                }
                // 墓碑只屏蔽本次见过的旧期限，不能屏蔽另一进程后来写入的更晚期限。
                let clearedThrough = max(pending?.clearedThrough ?? .distantPast, state.retryAt ?? .distantPast)
                let value = body(&state)
                let persisted = persist(state)
                pending = persisted ? nil : Backoff(limitedAt: state.limitedAt, retryAt: state.retryAt,
                                                     clearedThrough: state.retryAt == nil ? clearedThrough : nil)
                return (value, persisted)
            }
        }

        /// 连锁或记录都读不到时也原子地计算并保存新期限；不可能被别的事务的清理擦掉。
        func recordRateLimit(now: Date, retryAfter: TimeInterval?) -> Date {
            lock.withLock {
                let previous = pending?.limitedAt.flatMap { started in
                    pending?.retryAt.map { max(0, $0.timeIntervalSince(started)) }
                }
                let exponential = min(BackoffNetworkClient.maximumBackoff,
                                      max(BackoffNetworkClient.minimumBackoff, (previous ?? 0) * 2))
                let candidate = now.addingTimeInterval(max(exponential, retryAfter ?? 0))
                let retryAt = max(pending?.retryAt ?? candidate, candidate)
                pending = Backoff(limitedAt: now, retryAt: retryAt)
                return retryAt
            }
        }
    }

    private static let memories = Memories()

    private final class Memories: @unchecked Sendable {
        private let lock = NSLock()
        private var byPath: [String: BackoffMemory] = [:]

        func memory(for url: URL) -> BackoffMemory {
            let path = url.standardizedFileURL.path
            return lock.withLock {
                if let existing = byPath[path] { return existing }
                let made = BackoffMemory()
                byPath[path] = made
                return made
            }
        }
    }

    /// The deadline a request must wait for, or `nil` to send it now.
    func reserve() -> Date? {
        do {
            let retryAt = memory.deadline(merging: try load())
            return retryAt.flatMap { $0 > now() ? $0 : nil }
        } catch {
            let fallback = now().addingTimeInterval(BackoffNetworkClient.minimumBackoff)
            return max(fallback, memory.deadline ?? fallback)
        }
    }

    func recordRateLimit(retryAfter: TimeInterval?) -> Date {
        do {
            return try locked { state in
                let now = self.now()
                let previous = state.limitedAt.flatMap { started in
                    state.retryAt.map { max(0, $0.timeIntervalSince(started)) }
                }
                // 指数退避只放大指数项；服务端 Retry-After 可能比封顶更久，不能被缩短。
                let exponential = min(BackoffNetworkClient.maximumBackoff,
                                      max(BackoffNetworkClient.minimumBackoff, (previous ?? 0) * 2))
                let candidate = now.addingTimeInterval(max(exponential, retryAfter ?? 0))
                // 并发在途请求可能各自收到 429，新期限只能推后，不能把已有期限提前。
                let retryAt = max(state.retryAt ?? candidate, candidate)
                state.limitedAt = now
                state.retryAt = retryAt
                return retryAt
            }.value
        } catch {
            // 连锁或记录都拿不到：仍按已知的服务端 Retry-After 给期限，并留在内存里，
            // 不能把 3600 秒改口成默认的 900 秒。
            return memory.recordRateLimit(now: now(), retryAfter: retryAfter)
        }
    }

    func recordSuccess() {
        if memory.deadline == nil, !FileManager.default.fileExists(atPath: url.path) { return }
        _ = try? locked { state in
            if let retryAt = state.retryAt, retryAt > now() { return }
            state.limitedAt = nil
            state.retryAt = nil
        }
    }

    private func locked<T>(_ body: (inout State) -> T) throws -> (value: T, persisted: Bool) {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let lockURL = url.appendingPathExtension("lock")
        // 锁文件只用来互斥，不再用来推断历史：它和记录文件都可能被一起删掉。
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, mode_t(0o600))
        guard descriptor >= 0 else { throw StoreError() }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw StoreError() }
        defer { flock(descriptor, LOCK_UN) }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockURL.path)

        var state = try load()
        return memory.transaction(state: &state, body: body) { state in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                let data = try encoder.encode(state)
                try data.write(to: url, options: .atomic)
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                return true
            } catch {
                return false
            }
        }
    }

    /// No file means no backoff on record.
    private func load() throws -> State {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return State() }
        return try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
    }

    private struct StoreError: Error {}
}
