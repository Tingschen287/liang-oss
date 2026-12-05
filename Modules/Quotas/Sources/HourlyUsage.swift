import Foundation

/// One hour's spend: its token kinds, the increment — fresh input, output and
/// cache writes — by model (`""` when the log names none), and the cost at
/// list price, `nil` when the log can't price it.
public struct HourlyUsage: Sendable, Equatable {
    public let start: Date
    public private(set) var byModel: [String: Int] = [:]
    public private(set) var input = 0
    public private(set) var output = 0
    public private(set) var cacheWrite = 0
    public private(set) var cacheRead = 0
    public private(set) var cost: Decimal?
    /// Models priced at the price file's fallback this hour — the cost is a guess for these.
    public private(set) var guessedModels: Set<String> = []
    /// Models whose cost this hour was priced from a price file, not written by the log —
    /// an estimate, where a log's own cost is what it was charged.
    public private(set) var estimatedModels: Set<String> = []

    public init(start: Date) { self.start = start }

    /// The increment: fresh input, output and cache writes.
    public var total: Int { byModel.values.reduce(0, +) }

    /// Adds another source's same hour to this one — a summary across sources.
    public mutating func merge(_ other: HourlyUsage) {
        for (model, tokens) in other.byModel { byModel[model, default: 0] += tokens }
        input += other.input
        output += other.output
        cacheWrite += other.cacheWrite
        cacheRead += other.cacheRead
        if let cost = other.cost { self.cost = (self.cost ?? 0) + cost }
        guessedModels.formUnion(other.guessedModels)
        estimatedModels.formUnion(other.estimatedModels)
    }

    /// Adds one spend to the hour. `model` is `""` when the log names none.
    public mutating func add(model: String, input: Int, output: Int, cacheWrite: Int, cacheRead: Int,
                             cost: Decimal?, guessed: Bool = false, estimated: Bool = false) {
        byModel[model, default: 0] += input + output + cacheWrite
        self.input += input
        self.output += output
        self.cacheWrite += cacheWrite
        self.cacheRead += cacheRead
        if let cost { self.cost = (self.cost ?? 0) + cost }
        if guessed { guessedModels.insert(model) }
        if estimated { estimatedModels.insert(model) }
    }
}
