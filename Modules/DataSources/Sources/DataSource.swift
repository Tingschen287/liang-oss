import Diagnostics
import Quotas
import Foundation

/// ONE type that fetches for every provider: its definition, made live by
/// `DataSources.make` with only the connection its fetch needs.
///
/// `fetchUsage()` is *Fetching usage data…*: look up the key, fetch, map.
/// `fetchResponse()` is *Test Connection*: it stops before mapping, so a person
/// with nothing mapped yet can see what came back.
public struct DataSource: Sendable {
    public let definition: DataSourceDefinition
    public let providerId: String

    private let credentials: (any CredentialFinding)?
    private let refresher: (any CredentialRefreshing)?
    private let fetcher: any Fetching
    private let mapper: any Reading
    private let contextFiles: [String: JSONFileReader]
    private let recoveries: [String: any Recovering]
    private let requiredFiles: [String]
    private let memory: UsageMemory
    private let now: @Sendable () -> Date

    init(
        definition: DataSourceDefinition,
        providerId: String,
        credentials: (any CredentialFinding)?,
        refresher: (any CredentialRefreshing)?,
        fetcher: any Fetching,
        mapper: any Reading,
        contextFiles: [String: JSONFileReader],
        recoveries: [String: any Recovering],
        requiredFiles: [String] = [],
        now: @escaping @Sendable () -> Date
    ) {
        self.definition = definition
        self.providerId = providerId
        self.credentials = credentials
        self.refresher = refresher
        self.fetcher = fetcher
        self.mapper = mapper
        self.contextFiles = contextFiles
        self.recoveries = recoveries
        self.requiredFiles = requiredFiles
        self.memory = UsageMemory()
        self.now = now
    }

    public var kind: String { definition.kind }

    /// Whether this data source looks a credential up at all — `false` for
    /// the ones that run on no key (a CLI, a local server). Its keeps are
    /// then attributed to this Mac's account, not a key's fingerprint
    /// (review 3, N1).
    public var needsCredential: Bool { credentials != nil }

    /// How long a fetched usage is served again — also the provider's
    /// background refresh floor while this data source is active.
    public var cacheTTL: TimeInterval? { definition.cache?.ttl }

    /// The data source that takes over when this one finds no key — its
    /// `fallbackOn.authenticationRequired` — or `nil` when it has its key.
    public var handOffWithoutKey: String? {
        hasKey ? nil : definition.fallbackOn[UsageError.authenticationRequired.tag]
    }

    /// Whether the key lookup finds a key — *OAuth credentials found*.
    /// `true` for a data source that needs none.
    public var hasKey: Bool {
        guard credentials != nil else { return true }
        return readyCredential(opening: false) != nil
    }

    /// *Configured*: the files it needs exist, the key answers (when one is
    /// needed), belongs to the expected account, and the CLI exists. A key
    /// it cannot confirm — not found, or the lookup itself failed — is not
    /// remembered for the next check: a key added, removed, or unreadable
    /// shows up the next time this is asked (review 4, R4-1).
    public func isReady() async -> Bool {
        guard requiredFiles.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else { return false }
        var credential: Credential?
        if credentials != nil {
            guard let found = readyCredential(opening: true) else { return false }
            credential = found.credential
        }
        guard isExpectedLogin(credential) else { return false }
        return fetcher.isReady()
    }

    /// What an identity field holds — the account id, the email — read from
    /// the credential or a context file. Never a token; `nil` when nothing
    /// answers.
    public func value(of field: IdentityField) -> String? {
        let credential = readyCredential(opening: false)?.credential
        return read(field, credential: credential.map { Credential(Self.withoutSecrets($0.values)) })
    }

