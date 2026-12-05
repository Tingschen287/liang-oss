import Foundation
import Quotas
import Testing
@testable import LiangUI

/// A ring's tooltip says what the capsule says, as plain text.
struct HoverTextTests {
    private func row(_ id: String, _ quotas: [UsageQuota], at: Date = Date()) -> QuotaRow {
        var row = QuotaRow(id: id)
        row.available = true
        row.snapshot = UsageSnapshot(providerId: id, quotas: quotas, capturedAt: at)
        return row
    }

    @Test func aRingSaysEachWindowLeftOnOneLine() {
        let claude = row("claude", [
            UsageQuota(percentRemaining: 12.6, quotaType: .weekly, providerId: "claude"),
            UsageQuota(percentRemaining: 93.2, quotaType: .session, providerId: "claude"),
            UsageQuota(percentRemaining: 95, quotaType: .modelSpecific("fable"), providerId: "claude"),
        ])
        #expect(QuotaText.hoverText(row: claude, plan: nil) == "Claude · 5 小时 93% · 本周 13% · fable 95%")
    }

    @Test func aRingThatSpendsAPlanSaysThePlan() {
        let plan = QuotaPlan(title: "团队周限额", quota: UsageQuota(percentRemaining: 86, quotaType: .weekly, providerId: "team-plan"),
                             unknown: "套餐未知", hover: "团队周限额 86%", spent: nil, isStale: false, capturedAt: Date(), staleness: nil)
        #expect(QuotaText.hoverText(row: row("opencode-go", []), plan: plan) == "OpenCode · 团队周限额 86%")
    }

    @Test func aRingWithoutQuotasSaysWhy() {
        var missing = QuotaRow(id: "kimi")
        missing.available = false
        #expect(QuotaText.hoverText(row: missing, plan: nil) == "Kimi · 本机未配置")
    }

    @Test func oldFiguresSayWhenOnASecondLine() {
        let old = row("grok", [UsageQuota(percentRemaining: 40, quotaType: .session, providerId: "grok")],
                      at: Date().addingTimeInterval(-8 * 3600))
        let lines = QuotaText.hoverText(row: old, plan: nil).components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines[0] == "Grok · 5 小时 40%")
        #expect(lines[1].hasPrefix("数据过时"))
    }

    @MainActor
    @Test func theOtherRingNamesEachPlan() {
        let text = QuotaText.otherHoverText(SyntheticQuotaModel())
        #expect(text.hasPrefix("其他 · "))
        #expect(!text.contains("\n"))
    }
}
