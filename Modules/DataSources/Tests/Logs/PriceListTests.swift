import Foundation
import Testing
@testable import DataSources

/// A price file is data: a model is priced by the first rule that knows it,
/// and money stays exact.
@Suite
struct PriceListTests {
    static let file = """
    {
      "per": 1000000,
      "models": [
        { "id": "m-large-2", "input": "5", "output": "25", "cacheWrite": "6.25", "cacheWrite1h": "10", "cacheRead": "0.50" },
        { "id": "m-medium-2", "input": "3", "output": "15", "cacheWrite": "3.75", "cacheRead": "0.30" },
        { "id": "m-small-1", "input": "1", "output": "5", "cacheWrite": "1.25", "cacheRead": "0.10" }
      ],
      "families": [ { "contains": "large", "as": "m-large-2" }, { "contains": "small", "as": "m-small-1" } ],
      "free": [ "llama", "qwen" ],
      "otherwise": { "input": "3", "output": "15", "cacheWrite": "3.75", "cacheRead": "0.30" }
    }
    """

    private let prices = PriceList.load("prices.json", from: { _ in PriceListTests.file })!

    /// 1M in, 100K out, 1M cache write, 1M cache read.
    private func record(_ model: String) -> LogRecord {
        LogRecord(at: Date(), model: model, input: 1_000_000, output: 100_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)
    }

    @Test func `should price a model listed by its exact name at its own price`() {
        let price = prices.price(for: "m-medium-2")
        #expect([price.input, price.output, price.cacheWrite, price.cacheRead] == [3, 15, Decimal(string: "3.75")!, Decimal(string: "0.30")!])
    }

    @Test func `should price a dated model like the listed model its name starts with`() {
        #expect(prices.price(for: "m-medium-2-20260101").input == 3)
    }

    @Test func `should price an unlisted model by the family its name belongs to`() {
        #expect(prices.price(for: "m-large-99-20260101").input == 5)
    }

    @Test func `should price an unknown model at the fallback price, never at nothing`() {
        #expect(prices.price(for: "acme-unknown").input == 3)
    }

    @Test func `should cost and save nothing for a free model, whatever its size tag`() {
        #expect(prices.cost(of: record("qwen3-coder:30b")) == 0)
        #expect(prices.savings(of: record("llama-3.3-70b")) == 0)
    }

    @Test func `should cost nothing for an unlisted model served on this Mac`() {
        #expect(prices.cost(of: record("acme-internal-7b"), servedLocally: true) == 0)
    }

    @Test func `should keep a listed model's price and savings when served on this Mac`() {
        #expect(prices.cost(of: record("m-medium-2"), servedLocally: true) == Decimal(string: "8.55"))
        #expect(prices.savings(of: record("m-medium-2"), servedLocally: true) == Decimal(string: "2.7"))
    }

    @Test func `should cost every kind of token at its own price, exactly`() {
        let plain = LogRecord(at: Date(), model: "m-medium-2", input: 1_000_000, output: 100_000)
        let cached = LogRecord(at: Date(), model: "m-medium-2", cacheWrite: 1_000_000, cacheRead: 1_000_000)
        #expect(prices.cost(of: plain) == Decimal(string: "4.5"))
        #expect(prices.cost(of: cached) == Decimal(string: "4.05"))
    }

    @Test func `should save what cache reads would have cost as input, less what they cost`() {
        let reads = LogRecord(at: Date(), model: "m-large-2", cacheRead: 2_000_000)
        #expect(prices.savings(of: reads) == 9)
        #expect(prices.savings(of: LogRecord(at: Date(), model: "m-large-2", input: 1_000_000)) == 0)
    }

    @Test func `should price hour-long cache writes at the hour price and the rest at the five-minute price`() {
        let writes = LogRecord(at: Date(), model: "m-large-2", cacheWrite: 1_000_000, cacheWrite1h: 600_000)
        // 0.4M × $6.25 + 0.6M × $10.
        #expect(prices.cost(of: writes) == Decimal(string: "8.5"))
    }

    @Test func `should price every cache write at the five-minute price when the model has no hour price`() {
        let writes = LogRecord(at: Date(), model: "m-medium-2", cacheWrite: 1_000_000, cacheWrite1h: 600_000)
        #expect(prices.cost(of: writes) == Decimal(string: "3.75"))
    }

    @Test func `should price a prefixed name as the bare model after its slash`() {
        // `kimi-code/k3`, `vendor/m-medium-2`: the route prefix is not part of the price.
        #expect(prices.price(for: "vendor/m-medium-2").input == 3)
        #expect(prices.cost(of: LogRecord(at: Date(), model: "vendor/m-medium-2", input: 1_000_000)) == 3)
        #expect(prices.guesses(LogRecord(at: Date(), model: "vendor/m-medium-2", input: 1)) == false)
    }

    @Test func `should still price an unknown prefixed name at the fallback, and never as free`() {
        #expect(prices.price(for: "vendor/acme-unknown").input == 3)
        #expect(prices.guesses(LogRecord(at: Date(), model: "vendor/acme-unknown", input: 1)) == true)
    }

    @Test func `should price gpt-6-luna in the shipped codex price file at its Artificial Analysis rate`() throws {
        // #filePath: .../Modules/DataSources/Tests/Logs/PriceListTests.swift; the file lives in Modules/Providers.
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Providers/Resources/Providers/codex-prices.json")
        let text = try String(contentsOf: url, encoding: .utf8)
        let loaded = PriceList.load("codex-prices.json", from: { _ in text })
        let codex = try #require(loaded)
        let record = LogRecord(at: Date(), model: "gpt-6-luna", input: 1_000_000, output: 1_000_000)
        #expect(codex.guesses(record) == false)
        // $0.10 in + $0.50 out per million.
        #expect(codex.cost(of: record) == Decimal(string: "0.6"))
    }