    /// A one-way fingerprint of the credential's token, for attributing kept
    /// figures to the account whose key produced them: sources keyed in the
    /// vault have no login file, so the key itself is the account. The token
    /// leaves this call only as a digest. A confirmation this round already
    /// made — readiness, or the fetch's own lookup — is reused, so a pass
    /// does not add a vault read (review 3, R3-3). A confirmation from an
    /// earlier attribution, or from a round that has since closed, is not:
    /// a fingerprint this round cannot stand behind is never reused
    /// (review 3, R3-2; review 4, R4-2).
    public var tokenFingerprint: String? {
        guard credentials != nil else { return nil }
        switch memory.recallForAttribution() {
        case .hit(let confirmation):
            return confirmation.fingerprint
        case .skip:
            return nil
        case .lookup:
            let found: FoundCredential?
            do {
                found = try findFresh()
            } catch {
                memory.storeArm(.none)
                return nil
            }
            let confirmation = confirmation(of: found)
            memory.storeArm(confirmation)
            return confirmation.fingerprint
        }
    }

    /// The pass is over. A lookup it did not run is not a candidate next
    /// time: the readiness check that opens the next pass looks up again,
    /// and attribution ignores what this one left behind (review 4, R4-2).
    public func closeCredentialRound() {
        memory.expire()
    }

    /// Whether the confirmation still holds a secret field (`token`,
    /// `refreshToken`, `idToken`). A lookup keeps the fingerprint and the
    /// identity with those fields removed, never the token itself
    /// (review 4, S2).
    var rememberedConfirmationKeepsASecret: Bool { memory.keepsASecret }

    /// The digest that stands for a looked-up credential: `nil` when its
    /// token is empty — no key, no account.
    private static func fingerprint(of credential: Credential) -> String? {
        credential.token.flatMap { $0.isEmpty ? nil : AttributionFingerprint.of($0) }
    }

    /// Looks up the key and fetches. Nothing is mapped and nothing is saved.
    /// Throws a `DataSourceError` naming the step that failed.
    public func fetchResponse() async throws -> Response {
        try await fetch().response
    }

    /// *Fetching usage data…* — `mapping.read(fetchResponse())`, served from
    /// the cache while it is fresh, and refused without a request while a
    /// rate limit lasts. The refusal still looks the key up once: this round
    /// walked here, and a fallback whose readiness check did not run would
    /// otherwise drop its keep — a fingerprint left stale by the last round
    /// is skipped (review 5, R5-1). Throws a `DataSourceError` naming the
    /// step that failed.
    public func fetchUsage() async throws -> UsageSnapshot {
        if let ttl = cacheTTL, let cached = memory.snapshot(within: ttl, now: now()) {
            return cached
        }
        if let retryAt = memory.rateLimit(now: now()) {
            // One lookup, the one the fetch would have run. It marks the key
            // confirmed for this round's candidates. A lookup that fails does
            // not replace the rate limit: the wait is still why this refused.
            _ = try? lookUp()
            throw DataSourceError(.fetch, .rateLimited(retryAt: retryAt), httpStatus: 429)
        }
        do {
            let usage = try await fetchAndRead(recovering: true)
            if cacheTTL != nil { memory.remember(usage, at: now()) }
            return usage
        } catch let error as DataSourceError {
            if case .rateLimited(let retryAt) = error.reason { memory.remember(rateLimitUntil: retryAt) }
            throw error
        }
    }

    /// *Map fields*' live card: reads a response already fetched.
    public func read(_ response: Response) throws -> UsageSnapshot {
        try read(response, credential: nil)
    }

    // MARK: - Private

    /// The key for a readiness check. Attribution's lookup serves the next
    /// `isReady` once — cold start attributes, then checks availability,
    /// on one vault read (review 3, R3-3). That check's own lookup, and the
    /// fetch's, do not serve the check after them: a missing key must not
    /// stay missing, and a removed key must not stay present (review 4,
    /// R4-1). `opening` is the start of `isReady`; `hasKey` and an identity
    /// field in the same check still share what it just found.
    private func readyCredential(opening: Bool) -> FoundCredential? {
        if opening { memory.closeReadyShare() }
        if let confirmation = memory.takeForReady() {
            return credential(from: confirmation)
        }
        let found: FoundCredential?
        do {
            found = try findFresh()
        } catch {
            memory.storeConfirmed(.none, readyShare: true)
            return nil
        }
        let confirmation = confirmation(of: found)
        memory.storeConfirmed(confirmation, readyShare: true)
        return credential(from: confirmation)
    }

