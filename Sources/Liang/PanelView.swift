import AppKit
import LiangUI
import Quotas
import SwiftUI

/// The menu bar panel, a summary of every source over one span — today from
/// midnight, the last week, or everything kept — then the machine. Today's
/// figure is the menu bar's; each source's quotas are the floating capsule's.
struct PanelView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("panelSpan") private var span = AppModel.Span.day

    var body: some View {
        VStack(spacing: 0) {
            header
            SpanTabs(span: $span).padding(.horizontal, 20)
            Group {
                if let summary = model.summary(span) {
                    VStack(alignment: .leading, spacing: 18) {
                        DayStats(totals: summary.totals, title: summary.title,
                                 costNote: "有标价的来源（Claude、Codex）按 API 标价估算，并非实际扣费", large: true)
                        SourceBars(columns: summary.columns, first: summary.first, last: summary.last)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 20)
            .task(id: span) { if span == .total { await model.showYear() } }
            Spacer(minLength: 0)
            footer
        }
        .frame(width: 420)
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
    }

    private var header: some View {
        HStack(spacing: 10) {
            LiangMark(left: model.tightest?.percentRemaining).frame(width: 28 * LiangMark.aspect, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Liang").font(.system(size: 12, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    HStack(spacing: 3) {
                        if model.anyShownStale {
                            Image(systemName: "clock.badge.exclamationmark")
                                .font(.system(size: 10)).foregroundStyle(Theme.warn)
                        }
                        Text(model.isRefreshing ? "刷新中…" : "数据 " + Format.ago(model.lastRefresh, now: context.date))
                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                    .help(model.shownStaleHelp ?? "")
                }
            }
            Spacer()
            IconButton(symbol: "calendar", label: "完整看板") {
                openWindow(id: "full")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            IconButton(symbol: "arrow.clockwise", label: "刷新") { Task { await model.refresh() } }
            SettingsMenu {
                Toggle("显示悬浮窗", isOn: Bindable(FloatController.shared.state).visible)
                Toggle("开机启动", isOn: Binding(get: { LoginItem.enabled }, set: { LoginItem.set($0) }))
                Divider()
                Button("退出 Liang") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
    }

    private var footer: some View {
        VStack(spacing: 14) {
            PerfRow(system: SystemMonitor.shared)
            // The VPS is this Mac's own; elsewhere the row isn't there.
            if VPSMonitor.isConfigured {
                HStack(spacing: 8) {
                    VPSLine(vps: VPSMonitor.shared)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 16)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// 今天 · 周 · 累计.
private struct SpanTabs: View {
    @Binding var span: AppModel.Span
    @State private var hovered: AppModel.Span?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppModel.Span.allCases, id: \.self) { item in
                let chosen = span == item, lit = hovered == item
                Button { span = item } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: chosen ? .semibold : .regular))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(chosen ? Theme.bg : lit ? Theme.track : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(chosen || lit ? Theme.text : Theme.muted)
                .onHover { inside in
                    if inside { hovered = item } else if hovered == item { hovered = nil }
                }
                .animation(.easeOut(duration: 0.12), value: lit)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
    }
}

/// One bar per hour, day or month, each source in its original color, with
/// the colors named below and each bar's sources above it on hover.
private struct SourceBars: View {
    let columns: [AppModel.Column]
    let first: String
    let last: String
    @State private var hovered: Int?

    private static let height: CGFloat = 96

    /// Every source in the span, the largest first.
    static func order(_ columns: [AppModel.Column]) -> [(id: String, tokens: Int)] {
        var sums: [String: Int] = [:]
        for column in columns { for part in column.parts { sums[part.id, default: 0] += part.tokens } }
        return sums.filter { $0.value > 0 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { (id: $0.key, tokens: $0.value) }
    }

    var body: some View {
        let peak = max(1, columns.map(\.total).max() ?? 1)
        let order = Self.order(columns)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let width = geo.size.width / CGFloat(max(1, columns.count))
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                        VStack(spacing: 1) {
                            ForEach(Array(column.parts.enumerated()), id: \.offset) { _, part in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Theme.source(part.id).color)
                                    .frame(height: max(1.5, (Self.height - 2) * CGFloat(part.tokens) / CGFloat(peak)))
                            }
                        }
                        // A few wide columns stay bars, not blocks.
                        .frame(maxWidth: columns.count < 12 ? 28 : .infinity, maxHeight: .infinity, alignment: .bottom)
                        .frame(maxWidth: .infinity)
                        .opacity(hovered == nil || hovered == index ? 1 : 0.45)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hovered = min(columns.count - 1, max(0, Int(point.x / width)))
                    case .ended: hovered = nil
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let index = hovered, index < columns.count {
                        ColumnTip(column: columns[index])
                            .offset(x: min(max(0, (CGFloat(index) + 0.5) * width - 88), geo.size.width - 176),
                                    y: -(Self.height + 6))
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: Self.height)
            .zIndex(1)
            HStack {
                Text(first)
                Spacer()
                Text(last)
            }
            .font(.system(size: 11)).foregroundStyle(Theme.muted)
            Legend(order: order).padding(.top, 6)
        }
    }
}

/// Each source in the span, its color, its mark and its share, the largest first.
private struct Legend: View {
    let order: [(id: String, tokens: Int)]

    var body: some View {
        let total = max(1, order.reduce(0) { $0 + $1.tokens })
        return Flow(spacing: 16, lineSpacing: 8) {
            ForEach(Array(order.enumerated()), id: \.element.id) { _, entry in
                let (id, tokens) = entry
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2.5).fill(Theme.source(id).color).frame(width: 10, height: 10)
                    SourceLogo(id: id, size: 12)
                    Text(Theme.source(id).name).lineLimit(1)
                    Text(String(format: "%.0f%%", Double(tokens) / Double(total) * 100)).foregroundStyle(Theme.muted)
                }
                .help("\(Theme.source(id).name) · \(Format.tokens(tokens))")
            }
        }
        .font(.system(size: 12)).monospacedDigit()
    }
}

/// Views left to right, wrapping to a new line when the width runs out.
private struct Flow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let places = place(subviews, width: width)
        let bottom = places.map(\.maxY).max() ?? 0
        return CGSize(width: proposal.width ?? (places.map(\.maxX).max() ?? 0), height: bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in place(subviews, width: bounds.width).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// One bar's sources, above it.
private struct ColumnTip: View {
    let column: AppModel.Column

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(column.label).foregroundStyle(Theme.muted)
            Text("\(Format.tokens(column.total)) tokens").font(.system(size: 13, weight: .semibold))
            ForEach(column.parts.sorted { $0.tokens > $1.tokens }, id: \.id) { part in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.source(part.id).color).frame(width: 8, height: 8)
                    Text(Theme.source(part.id).name).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Format.tokens(part.tokens))
                }
            }
        }
        .font(.system(size: 11)).monospacedDigit()
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(width: 176, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
    }
}

