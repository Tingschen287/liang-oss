import Foundation
import Quotas

/// Synthetic rows for previews, tests and screenshots. Every number is made
/// up by a small deterministic generator: two runs on the same calendar day
/// draw the same pictures. Nothing here reads a file, a credential or the network.
public enum SyntheticRows {
    /// Rows for a typical person: six personal sources, five Other-group plans
    /// and the archived third-party history.
    public static func make(now: Date = Date()) -> [QuotaRow] {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: midnight)!
        let in3Days = calendar.date(byAdding: .day, value: 3, to: midnight)!
        let capturedNow = now.addingTimeInterval(-60)

        func quota(_ left: Double, _ type: QuotaType, _ id: String, resets: Date? = nil, text: String? = nil) -> UsageQuota {
            UsageQuota(percentRemaining: left, quotaType: type, providerId: id, resetsAt: resets, resetText: text)
        }
        func snapshot(_ id: String, _ quotas: [UsageQuota], tier: AccountTier? = nil) -> UsageSnapshot {
            UsageSnapshot(providerId: id, quotas: quotas, capturedAt: capturedNow, accountTier: tier)
        }

        var rows: [String: QuotaRow] = [:]
        func add(_ id: String, _ build: (inout QuotaRow) -> Void) {
            var row = QuotaRow(id: id)
            build(&row)
            rows[id] = row
        }

        add("claude") {
            $0.available = true
            $0.snapshot = snapshot("claude", [quota(72, .session, "claude", resets: tomorrow),
                                              quota(38, .weekly, "claude", resets: in3Days)], tier: .claudeMax)
        }
        add("codex") {
            $0.available = true
            $0.snapshot = snapshot("codex", [quota(91, .session, "codex", resets: tomorrow),
                                             quota(64, .weekly, "codex", resets: in3Days)], tier: .custom("Pro"))
        }
        add("grok") {
            $0.available = true
            $0.snapshot = snapshot("grok", [quota(55, .modelSpecific("Grok 4"), "grok", text: "明天")], tier: .custom("SuperGrok"))
        }
        add("kimi") {
            $0.available = true
            $0.isUsageOnly = true
        }
        add("antigravity") {
            $0.available = true
            $0.snapshot = snapshot("antigravity", [quota(100, .modelSpecific("Gemini Flash"), "antigravity", resets: tomorrow),
                                                   quota(82, .modelSpecific("Gemini Pro"), "antigravity", resets: tomorrow),
                                                   quota(9, .modelSpecific("Claude"), "antigravity", resets: in3Days)],
                                   tier: .custom("Ultra"))
        }
        add("opencode-go") {
            $0.available = true
            $0.snapshot = snapshot("opencode-go", [quota(100, .timeLimit("滚动"), "opencode-go", resets: tomorrow),
                                                      quota(96, .timeLimit("本周"), "opencode-go", resets: in3Days),
                                                      quota(98, .timeLimit("本月"), "opencode-go", resets: in3Days)])
            $0.colorsByModel = true
        }
        add("grok-team") {
            $0.available = true
            $0.snapshot = snapshot("grok-team", [quota(70, .session, "grok-team", resets: tomorrow)], tier: .custom("Team"))
        }
        add("kimi-other") {
            $0.available = true
            $0.snapshot = snapshot("kimi-other", [
                quota(75, .session, "kimi-other", resets: now.addingTimeInterval(3 * 3600)),
                quota(50, .weekly, "kimi-other", resets: in3Days),
                quota(90, .timeLimit("本月"), "kimi-other", resets: in3Days),
            ], tier: .custom("Andante"))
        }
        add("minimax") {
            $0.available = true
            $0.snapshot = snapshot("minimax", [quota(44, .session, "minimax", resets: tomorrow),
                                               quota(81, .weekly, "minimax", resets: in3Days)], tier: .custom("Max"))
        }
        add("zai") {
            $0.available = true
            $0.snapshot = snapshot("zai", [quota(23, .session, "zai", resets: tomorrow)], tier: .custom("GLM Max"))
        }
        add("deepseek") {
            $0.available = true
            let balance = UsageQuota(percentRemaining: 100, quotaType: .timeLimit("余额"), providerId: "deepseek",
                                     dollarRemaining: 38.2, currency: "CNY")
            $0.snapshot = snapshot("deepseek", [balance])
        }
        add("claude-code-3p") { _ in }