    /// The vault, asked now. `nil` when nothing is there. Throws when the
    /// vault itself cannot be asked.
    private func findFresh() throws -> FoundCredential? {
        guard let credentials else { return nil }
        guard var found = try credentials.find() else { return nil }
        found.credential = registering(found.credential)
        return found
    }

    /// What memory may keep of a lookup: the fingerprint, whether a key
    /// answered, and the identity with its secrets removed. Never the token
    /// (review 4, S2).
    private func confirmation(of found: FoundCredential?) -> CredentialConfirmation {
        guard let found else { return .none }
        return CredentialConfirmation(found: true, fingerprint: Self.fingerprint(of: found.credential),
                                      identity: Self.withoutSecrets(found.credential.values))
    }

    /// The credential a readiness check may see. No token, and no way to
    /// write one back — the fetch holds the real credential itself.
    private func credential(from confirmation: CredentialConfirmation) -> FoundCredential? {
        guard confirmation.found else { return nil }
        return FoundCredential(credential: Credential(confirmation.identity), save: nil)
    }

    private func fetchAndRead(recovering: Bool) async throws -> UsageSnapshot {
        let (response, credential) = try await fetch()
        do {
            return try read(response, credential: credential)
        } catch let failure as DataSourceError {
            guard recovering, let recovery = recoveries[failure.reason.tag], recovery.recover() else { throw failure }
            AppLog.probes.info("\(providerId) \(kind): recovered from \(failure.reason.tag), trying once more")
            return try await fetchAndRead(recovering: false)
        }
    }

    private func read(_ response: Response, credential: Credential?) throws -> UsageSnapshot {
        let facts = MappingFacts(
            credential: visibleCredential(credential),
            context: contextFiles.mapValues { $0.fields() }
        )
        do {
            let who = facts.context[SignedInAs.name] ?? [:]
            return try mapper.read(response, facts: facts, providerId: providerId)
                .signedIn(email: who["email"], organization: who["organization"])
        } catch {
            throw DataSourceError.wrap(error, as: .mapping)
        }
    }

    /// What a mapping may read of the credential — never a token. A script
    /// sees only the values it names.
    private func visibleCredential(_ credential: Credential?) -> [String: String] {
        guard let credential else { return [:] }
        let values = Self.withoutSecrets(credential.values)
        if case .script(let script) = definition.mapping {
            return values.filter { script.credential.contains($0.key) }
        }
        return values
    }

    private static func withoutSecrets(_ values: [String: String]) -> [String: String] {
        values.filter { !secretFields.contains($0.key) }
    }

    /// The fields a credential keeps to itself.
    private static let secretFields: Set = ["token", "refreshToken", "idToken"]

    /// Every credential the fetch touches registers its secret fields with
    /// the log's scrubber — the one place the law is held, whatever lookup
    /// found it and whatever refresh renewed it ([CANONICAL_MODEL §5]).
    private func registering(_ credential: Credential) -> Credential {
        for (name, value) in credential.values where Self.secretFields.contains(name) {
            SecretRedactor.register(value)
        }
        return credential
    }

    private func read(_ field: IdentityField, credential: Credential?) -> String? {
        switch field {
        case .credential(let name): credential?[name]
        case .context(let file, let field): contextFiles[file]?.fields()[field]
        }
    }

    private func isExpectedLogin(_ credential: Credential?) -> Bool {
        guard let identity = definition.identity else { return true }
        return read(identity.field, credential: credential) == identity.equals
    }

