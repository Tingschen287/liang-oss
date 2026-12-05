import Foundation

/// Made-up VPS figures for offscreen pictures and tests. No host, account,
/// credential or file is read: the cycle, the accounts and every byte are
/// invented here, and the monitor never starts a probe.
@MainActor
enum VPSPreview {
    /// A cycle in progress with three anonymous accounts; the first day has
    /// no full per-account record, so it stays grey like a real first day.
    /// Only the days up to today carry traffic, and the totals are derived
    /// from those days the way `vps_probe.py` derives them: used is the sum
    /// of the days, per day is used over the days counted, and the rest follow.
    static func monitor(now: Date = Date()) -> VPSMonitor {
        let gb = 1_073_741_824.0
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -25, to: today)!
        let reset = calendar.date(byAdding: .day, value: 5, to: today)!
        var days: [String: Double] = [:]
        var ledgerDays: [String: [String: VPSLedger.Bytes]] = [:]
        var totals: [String: VPSLedger.Bytes] = [:]
        let names = ["账号 A", "账号 B", "账号 C"]
        let weights = [1.6, 1.2, 0.8]
        let weightSum = weights.reduce(0, +)
        // Start through today. A day after today has no traffic yet.
        for offset in 0...25 {
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            let key = VPSLedger.key(date)
            let curve = 11.0 + Double((offset * 7) % 9) + Double(offset % 3) * 1.7
            days[key] = curve * gb
            // 3x-ui's counters cover the whole cycle; the first day began
            // counting at 10:20, so only that part of it is known.
            let counted = offset == 0 ? 0.55 : 1
            var split: [String: VPSLedger.Bytes] = [:]
            for (index, name) in names.enumerated() {
                let jitter = 1 + Double((offset * (index + 3)) % 5) / 20
                let total = curve * gb * 0.48 * weights[index] / weightSum * jitter * counted
                let bytes = VPSLedger.Bytes(up: total * 0.42, down: total * 0.58)
                split[name] = bytes
                totals[name, default: VPSLedger.Bytes()].up += bytes.up
                totals[name, default: VPSLedger.Bytes()].down += bytes.down
            }
            ledgerDays[key] = split
        }
        let billing = days.values.reduce(0, +)
        let daysIn = days.count
        let perDay = billing / Double(daysIn)
        let quota = 1000 * gb
        var reading = VPSMonitor.Reading(used: billing, quota: quota,
                                         percent: (billing / quota * 1000).rounded() / 10,
                                         reset: VPSLedger.key(reset),
                                         daysLeft: Int((quota - billing) / perDay),
                                         start: VPSLedger.key(start), daysIn: daysIn,
                                         perDay: perDay, days: days)
        reading.clients = names.map {
            VPSMonitor.Client(name: $0, up: totals[$0]?.up ?? 0, down: totals[$0]?.down ?? 0)
        }
        let since = calendar.date(byAdding: .hour, value: 10, to: start)!.addingTimeInterval(20 * 60)
        return VPSMonitor(preview: reading, ledger: VPSLedger(days: ledgerDays, since: since))
    }

    /// A Mac with the VPS configured whose read failed and has never succeeded.
    static func failed() -> VPSMonitor {
        VPSMonitor(preview: nil, error: "连不上（服务器断开 SSH）", ledger: VPSLedger(days: [:], since: nil))
    }
}