        // History: a year of days, today by the hour.
        let models: [String: [String]] = [
            "claude": ["claude-opus-4-8", "claude-sonnet-5-5", "claude-haiku-4-5"],
            "codex": ["gpt-6.1-sol", "gpt-5.5-codex"],
            "grok": ["grok-4.3", "grok-4.3-fast"],
            "kimi": ["k3.1-pro", "kimi-k2.5"],
            "antigravity": ["gemini-3.8-flash", ""],
            "opencode-go": ["glm-5.1", "kimi-k3", "deepseek-v4", "gpt-5.5", "claude-sonnet-5-5"],
            "claude-code-3p": ["glm-5.1", "deepseek-v4"],
        ]
        let priced: Set = ["claude", "codex"]
        let projects = ["/work/ledger-sync", "/work/graph-control", "/work/liang", "/work/dashboards", "/work/notes"]
        for (index, id) in ["claude", "codex", "grok", "kimi", "antigravity", "opencode-go", "claude-code-3p"].enumerated() {
            var rng = Rng(seed: UInt64(index + 1) * 7919)
            let names = models[id] ?? []
            var year: [DailyUsageStat] = []
            for back in stride(from: 364, through: 0, by: -1) {
                let date = calendar.date(byAdding: .day, value: -back, to: midnight)!
                // Quiet stretches and busy ones; the older the day, the likelier it was empty.
                let dormant = back != 0 && (rng.next(100) < 18 + min(40, back / 12) || (id == "claude-code-3p" && back < 200))
                if dormant { continue }
                let scale = 60_000 + rng.next(2_400_000)
                var lines: [ModelUsageLine] = []
                var input = 0, output = 0, write = 0, read = 0
                var cost: Decimal = 0
                for (rank, name) in names.enumerated() {
                    let share = rank == 0 ? 0.62 : 0.38 / Double(max(1, names.count - 1))
                    let i = Int(Double(scale) * share * 0.35), o = Int(Double(scale) * share * 0.12)
                    let w = Int(Double(scale) * share * 0.18), r = Int(Double(scale) * share * 4)
                    let c = priced.contains(id) ? Decimal(Double(i + o + w) / 90_000) : 0
                    lines.append(ModelUsageLine(model: name, inputTokens: i, outputTokens: o, cacheCreationTokens: w,
                                                cacheReadTokens: r, totalTokens: i + o, cost: c))
                    input += i; output += o; write += w; read += r; cost += c
                }
                let spread = projects.shuffledDeterministic(&rng).prefix(1 + rng.next(3))
                let projectLines = spread.map { ProjectUsageLine(project: $0, inputTokens: input / spread.count,
                                                                  outputTokens: output / spread.count,
                                                                  cacheCreationTokens: write / spread.count,
                                                                  cacheReadTokens: read / spread.count,
                                                                  totalTokens: (input + output) / spread.count,
                                                                  cost: cost / Decimal(spread.count)) }
                year.append(DailyUsageStat(date: date, totalCost: cost, totalTokens: input + output,
                                           workingTime: 3600 * Double(1 + rng.next(5)), sessionCount: 1 + rng.next(9),
                                           inputTokens: input, outputTokens: output, cacheCreationTokens: write,
                                           cacheReadTokens: read, lines: lines, projects: projectLines,
                                           guessedModels: id == "codex" && rng.next(10) == 0 ? ["gpt-5.5-codex"] : []))
            }
            rows[id]?.year = year
            rows[id]?.days = Array(year.filter { $0.date >= calendar.date(byAdding: .day, value: -29, to: midnight)! })
            rows[id]?.today = year.last.map { Int($0.inputTokens + $0.outputTokens + $0.cacheCreationTokens) }
            // Today by the hour: busy mid-morning and mid-afternoon, nothing after 16:00.
            var hours: [HourlyUsage] = []
            for hour in 0..<24 {
                var usage = HourlyUsage(start: midnight.addingTimeInterval(Double(hour) * 3600))
                let active = (9...15).contains(hour) && !names.isEmpty
                if active {
                    for (rank, name) in names.enumerated() {
                        let tokens = (40_000 + rng.next(300_000)) / (rank + 1)
                        let priceable = priced.contains(id)
                        usage.add(model: name, input: tokens / 3, output: tokens / 10, cacheWrite: tokens - tokens / 3 - tokens / 10,
                                  cacheRead: tokens * 3, cost: priceable ? Decimal(Double(tokens) / 90_000) : nil,
                                  guessed: false)
                    }
                }
                hours.append(usage)
            }
            rows[id]?.hours = hours
        }
        // A source that is found on this Mac but reads badly, for the empty states.
        let order = ["claude", "codex", "grok", "kimi", "antigravity", "opencode-go",
                     "grok-team", "kimi-other", "minimax", "zai", "deepseek", "claude-code-3p"]
        return order.compactMap { rows[$0] }
    }

    /// A small deterministic generator, so a picture is the same every run.
    struct Rng {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(max(1, bound)))
        }
    }
}

extension Array {
    fileprivate func shuffledDeterministic(_ rng: inout SyntheticRows.Rng) -> [Element] {
        var copy = self
        for index in stride(from: copy.count - 1, to: 0, by: -1) {
            copy.swapAt(index, rng.next(index + 1))
        }
        return copy
    }
}
