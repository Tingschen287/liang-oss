import LiangUI
import SwiftUI

/// A card the full window holds under its rankings. The built-in ones are
/// here; a user's own would join `all` the same way. A slot shows only when
/// it has something to show on this Mac.
struct DashboardSlot: Identifiable {
    let id: String
    let isAvailable: @MainActor () -> Bool
    let content: @MainActor () -> AnyView

    @MainActor static var all: [DashboardSlot] { [vps].filter { $0.isAvailable() } }

    static let vps = DashboardSlot(id: "vps", isAvailable: { VPSMonitor.isConfigured },
                                   content: { AnyView(VPSCard(vps: .shared)) })
}

/// The VPS's billing cycle: what is used of the quota, one bar a day split
/// by account, and how long the quota lasts at this pace.
///
/// Two measures, never added: a bar's height is the NIC's bytes (what the
/// provider bills); its split is each account's share of that day as 3x-ui
/// counts it, which runs about half the NIC's, a byte counted coming in and
/// going out. A day before the per-account record began stays one grey bar.
struct VPSCard: View {
    /// Under the board's rankings, or the floating detail a ring opens.
    enum Style { case slot, detail }

    let vps: VPSMonitor
    var style: Style = .slot
    /// On the floating card, the screen's height leaves its top and footer in view.
    var maxHeight: CGFloat? = nil
    /// The floating card's close and 完整看板 buttons.
    var actions: (any QuotaRingActions)? = nil
    /// The day a click fixed, for reading a long account list in the narrow
    /// card. The floating panel keeps it, so it survives a re-render and can
    /// be cleared when the card closes; the board passes nothing.
    var pinned: String? = nil
    var onPin: ((String?) -> Void)? = nil
    /// The day under the pointer, by its date. A stored index would point at
    /// another day — or past the end — as soon as the billing period moved.
    @State private var hoveredDate: String?
    @State private var width: CGFloat = 0
    /// A hover bubble with more accounts than this does not fit its card.
    private static let bubbleRows = 8

    private var pinnedDate: String? { pinned }
    private func setPinned(_ date: String?) { onPin?(date) }

    /// Original account colors, largest user first.
    private static let palette: [Color] = [0xC96A4A, 0x8A9A7B, 0xC9A227, 0xA1808F, 0x6F9F95, 0xB08968].map(Color.init(hex:))
    static let chartTrack = Theme.Swatch(light: 0xE7E3DA, dark: 0x37332D).color
    static let chartUnknown = Theme.Swatch(light: 0x6B6A64, dark: 0xA3A097).color
    private static let chart: CGFloat = 96

    @ViewBuilder var body: some View {
        switch style {
        case .slot: slot
        case .detail: detail
        }
    }

    /// The card under the board's rankings: the same parts as the floating one,
    /// without the close button or the width of a source's card.
    private var slot: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reading = vps.reading {
                let cycle = Cycle(reading: reading, ledger: vps.ledger)
                let _ = debugHover(cycle)
                head(reading)
                bars(cycle)
                legend(cycle)
                foot(reading)
            } else {
                notReading
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
    }