    /// A price file shipped in Modules/Providers, read from the source tree.
    private func shipped(_ name: String) throws -> PriceList {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Providers/Resources/Providers/\(name)")
        let text = try String(contentsOf: url, encoding: .utf8)
        let loaded = PriceList.load(name, from: { _ in text })
        return try #require(loaded)
    }

    @Test func `should price OpenCode's GLM-5.3 and DeepSeek V4.1 Flash from their Artificial Analysis rates`() throws {
        let opencode = try shipped("opencode-prices.json")
        let glm = LogRecord(at: Date(), model: "glm-5.3", input: 1_000_000, output: 1_000_000)
        #expect(opencode.cost(of: glm) == Decimal(string: "5.8"))
        #expect(opencode.guesses(glm) == false)
        // The free route's name starts with the paid model's; it is priced as that model.
        let free = LogRecord(at: Date(), model: "deepseek-v4.1-flash-free", input: 1_000_000, output: 1_000_000)
        #expect(opencode.cost(of: free) == Decimal(string: "1.5"))
        // A model the file doesn't list is a guess at the default price.
        #expect(opencode.guesses(LogRecord(at: Date(), model: "acme-unlisted", input: 1)) == true)
    }

    @Test func `should keep a free route free when its name carries a priced model, as before the prefix rule`() throws {
        // The shipped Claude file: `ollama/` is a free route, so the name costs nothing,
        // even though the bare name is a listed Claude model.
        let claude = try shipped("claude-prices.json")
        let routed = LogRecord(at: Date(), model: "ollama/claude-sonnet-5-5", input: 1_000_000)
        #expect(claude.cost(of: routed) == 0)
        #expect(claude.guesses(routed) == false)
        // The bare name is still priced at its own rate.
        #expect(claude.cost(of: LogRecord(at: Date(), model: "claude-sonnet-5-5", input: 1_000_000)) == 2)
    }

    @Test func `should price a routed name a free route does not claim at the bare model's rate`() throws {
        // Shipped third-party file: `kimi-code/k3` is the bare `k3` family, not a free route.
        let thirdparty = try shipped("thirdparty-prices.json")
        #expect(thirdparty.cost(of: LogRecord(at: Date(), model: "kimi-code/k3", input: 1_000_000)) == 3)
        #expect(thirdparty.cost(of: LogRecord(at: Date(), model: "kimi-code/k3.1-pro", input: 1_000_000)) == 2)
    }

    @Test func `should keep a free route free ahead of prefix stripping in the fixture too`() {
        // `llama` is a free family in the fixture; the route prefix doesn't make `m-medium-2` the one that costs.
        #expect(prices.cost(of: LogRecord(at: Date(), model: "ollama/llama-3.3-70b", input: 1_000_000)) == 0)
        #expect(prices.cost(of: LogRecord(at: Date(), model: "vendor/m-medium-2", input: 1_000_000)) == 3)
    }

    @Test func `should price every Antigravity record as an unnamed estimate at Gemini 3.8 Flash`() throws {
        let agy = try shipped("agy-prices.json")
        let record = LogRecord(at: Date(), input: 1_000_000, output: 1_000_000)
        #expect(agy.cost(of: record) == Decimal(string: "4.5"))
        #expect(agy.guesses(record) == true)
    }

    @Test func `should price an unnamed record at the fallback and never as the first listed model`() {
        #expect(prices.price(for: "").input == 3)
        #expect(prices.guesses(LogRecord(at: Date(), input: 1)) == true)
    }

    @Test func `should mark only the models priced from the price file as estimated, never the log's own cost`() {
        let day = Calendar.current.startOfDay(for: Date())
        let records = [
            LogRecord(at: day, model: "m-medium-2", input: 1_000_000),
            LogRecord(at: day, model: "grok-own", input: 1_000_000, cost: 2),
        ]
        let stat = DayAggregator.stat(records, on: day, sessionGap: nil, prices: prices, servedLocally: false)
        #expect(stat.estimatedModels == ["m-medium-2"])
        #expect(stat.totalCost == Decimal(5), "cost was \(stat.totalCost) for \(stat.lines.map { "\($0.model)=\($0.spend.cost)" })")
        // A log's own zero cost is priced from the list, so it is an estimate too.
        let free = DayAggregator.stat([LogRecord(at: day, model: "m-medium-2", input: 1_000_000, cost: 0)],
                                      on: day, sessionGap: nil, prices: prices, servedLocally: false)
        #expect(free.estimatedModels == ["m-medium-2"])
    }

    @Test func `should count a zero or missing log cost as no cost, so the price list prices it`() {
        #expect(LogRecord(at: Date(), model: "m-medium-2", input: 1, cost: 0).declaredCost == nil)
        #expect(LogRecord(at: Date(), model: "m-medium-2", input: 1).declaredCost == nil)
        #expect(LogRecord(at: Date(), model: "m-medium-2", input: 1, cost: Decimal(string: "0.02")).declaredCost == Decimal(string: "0.02"))
    }

    @Test func `should have no price list when its file is missing or broken`() {
        #expect(PriceList.load("prices.json", from: { _ in nil }) == nil)
        #expect(PriceList.load("prices.json", from: { _ in "{" }) == nil)
    }
}
