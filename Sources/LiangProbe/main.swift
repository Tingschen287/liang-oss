import Foundation
import DataSources
import Providers
import LiangSupport
import Quotas

// liang-probe: refreshes each named built-in provider once and prints what came back,
// so the data layer can be checked without a UI.
//
//   swift run liang-probe claude codex
//   swift run liang-probe            # every built-in provider
//   swift run liang-probe --history claude   # read usage history, report time and peak memory

@MainActor
func probe(_ id: String) async {
    print("== \(id)")
    do {
        let provider = try ProviderFactory.make(id, settings: InMemoryProviderSettings())
        let account = provider.defaultAccount
        let available = id == "opencode-go" ? true : await provider.isAvailable(account)
        guard available else {
            print(id == "opencode-go" ? "   本机未配置" : "   not available on this Mac")
            return
        }
        let snapshot: UsageSnapshot
        if id == "opencode-go" {
            // Go has one API source. Read it directly so its typed diagnostic
            // survives Provider/Account's presentation-only UsageError facade.
            guard let source = provider.dataSources(for: account).first(where: { $0.kind == provider.configuration.activeKind }) else {
                throw DataSourceError(.lookup, .authenticationRequired)
            }
            snapshot = try await source.fetchUsage()
        } else {
            snapshot = try await provider.refresh(account)
        }
        if id == "opencode-go" {
            let formatter = ISO8601DateFormatter()
            for quota in snapshot.quotas {
                print("   \(quota.quotaType.displayName): used=\(quota.percentUsed)% resetsAt=\(quota.resetsAt.map { formatter.string(from: $0) } ?? "-")")
            }
            return
        }
        if let email = snapshot.accountEmail { print("   account: \(email)") }
        if let tier = snapshot.accountTier { print("   tier: \(tier)") }
        for quota in snapshot.quotas {
            print("   quota: \(quota)")
        }
        if let cost = snapshot.costUsage { print("   cost: \(cost)") }
        if let report = snapshot.dailyUsageReport { print("   daily: \(report)") }
        print("   captured: \(snapshot.capturedAt)")
    } catch {
        if id == "opencode-go" { print("   \((error as? DataSourceError)?.probeDescription ?? "读取失败（未知类别）")") } else { print("   error: \(error)") }
    }
}

/// Reads the provider's usage history the way the app does, then reports the
/// time it took and the process's peak resident memory.
@MainActor
func probeHistory(_ id: String) async {
    print("== \(id) history")
    do {
        let provider = try ProviderFactory.make(id, settings: InMemoryProviderSettings())
        guard let history = provider.usageHistory else {
            print("   no usage history")
            return
        }
        let start = Date()
        await history.read()
        let month = history.lastThirtyDays?.stats ?? []
        let increment = month.reduce(0) { $0 + $1.inputTokens + $1.outputTokens + $1.cacheCreationTokens }
        print("   today: \(history.report.map { "\($0.today.inputTokens + $0.today.outputTokens + $0.today.cacheCreationTokens)" } ?? "-")")
        print("   30 days: \(increment) over \(month.filter { !$0.isEmpty }.count) days")
        print(String(format: "   took %.1fs, peak RSS %d MB", Date().timeIntervalSince(start), peakMegabytes()))
    } catch {
        if id == "opencode-go" { print("   \((error as? DataSourceError)?.probeDescription ?? "读取失败（未知类别）")") } else { print("   error: \(error)") }
    }
}

func peakMegabytes() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss) / 1_048_576 // bytes on macOS
}

/// Imports log files kept elsewhere into a provider's usage history:
/// `liang-probe --import claude '/backup/cco/projects/**/*.jsonl'`.
@MainActor
func importHistory(_ id: String, glob: String) async {
    print("== \(id) import \(glob)")
    do {
        let provider = try ProviderFactory.make(id, settings: InMemoryProviderSettings())
        guard let history = provider.usageHistory else {
            print("   no usage history")
            return
        }
        let start = Date()
        guard let result = await history.importHistory(glob: glob) else {
            print("   this log can't import")
            return
        }
        print(String(format: "   files read %d, already in %d, took %.1fs, peak RSS %d MB",
                     result.read, result.unchanged, Date().timeIntervalSince(start), peakMegabytes()))
    } catch {
        if id == "opencode-go" { print("   \((error as? DataSourceError)?.probeDescription ?? "读取失败（未知类别）")") } else { print("   error: \(error)") }
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--import", arguments.count == 3 {
    await importHistory(arguments[1], glob: arguments[2])
    exit(0)
}
let history = arguments.first == "--history"
if history { arguments.removeFirst() }
let ids = arguments.isEmpty ? ProviderFactory.builtInDefinitions.keys.sorted() : arguments
for id in ids {
    if history { await probeHistory(id) } else { await probe(id) }
}