    /// Fails closed when the login now belongs to another account.
    private func checkIdentity(_ credential: Credential?) throws {
        guard let identity = definition.identity else { return }
        guard isExpectedLogin(credential) else {
            throw DataSourceError(.lookup, .sessionExpired(hint: identity.hint))
        }
    }

    private func fetch() async throws -> (response: Response, credential: Credential?) {
        for file in requiredFiles where !FileManager.default.fileExists(atPath: file) {
            // ClaudeBar never starts a login itself (#216).
            AppLog.probes.error("\(providerId) \(kind): no \(file) — refusing to run")
            throw DataSourceError(.lookup, .authenticationRequired)
        }
        var found = try lookUp()
        try checkIdentity(found?.credential)
        let result = try await fetchWith(&found)
        if definition.identity != nil {
            try checkIdentity((try? credentials?.find())?.credential)
        }
        return result
    }

    private func fetchWith(_ found: inout FoundCredential?) async throws -> (response: Response, credential: Credential?) {

        if let refresher, let current = found, refresher.isDue(current.credential) {
            do {
                found = try await refreshed(current, by: refresher)
            } catch let error as DataSourceError {
                if let rotated = rotated(since: current) {
                    // Another program — the CLI that owns the credential —
                    // already refreshed it. Its token is the one to use.
                    found = rotated
                } else if error.reason.isSessionExpired {
                    throw error
                } else {
                    // A proactive refresh that fails is not fatal: the token
                    // we have may still work.
                    AppLog.probes.warning("\(providerId) \(kind): refresh failed, trying the current token")
                }
            }
        }

        do {
            return (try await fetcher.fetch(with: found?.credential), found?.credential)
        } catch let refused as HTTPStatusError {
            guard let refresher, let current = found, refresher.retryStatuses.contains(refused.status) else {
                throw fetchError(refused)
            }
            AppLog.probes.info("\(providerId) \(kind): HTTP \(refused.status), refreshing the token once")
            let renewed: FoundCredential
            do {
                renewed = try await refreshed(current, by: refresher)
            } catch {
                guard let rotated = rotated(since: current) else { throw error }
                renewed = rotated
            }
            do {
                return (try await fetcher.fetch(with: renewed.credential), renewed.credential)
            } catch {
                throw fetchError(error)
            }
        } catch {
            throw fetchError(error)
        }
    }

    /// The fetch's lookup: always fresh — the vault, not memory, decides —
    /// and its answer is what attribution may reuse for the rest of this
    /// pass. It does not serve the next readiness check: that check looks
    /// again (review 4, R4-1).
    private func lookUp() throws -> FoundCredential? {
        guard let credentials else { return nil }
        let found: FoundCredential?
        do {
            found = try credentials.find()
        } catch {
            memory.storeConfirmed(.none, readyShare: false)
            throw DataSourceError.wrap(error, as: .lookup)
        }
        guard var found else {
            memory.storeConfirmed(.none, readyShare: false)
            throw DataSourceError(.lookup, .authenticationRequired)
        }
        found.credential = registering(found.credential)
        memory.storeConfirmed(confirmation(of: found), readyShare: false)
        return found
    }

    /// The credential looked up again, when its token is no longer `current`'s.
    private func rotated(since current: FoundCredential) -> FoundCredential? {
        guard var fresh = try? credentials?.find(),
              fresh.credential.token != current.credential.token else { return nil }
        AppLog.probes.info("\(providerId) \(kind): the credential changed on disk; using the new one")
        fresh.credential = registering(fresh.credential)
        memory.storeConfirmed(confirmation(of: fresh), readyShare: false)
        return fresh
    }