    /// The ring's card, as wide as a source's: what is left first, then the
    /// cycle's days. The middle scrolls only when the screen is too short.
    private var detail: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SourceLogo(id: "vps", size: 20)
                Text("VPS 流量").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 8)
                if let actions {
                    Button(action: actions.close) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(QuietStyle(radius: 7))
                    .accessibilityLabel("关闭")
                }
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.top, 14).padding(.bottom, 8)
            if let reading = vps.reading {
                let cycle = Cycle(reading: reading, ledger: vps.ledger)
                let _ = debugHover(cycle)
                let content = VStack(alignment: .leading, spacing: 10) {
                    remaining(reading)
                    Divider().overlay(Theme.border)
                    bars(cycle)
                    legend(cycle)
                    foot(reading)
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
            } else {
                Text(vps.error.map { "读不到：" + $0 } ?? "正在读取…")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 12)
            }
            HStack {
                Spacer()
                if let actions {
                    Button("完整看板", action: actions.showFull)
                        .buttonStyle(PillStyle(filled: true))
                }
            }
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
        }
        .frame(width: 340)
        .frame(maxHeight: maxHeight)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border))
    }

    private var notReading: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack").foregroundStyle(Theme.muted)
                Text("VPS 流量").font(.system(size: 13.5, weight: .semibold))
                Spacer()
            }
            Text(vps.error.map { "读不到：" + $0 } ?? "正在读取…").font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
    }

    /// What is left this cycle first: the bytes, then what is used and when it resets.
    private func remaining(_ reading: VPSMonitor.Reading) -> some View {
        let left = VPSRing.leftPercent(reading)
        let leftBytes = VPSRing.leftBytes(reading)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(leftBytes.map { "剩 \(Self.gb($0)) GB" } ?? "剩 —")
                    .font(.system(size: 22, weight: .semibold)).monospacedDigit()
                Text(leftBytes == nil
                     ? "套餐未知，无法计算剩余"
                     : "已用 \(Self.gb(reading.used)) / \(Int((reading.quota / 1_073_741_824).rounded())) GB · \(Self.day(reading.reset)) 重置")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).monospacedDigit()
                if let error = vps.error {
                    Text("上次读取失败：\(error)").font(.system(size: 11)).foregroundStyle(Theme.warn)
                }
            }
            Spacer(minLength: 8)
            VStack(spacing: 3) {
                ZStack {
                    Circle().stroke(Theme.track, lineWidth: 4)
                    if let left, left > 0 {
                        Circle().trim(from: 0, to: max(0.02, min(1, left / 100)))
                            .stroke(Theme.tone(left: left), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
                .frame(width: 40, height: 40)
                Text(left.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(left.map { Theme.tone(left: $0) } ?? Theme.muted)
                    .monospacedDigit()
            }
        }
    }

    private func head(_ reading: VPSMonitor.Reading) -> some View {
        let left = max(0, 100 - reading.percent)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "server.rack").font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("VPS 流量").font(.system(size: 13.5, weight: .semibold))
                Text(cycleLine(reading)).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(Self.gb(reading.used)).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                    Text("/ \(Int((reading.quota / 1_073_741_824).rounded())) GB").font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                Text("剩 \(Int(left.rounded()))%").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tone(left: left))
            }
            ZStack {
                Circle().stroke(Theme.track, lineWidth: 4)
                Circle().trim(from: 0, to: max(0.02, min(1, left / 100)))
                    .stroke(Theme.tone(left: left), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 34, height: 34)
        }
    }

    private func cycleLine(_ reading: VPSMonitor.Reading) -> String {
        var parts = [Self.day(reading.start) + " → " + Self.day(reading.reset), "第 \(reading.daysIn) 天"]
        if let reset = Self.date(reading.reset) {
            let days = max(0, FullText.calendar.dateComponents([.day], from: FullText.calendar.startOfDay(for: Date()), to: reset).day ?? 0)
            parts.append("\(days) 天后重置")
        }
        return parts.joined(separator: " · ")
    }

    /// `LIANG_HOVER=vps:<days back>` starts with that day hovered, for a picture.
    private func debugHover(_ cycle: Cycle) -> Bool {
        guard hoveredDate == nil, let back = Debug.hover("vps"),
              let today = cycle.dates.firstIndex(of: cycle.today) else { return false }
        let index = today - back
        guard cycle.dates.indices.contains(index) else { return false }
        DispatchQueue.main.async { hoveredDate = cycle.dates[index] }
        return true
    }

    /// The index of `date` in this cycle, or nil when the cycle no longer has
    /// it (the period moved) or it would be a future day. Matching the date
    /// keeps a 31-day cycle's last day from pointing into a 30-day one, and
    /// catches an index that is still valid but now names another date.
    static func dayIndex(_ date: String?, in cycle: Cycle) -> Int? {
        guard let date, let index = cycle.dates.firstIndex(of: date), cycle.dates[index] <= cycle.today else { return nil }
        return index
    }

    /// The accounts that used traffic on `date`, heaviest first.
    private func people(_ date: String, _ cycle: Cycle) -> [(key: String, value: VPSLedger.Bytes)] {
        cycle.ledger.day(date).filter { $0.value.total > 0 }.sorted { $0.value.total > $1.value.total }
    }

    private func bars(_ cycle: Cycle) -> some View {
        let count = max(1, cycle.dates.count)
        let pitch = width / CGFloat(count)
        let bar = max(2, pitch * 0.68)
        let top = max(1, cycle.dates.map { cycle.billing[$0] ?? 0 }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    for (index, date) in cycle.dates.enumerated() {
                        let x = CGFloat(index) * pitch + (pitch - bar) / 2
                        guard let billing = cycle.billing[date], billing > 0 else {
                            if date <= cycle.today {
                                context.fill(Path(CGRect(x: x, y: size.height - 1, width: bar, height: 1)), with: .color(Self.chartTrack))
                            }
                            continue
                        }
                        let height = max(2, size.height * billing / top)
                        var y = size.height
                        let split = cycle.split(date)
                        if split.isEmpty {
                            context.fill(Path(roundedRect: CGRect(x: x, y: y - height, width: bar, height: height), cornerRadius: 2),
                                         with: .color(Self.chartUnknown.opacity(hoveredDate == date ? 0.55 : 0.35)))
                            continue
                        }
                        for (name, share) in split {
                            let part = height * share
                            context.fill(Path(CGRect(x: x, y: y - part, width: bar, height: part)),
                                         with: .color(color(name, cycle).opacity(hoveredDate == date ? 1 : 0.85)))
                            y -= part
                        }
                    }
                }
                // A click fixes the hovered day: the narrow card can then
                // show and scroll every account of that day, which a hover
                // bubble cannot. This button covers the chart for the press.
                Button {
                    guard style == .detail else { return }
                    // The day under the pointer; a press without one takes today.
                    let date = Self.dayIndex(hoveredDate, in: cycle).map { cycle.dates[$0] } ?? cycle.today
                    setPinned(pinnedDate == date ? nil : date)
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(style != .detail)
                .accessibilityLabel("固定这一天的账号明细")
            }
            .frame(height: Self.chart)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let index = Int(point.x / max(1, pitch))
                    hoveredDate = index >= 0 && index < cycle.dates.count && cycle.dates[index] <= cycle.today
                        ? cycle.dates[index] : nil
                case .ended:
                    hoveredDate = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if Self.dayIndex(pinnedDate, in: cycle) == nil,
                   let index = Self.dayIndex(hoveredDate, in: cycle) {
                    let x = CGFloat(index) * pitch + pitch / 2, right = x < width / 2
                    Color.clear.frame(width: 1, height: 1)
                        .overlay(alignment: right ? .topLeading : .topTrailing) {
                            dayBubble(cycle.dates[index], cycle).fixedSize()
                        }
                        .offset(x: right ? x + bar / 2 + 6 : x - bar / 2 - 6)
                        .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            // The bubble hangs over the day labels below; it must stay on top of them.
            .zIndex(1)
            HStack(spacing: 0) {
                ForEach(Array(cycle.dates.enumerated()), id: \.offset) { index, date in
                    Text(label(date, index: index, cycle: cycle))
                        .font(.system(size: 9.5)).foregroundStyle(date == cycle.today ? Theme.text : Theme.muted)
                        .fixedSize()
                        .frame(width: pitch)
                }
            }
            .frame(height: 12)
            if style == .detail, let index = Self.dayIndex(pinnedDate, in: cycle) {
                pinnedDay(cycle.dates[index], cycle)
            }
        }
        .zIndex(1)
        .onChange(of: cycle.dates) { _, dates in
            if let date = hoveredDate, !dates.contains(date) { hoveredDate = nil }
            if let date = pinnedDate, !dates.contains(date) { setPinned(nil) }
        }
        .accessibilityLabel("本周期每天的流量")
    }

    private func label(_ date: String, index: Int, cycle: Cycle) -> String {
        let day = Int(date.suffix(2)) ?? 0
        if index == 0 || day == 1 { return Self.day(date) }
        if date == cycle.today || index == cycle.dates.count - 1 { return "\(day)" }
        return day % 5 == 0 && abs(index - (cycle.dates.firstIndex(of: cycle.today) ?? -9)) > 1 ? "\(day)" : ""
    }

    private func dayBubble(_ date: String, _ cycle: Cycle) -> some View {
        let billing = cycle.billing[date] ?? 0
        let people = people(date, cycle)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(Self.weekday(date)).font(.system(size: 12, weight: .semibold))
                Text(Self.gb(billing) + " GB").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            if style == .detail, people.count > Self.bubbleRows {
                Text("账号较多，点击柱子查看全部 \(people.count) 个")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
            if let since = cycle.ledger.started(on: date) {
                Text("按账号从 \(Self.time(since)) 起记，下面只是这之后的部分").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            if people.isEmpty {
                Text("这天还没有按账号记").font(.system(size: 11)).foregroundStyle(Theme.muted)
            } else {
                ForEach(people, id: \.key) { name, bytes in
                    HStack(spacing: 6) {
                        Circle().fill(color(name, cycle)).frame(width: 7, height: 7)
                        Text(name).font(.system(size: 11))
                        Spacer(minLength: 8)
                        Text("↑ \(Self.gb(bytes.up))  ↓ \(Self.gb(bytes.down))").font(.system(size: 11)).foregroundStyle(Theme.muted).monospacedDigit()
                    }
                }
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    /// A clicked day's accounts, in the card itself: every account is reachable
    /// by scrolling, and the pointer never has to leave the card to keep it.
    private func pinnedDay(_ date: String, _ cycle: Cycle) -> some View {
        let billing = cycle.billing[date] ?? 0
        let people = people(date, cycle)
        let listHeight = min(CGFloat(people.count) * 17 + 2, 168)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(Self.weekday(date)).font(.system(size: 12, weight: .semibold))
                Text(Self.gb(billing) + " GB").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                Spacer(minLength: 8)
                Button { setPinned(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 18, height: 18)
                }
                .buttonStyle(QuietStyle(radius: 5))
                .accessibilityLabel("关闭当天明细")
            }
            if let since = cycle.ledger.started(on: date) {
                Text("按账号从 \(Self.time(since)) 起记，下面只是这之后的部分").font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
            if people.isEmpty {
                Text("这天还没有按账号记").font(.system(size: 11)).foregroundStyle(Theme.muted)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(people, id: \.key) { name, bytes in
                            HStack(spacing: 6) {
                                Circle().fill(color(name, cycle)).frame(width: 7, height: 7)
                                Text(name).font(.system(size: 11))
                                Spacer(minLength: 8)
                                Text("↑ \(Self.gb(bytes.up))  ↓ \(Self.gb(bytes.down))").font(.system(size: 11)).foregroundStyle(Theme.muted).monospacedDigit()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: listHeight)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
    }

    private func legend(_ cycle: Cycle) -> some View {
        let shown = cycle.clients.filter { $0.total > 0 }
        return FlowRow(spacing: 12, lineSpacing: 6) {
            ForEach(shown, id: \.self) { client in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(color(client.name, cycle)).frame(width: 8, height: 8)
                    Text(client.name).font(.system(size: 11))
                    Text(Self.gb(client.total) + " GB").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                }
            }
        }
        .help("各账号在 3x-ui 里记的用量（自上次重置起）")
    }

    private func foot(_ reading: VPSMonitor.Reading) -> some View {
        let lasts = reading.daysLeft
        let resetDays = Self.date(reading.reset).map { FullText.calendar.dateComponents([.day], from: FullText.calendar.startOfDay(for: Date()), to: $0).day ?? 0 }
        let enough = lasts.flatMap { lasts in resetDays.map { lasts >= $0 } }
        return HStack(spacing: 6) {
            Text("日均 \(Self.gb(reading.perDay)) GB").monospacedDigit()
            if let lasts {
                Text("·")
                Text("按这个速度还能撑 \(lasts) 天").foregroundStyle(enough == false ? Theme.bad : Theme.muted)
                if let enough { Text(enough ? "，够到重置" : "，撑不到重置") }
            }
            Spacer()
            Image(systemName: "info.circle")
                .help("柱子高度是网卡进出，和服务商账单同口径；柱内颜色是当天各账号在 3x-ui 里的占比。3x-ui 的账号用量约为网卡的一半（一个字节进来再出去，网卡算两遍），两者不能相加。灰色的日子没有完整的按账号记录（开始记的那天只记了后半天）。网卡按服务器的小时数据切到本地零点，近 4 天以外的日子按服务器所在时区切。")
        }
        .font(.system(size: 11)).foregroundStyle(Theme.muted)
    }

    /// Each account keeps its original color; the heaviest user takes clay.
    static func accountColor(rank: Int) -> Color { palette[rank % palette.count] }

    private func color(_ name: String, _ cycle: Cycle) -> Color {
        guard let rank = cycle.clients.firstIndex(where: { $0.name == name }) else { return Self.chartUnknown }
        return Self.accountColor(rank: rank)
    }

    /// The cycle's dates and figures as the card draws them.
    struct Cycle {
        let dates: [String]
        let today: String
        let billing: [String: Double]
        /// Heaviest first: the order of the colors and of each bar's parts.
        let clients: [VPSMonitor.Client]
        let ledger: VPSLedger

        @MainActor init(reading: VPSMonitor.Reading, ledger: VPSLedger) {
            billing = reading.days
            today = VPSLedger.key(Date())
            clients = reading.clients.sorted { ($0.total, $1.name) > ($1.total, $0.name) }
            self.ledger = ledger
            var dates: [String] = []
            if var day = VPSCard.date(reading.start), let reset = VPSCard.date(reading.reset) {
                while day < reset, dates.count < 40 {
                    dates.append(VPSLedger.key(day))
                    day = FullText.calendar.date(byAdding: .day, value: 1, to: day) ?? reset
                }
            }
            self.dates = dates.isEmpty ? reading.days.keys.sorted() : dates
        }

        /// Each account's share of `date`, heaviest first; empty when none was recorded.
        @MainActor func split(_ date: String) -> [(String, Double)] {
            // The day counting began holds only its last hours: no fair split.
            guard ledger.started(on: date) == nil else { return [] }
            let day = ledger.day(date)
            let sum = day.values.reduce(0) { $0 + $1.total }
            guard sum > 0 else { return [] }
            let order = clients.map(\.name) + day.keys.filter { name in !clients.contains { $0.name == name } }.sorted()
            return order.compactMap { name in day[name].map { (name, $0.total / sum) } }.filter { $0.1 > 0 }
        }
    }

    static func gb(_ bytes: Double) -> String {
        let value = bytes / 1_073_741_824
        return String(format: value >= 100 ? "%.0f" : value >= 10 ? "%.1f" : "%.2f", value)
    }

    static func date(_ key: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: key)
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    static func day(_ key: String) -> String { date(key).map(FullText.day) ?? key }
    static func weekday(_ key: String) -> String { date(key).map(FullText.weekday) ?? key }
}

/// Views in a row that wraps to the next line when full.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += line + lineSpacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + lineSpacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
