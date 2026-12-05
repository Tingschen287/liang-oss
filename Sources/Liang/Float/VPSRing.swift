import LiangUI
import SwiftUI

/// The VPS the capsule draws a ring for: the live one on a Mac with
/// `~/.liang/vps.json`, none on a colleague's, or a made-up one for an
/// offscreen picture. The ring is this app's own; LiangUI's rings stay rows
/// of quota data.
@MainActor
enum VPSRingSource {
    case automatic
    case none
    case monitor(VPSMonitor)

    var vps: VPSMonitor? {
        switch self {
        case .automatic: VPSMonitor.isConfigured ? .shared : nil
        case .none: nil
        case .monitor(let monitor): monitor
        }
    }
}

/// The VPS ring's figures and words — the share billed this cycle, how it
/// reads when there is no figure yet, and what a failure says. Pure functions,
/// so the ring, its card and the tests agree.
@MainActor
enum VPSRing {
    /// Share left this cycle, 0–100. `nil` unless the cycle's quota and the
    /// probe's percentage are both real: a missing package never makes a number.
    static func leftPercent(_ reading: VPSMonitor.Reading?) -> Double? {
        guard let reading, reading.quota > 0, reading.percent.isFinite else { return nil }
        return min(100, max(0, 100 - reading.percent))
    }

    /// Bytes left this cycle, floored at zero. `nil` when the quota is unknown.
    static func leftBytes(_ reading: VPSMonitor.Reading?) -> Double? {
        guard let reading, reading.quota > 0, reading.used.isFinite else { return nil }
        return max(0, reading.quota - reading.used)
    }

    /// The number beside the ring in numbers mode: the same share the ring draws.
    static func number(reading: VPSMonitor.Reading?, error: String?) -> String {
        if let left = leftPercent(reading) { return "\(Int(left.rounded()))%" }
        guard reading == nil else { return "—" }
        return error == nil ? "读取中" : "失败"
    }

    static func numberColor(reading: VPSMonitor.Reading?, error: String?) -> Color {
        if let left = leftPercent(reading) { return Theme.tone(left: left) }
        return reading == nil && error != nil ? Theme.bad : Theme.muted
    }

    /// The hover line under the ring, in one short sentence.
    static func hoverText(reading: VPSMonitor.Reading?, error: String?) -> String {
        guard let reading, let left = leftPercent(reading), leftBytes(reading) != nil else {
            return "VPS 流量 · " + (error ?? (reading == nil ? "正在读取…" : "套餐未知"))
        }
        let line = "VPS 流量 · 剩 \(Int(left.rounded()))% · 已用 \(VPSCard.gb(reading.used)) / "
            + "\(Int((reading.quota / 1_073_741_824).rounded())) GB · \(VPSCard.day(reading.reset)) 重置"
        guard error != nil else { return line }
        return line + " · 上次读取失败"
    }

    /// The full explanation, for a system tooltip.
    static func help(reading: VPSMonitor.Reading?, error: String?) -> String {
        let line: String
        if let reading, let left = leftPercent(reading), let leftBytes = leftBytes(reading) {
            line = "VPS 流量 · 剩 \(Int(left.rounded()))%（\(VPSCard.gb(leftBytes)) GB）· 已用 \(VPSCard.gb(reading.used)) / "
                + "\(Int((reading.quota / 1_073_741_824).rounded())) GB · \(VPSCard.day(reading.start)) → \(VPSCard.day(reading.reset))"
        } else if reading != nil {
            line = "VPS 流量 · 套餐未知"
        } else {
            line = "VPS 流量 · " + (error ?? "正在读取…")
        }
        guard let error else { return line }
        return line + "\n上次读取失败：\(error)"
    }

    static func accessibilityLabel(reading: VPSMonitor.Reading?, error: String?) -> String {
        if let reading, let left = leftPercent(reading), let leftBytes = leftBytes(reading) {
            var label = "VPS 流量，剩余 \(Int(left.rounded()))%，还剩 \(VPSCard.gb(leftBytes)) GB"
            if let error { label += "，上次读取失败：\(error)" }
            return label
        }
        return "VPS 流量，" + (reading == nil ? (error.map { "读取失败：\($0)" } ?? "正在读取") : "数值未知")
    }
}

/// The person's VPS at the end of the capsule, its ring drawing the share
/// billed this cycle and VMISS's own mark in the middle.
struct VPSRingButton: View {
    let vps: VPSMonitor
    let state: any QuotaRingState
    let actions: any QuotaRingActions

    var body: some View {
        let vertical = state.vertical
        let slot = QuotaRingMetrics.slot(numbers: state.numbers, vertical: vertical)
        let left = VPSRing.leftPercent(vps.reading)
        let stale = vps.reading != nil && vps.error != nil
        Button {
            actions.toggle("vps")
        } label: {
            HStack(spacing: 8) {
                QuotaRing(id: "vps", left: left, available: left != nil, size: 32, stale: stale)
                if state.numbers {
                    Text(VPSRing.number(reading: vps.reading, error: vps.error))
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(VPSRing.numberColor(reading: vps.reading, error: vps.error))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .opacity(stale ? 0.6 : 1)
                }
            }
            .padding(.horizontal, state.numbers ? 8 : 0)
            .frame(width: vertical ? nil : slot, height: vertical ? slot : nil)
            .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
            .background(RoundedRectangle(cornerRadius: 14)
                .fill(state.open == "vps" || state.hover == "vps" ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { actions.hover("vps", $0) }
        .help(VPSRing.help(reading: vps.reading, error: vps.error))
        .accessibilityLabel(VPSRing.accessibilityLabel(reading: vps.reading, error: vps.error))
    }
}

/// A hovered VPS ring on one line, like the other rings' hover capsule.
struct VPSHoverLine: View {
    let vps: VPSMonitor

    var body: some View {
        HStack(spacing: 6) {
            Text("VPS 流量").font(.system(size: 12, weight: .semibold))
            if vps.reading != nil, vps.error != nil {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 10)).foregroundStyle(Theme.warn)
            }
            Text(VPSRing.hoverText(reading: vps.reading, error: vps.error)
                .replacingOccurrences(of: "VPS 流量 · ", with: ""))
                .font(.system(size: 12)).foregroundStyle(Theme.muted).monospacedDigit()
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 560)
        .frame(height: 30)
        .background(Capsule().fill(Theme.bg))
        .overlay(Capsule().strokeBorder(Theme.border))
        .help(VPSRing.help(reading: vps.reading, error: vps.error))
    }
}