    /// Refreshes the token and writes it back where it was found — or, when
    /// its owner renewed it, reads it again from there.
    private func refreshed(_ found: FoundCredential, by refresher: any CredentialRefreshing) async throws -> FoundCredential {
        var renewed = found
        do {
            renewed.credential = registering(try await refresher.refresh(found.credential))
        } catch {
            throw DataSourceError.wrap(error, as: .lookup)
        }
        guard refresher.writesBack else {
            guard var reread = try? credentials?.find() else { throw DataSourceError(.lookup, .authenticationRequired) }
            reread.credential = registering(reread.credential)
            memory.storeConfirmed(confirmation(of: reread), readyShare: false)
            return reread
        }
        renewed.save?(renewed.credential)
        memory.storeConfirmed(confirmation(of: renewed), readyShare: false)
        return renewed
    }

    /// A worker's failure, worded by the definition.
    private func fetchError(_ error: Error) -> DataSourceError {
        guard let failure = error as? any ReportedFailure else { return DataSourceError.wrap(error, as: .fetch) }
        return DataSourceError(.fetch, definition.reason(for: failure), httpStatus: (error as? HTTPStatusError)?.status)
    }
}

extension UsageError {
    var isSessionExpired: Bool {
        if case .sessionExpired = self { return true }
        return false
    }

    /// The name a definition uses for this failure — `fallbackOn` and `recover` keys.
    public var tag: String {
        switch self {
        case .cliNotFound: "cliNotFound"
        case .authenticationRequired: "authenticationRequired"
        case .sessionExpired: "sessionExpired"
        case .parseFailed: "parseFailed"
        case .timeout: "timeout"
        case .noData: "noData"
        case .paused: "paused"
        case .updateRequired: "updateRequired"
        case .folderTrustRequired: "folderTrustRequired"
        case .executionFailed: "executionFailed"
        case .subscriptionRequired: "subscriptionRequired"
        case .rateLimited: "rateLimited"
        }
    }
}

// MARK: - The workers' roles (internal: the factory picks them)

/// A credential found, and how to write a refreshed one back where it came from.
struct FoundCredential: Sendable {
    var credential: Credential
    let save: (@Sendable (Credential) -> Void)?
}

/// What a mapping may read besides the response: the credential values it was
/// allowed to see, and the fields of each context file.
struct MappingFacts: Sendable {
    var credential: [String: String] = [:]
    var context: [String: [String: String]] = [:]
}

protocol CredentialFinding: Sendable {
    /// `nil` when nothing answered — *Key needed*.
    func find() throws -> FoundCredential?
}

protocol CredentialRefreshing: Sendable {
    var retryStatuses: [Int] { get }
    /// Whether the renewed credential is ClaudeBar's to write back, or the
    /// owner wrote it and it is read again.
    var writesBack: Bool { get }
    func isDue(_ credential: Credential) -> Bool
    func refresh(_ credential: Credential) async throws -> Credential
}

protocol Fetching: Sendable {
    func isReady() -> Bool
    func fetch(with credential: Credential?) async throws -> Response
}

protocol Reading: Sendable {
    func read(_ response: Response, facts: MappingFacts, providerId: String) throws -> UsageSnapshot
}

/// A fix tried once when the mapping reports a failure. `true` when it changed
/// something worth trying again for.
protocol Recovering: Sendable {
    func recover() -> Bool
}

/// An HTTP answer outside 2xx, kept with its status so a refresh can be tried.
struct HTTPStatusError: ReportedFailure {
    let status: Int
    let reason: UsageError

    var fact: ErrorFact? {
        if case .rateLimited = reason { return nil }
        return .httpStatus(status)
    }
}

