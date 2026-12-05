import Foundation
import Observation
import Quotas

/// A `QuotaDataSource` holding made-up rows: for SwiftUI previews, tests and
/// screenshots of an app that embeds these views. It reads no file, no
/// credential and no network, and never refreshes.
@MainActor
@Observable
public final class SyntheticQuotaModel: QuotaDataSource {
    public var rows: [QuotaRow]
    public var lastRefresh: Date?
    public var isRefreshing = false
    public var wantsYear = true
    public var showsOther = true
    /// Plans shown beside a source's own quotas, by source id. None by default.
    public var plans: [String: QuotaPlan] = [:]

    public init(rows: [QuotaRow] = SyntheticRows.make()) {
        self.rows = rows
        lastRefresh = Date().addingTimeInterval(-120)
    }

    private static let personal = ["claude", "codex", "grok", "kimi", "antigravity", "opencode-go"]
    private static let other = ["grok-team", "kimi-other", "minimax", "zai", "deepseek"]

    public var shownPersonal: [QuotaRow] {
        rows.filter { Self.personal.contains($0.id) && $0.available }
    }
    public var otherRows: [QuotaRow] { rows.filter { Self.other.contains($0.id) } }
    public var otherTightest: UsageQuota? {
        otherRows.compactMap(\.tightest).min { $0.percentRemaining < $1.percentRemaining }
    }
    public var tightest: UsageQuota? { tightestRow?.tightest }

    public func plan(for id: String) -> QuotaPlan? { plans[id] }
    public func refresh() async {}
    public func showYear() async {}
}

/// Ring state a demo or a test can hold: which ring is hovered or open.
@MainActor
@Observable
public final class SyntheticRingState: QuotaRingState {
    public var hover: String?
    public var open: String?
    public var numbers: Bool
    public var vertical: Bool

    public init(numbers: Bool = false, vertical: Bool = true) {
        self.numbers = numbers
        self.vertical = vertical
    }
}

/// Actions that only move the state: press opens a card, close closes it.
@MainActor
public final class SyntheticRingActions: QuotaRingActions {
    let state: SyntheticRingState
    /// Called when 完整看板 is pressed.
    public var onShowFull: () -> Void = {}

    public init(state: SyntheticRingState) { self.state = state }

    public func hover(_ id: String, _ inside: Bool) {
        if inside { state.hover = id } else if state.hover == id { state.hover = nil }
    }

    public func toggle(_ id: String) { state.open = state.open == id ? nil : id }
    public func close() { state.open = nil }

    public func showFull() {
        state.open = nil
        onShowFull()
    }
}
