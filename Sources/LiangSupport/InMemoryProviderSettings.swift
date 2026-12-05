import Providers
import Quotas
import Foundation

/// Copied from upstream Providers/Tests/Support: keeps settings in memory for the probe.
/// a `Provider` relies on, without touching `~/.claudebar/settings.json`.
public final class InMemoryProviderSettings: MultiAccountSettingsRepository, @unchecked Sendable {
    private var accountConfigs: [String: [ProviderAccountConfig]] = [:]
    private var defaultLabels: [String: String] = [:]
    private var enabled: [String: Bool] = [:]
    private var kinds: [String: String] = [:]
    private var cardURLs: [String: String] = [:]
    /// `"<provider>.<setting>"` → on/off, as `settings.json` keeps them.
    private var flags: [String: Bool]
    /// Quota keys hidden per provider (issue #140).
    private var hiddenKeys: [String: Set<String>] = [:]
    /// The Providers pane's order, by lineup id.
    private var order: [String] = []

    public func providerOrder() -> [String] { order }

    public func setProviderOrder(_ order: [String]) { self.order = order }

    public init(dataSourceKinds: [String: String] = [:], flags: [String: Bool] = [:]) {
        self.kinds = dataSourceKinds
        self.flags = flags
    }

    public func isOn(_ setting: String, forProvider id: String) -> Bool? {
        flags["\(id).\(setting)"]
    }

    public func setOn(_ on: Bool, _ setting: String, forProvider id: String) {
        flags["\(id).\(setting)"] = on
    }

    /// `"<provider>.<setting>"` → value, as `settings.json` keeps them.
    private var values: [String: String] = [:]

    public func value(_ setting: String, forProvider id: String) -> String? {
        values["\(id).\(setting)"]
    }

    public func setValue(_ value: String?, _ setting: String, forProvider id: String) {
        values["\(id).\(setting)"] = value
    }

    public func isEnabled(forProvider id: String) -> Bool {
        enabled[id] ?? true
    }

    public func isEnabled(forProvider id: String, defaultValue: Bool) -> Bool {
        enabled[id] ?? defaultValue
    }

    public func setEnabled(_ enabled: Bool, forProvider id: String) {
        self.enabled[id] = enabled
    }

    public func customCardURL(forProvider id: String) -> String? {
        cardURLs[id]
    }

    public func setCustomCardURL(_ url: String?, forProvider id: String) {
        cardURLs[id] = url
    }

    public func dataSourceKind(forProvider id: String) -> String? {
        kinds[id]
    }

    public func setDataSourceKind(_ kind: String, forProvider id: String) {
        kinds[id] = kind
    }

    private var cliPaths: [String: String] = [:]

    public func cliPath(forProvider id: String) -> String? {
        cliPaths[id]
    }

    public func setCLIPath(_ path: String?, forProvider id: String) {
        cliPaths[id] = path
    }

    // MARK: - Accounts

    public func accounts(forProvider id: String) -> [ProviderAccountConfig] {
        accountConfigs[id] ?? []
    }

    public func addAccount(_ config: ProviderAccountConfig, forProvider id: String) {
        accountConfigs[id, default: []].removeAll { $0.accountId == config.accountId }
        accountConfigs[id, default: []].append(config)
    }

    public func removeAccount(accountId: String, forProvider id: String) {
        accountConfigs[id]?.removeAll { $0.accountId == accountId }
    }

    public func updateAccount(_ config: ProviderAccountConfig, forProvider id: String) {
        guard let index = accountConfigs[id]?.firstIndex(where: { $0.accountId == config.accountId }) else { return }
        accountConfigs[id]?[index] = config
    }

    public func defaultAccountLabel(forProvider id: String) -> String? {
        defaultLabels[id]
    }

    public func setDefaultAccountLabel(_ label: String?, forProvider id: String) {
        defaultLabels[id] = label
    }

    private var orders: [String: [String]] = [:]

    public func accountOrder(forProvider id: String) -> [String] {
        orders[id] ?? []
    }

    public func setAccountOrder(_ accountIds: [String], forProvider id: String) {
        orders[id] = accountIds
    }

    public func hiddenQuotaKeys(forProvider id: String) -> Set<String> {
        hiddenKeys[id] ?? []
    }

    public func setHiddenQuotaKeys(_ keys: Set<String>, forProvider id: String) {
        hiddenKeys[id] = keys
    }
}