/// The last usage and a rate limit's end, kept between refreshes.
final class UsageMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (usage: UsageSnapshot, at: Date)?
    private var retryAt: Date?
    /// What the last lookup established for this data source. Not the
    /// credential: a fingerprint, whether a key answered, and the identity
    /// with its secrets removed (review 4, S2).
    ///
    /// - `empty`: nothing has been asked. The next attribution looks up.
    /// - `arm`: attribution just looked up. The next readiness check may
    ///   use it once, then it becomes a confirmation. Another attribution
    ///   does not reuse it (review 4, R4-1 / R4-2).
    /// - `confirmed`: readiness or the fetch looked up. Attribution may
    ///   reuse it until the round closes. `readyShare` lets `hasKey` and an
    ///   identity field share the check that just ran; the next `isReady`
    ///   closes that share and looks up again.
    /// - `stale`: the round closed. Attribution skips it. Readiness looks up.
    private var credentialMemory: CredentialMemory = .empty

    func snapshot(within ttl: TimeInterval, now: Date) -> UsageSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let last, now.timeIntervalSince(last.at) < ttl else { return nil }
        return last.usage
    }

    func remember(_ usage: UsageSnapshot, at date: Date) {
        lock.lock(); defer { lock.unlock() }
        last = (usage, date)
    }

    func rateLimit(now: Date) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard let retryAt, retryAt > now else {
            retryAt = nil
            return nil
        }
        return retryAt
    }

    func remember(rateLimitUntil date: Date) {
        lock.lock(); defer { lock.unlock() }
        retryAt = date
    }

    func recallForAttribution() -> AttributionRecall {
        lock.lock(); defer { lock.unlock() }
        switch credentialMemory {
        case .confirmed(let confirmation, _): return .hit(confirmation)
        case .empty: return .lookup
        case .arm, .stale: return .skip
        }
    }

    /// The confirmation a readiness check may use without a new lookup, or
    /// `nil` when it has to ask the vault.
    func takeForReady() -> CredentialConfirmation? {
        lock.lock(); defer { lock.unlock() }
        switch credentialMemory {
        case .arm(let confirmation):
            credentialMemory = .confirmed(confirmation, readyShare: true)
            return confirmation
        case .confirmed(let confirmation, true):
            return confirmation
        case .empty, .stale, .confirmed:
            return nil
        }
    }

    /// The next `isReady` does not reuse the previous check's lookup.
    func closeReadyShare() {
        lock.lock(); defer { lock.unlock() }
        if case .confirmed(let confirmation, true) = credentialMemory {
            credentialMemory = .confirmed(confirmation, readyShare: false)
        }
    }

    func storeArm(_ confirmation: CredentialConfirmation) {
        lock.lock(); defer { lock.unlock() }
        credentialMemory = .arm(confirmation)
    }

    func storeConfirmed(_ confirmation: CredentialConfirmation, readyShare: Bool) {
        lock.lock(); defer { lock.unlock() }
        credentialMemory = .confirmed(confirmation, readyShare: readyShare)
    }

    /// This pass is over. Nothing it remembered is a candidate afterwards.
    func expire() {
        lock.lock(); defer { lock.unlock() }
        credentialMemory = .stale
    }

    var keepsASecret: Bool {
        lock.lock(); defer { lock.unlock() }
        switch credentialMemory {
        case .arm(let confirmation), .confirmed(let confirmation, _):
            return confirmation.keepsSecret
        case .empty, .stale:
            return false
        }
    }
}

/// What memory keeps of one lookup. No token and no refresh token — those
/// stay in the vault until a fetch reads them for itself (review 4, S2).
struct CredentialConfirmation: Sendable, Equatable {
    var found: Bool
    var fingerprint: String?
    var identity: [String: String]

    static let none = CredentialConfirmation(found: false, fingerprint: nil, identity: [:])

    private static let secretFields: Set<String> = ["token", "refreshToken", "idToken"]

    var keepsSecret: Bool { !identity.keys.allSatisfy { !Self.secretFields.contains($0) } }
}

/// How far a remembered lookup may still be trusted.
private enum CredentialMemory {
    case empty
    case stale
    case arm(CredentialConfirmation)
    case confirmed(CredentialConfirmation, readyShare: Bool)
}

/// What attribution may do with the memory: use it, ignore it, or look up.
enum AttributionRecall {
    case hit(CredentialConfirmation)
    case skip
    case lookup
}