/// This Mac in four figures.
private struct PerfRow: View {
    let system: SystemMonitor

    var body: some View {
        let r = system.reading
        let gb = 1_073_741_824.0
        HStack(spacing: 8) {
            PerfCell(label: "CPU", value: r.map { cpu in
                String(format: "%.0f%%", cpu.cpu) + (cpu.cpuTemperature.map { String(format: " · %.0f℃", $0) } ?? "")
            } ?? "—")
            PerfCell(label: "内存", value: r.map { String(format: "%.1f/%.0f GB", $0.memoryUsed / gb, $0.memoryTotal / gb) } ?? "—",
                     tone: r.map { $0.pressure >= 4 ? Theme.bad : ($0.pressure >= 2 ? Theme.warn : nil) } ?? nil)
            PerfCell(label: "磁盘 读/写", value: r.map { String(format: "%.1f/%.1f MB/s", $0.diskRead / 1e6, $0.diskWrite / 1e6) } ?? "—")
            PerfCell(label: "GPU", value: r.map { gpu in
                [gpu.gpuTemperature.map { String(format: "%.0f℃", $0) }, gpu.gpuMemory.map { String(format: "%.1f GB", $0 / gb) }]
                    .compactMap { $0 }.joined(separator: " · ")
            }.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
        }
    }
}

/// The VPS's traffic this cycle, or why it can't be read.
private struct VPSLine: View {
    let vps: VPSMonitor

    var body: some View {
        let gb = 1_073_741_824.0
        Group {
            if let r = vps.reading {
                Text(String(format: "VPS %.0f/%.0f GB", r.used / gb, r.quota / gb))
                    .foregroundStyle(Theme.tone(used: r.percent))
                + Text(" · \(String(r.reset.suffix(5))) 重置").foregroundStyle(Theme.muted)
            } else {
                Text("VPS " + (vps.error ?? "读取中…")).foregroundStyle(Theme.muted)
            }
        }
        .font(.system(size: 12)).monospacedDigit().lineLimit(1)
        .help(vps.error ?? "流量按网卡进出计，和服务商账单同口径")
    }
}

private struct PerfCell: View {
    let label: String
    let value: String
    var tone: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 13.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(tone ?? Theme.text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 30, height: 30)
        }
        .buttonStyle(QuietStyle(boxed: true))
        .accessibilityLabel(label)
    }
}

