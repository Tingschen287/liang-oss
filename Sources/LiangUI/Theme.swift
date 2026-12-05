import AppKit
import Quotas
import SwiftUI

/// The colors the quota views draw with. They are 安排's, Liang being one of
/// its modules: a white ground, gray panels and hairlines, near-black text and
/// one neutral accent. Usage charts retain Liang's original source, model and
/// account colors, independently of the surrounding controls.
public enum Theme {
    /// One color in light and in dark, kept as numbers so its contrast can be checked.
    public struct Swatch: Equatable, Sendable {
        public let light: UInt32
        public let dark: UInt32

        public init(light: UInt32, dark: UInt32) {
            self.light = light
            self.dark = dark
        }

        public func hex(dark: Bool) -> UInt32 { dark ? self.dark : light }

        public var color: Color { Theme.dynamic(light: light, dark: dark) }

        /// `t` of the way from this swatch to `other`, channel by channel, in each appearance.
        public func mixed(with other: Swatch, _ t: Double) -> Swatch {
            func mix(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let t = max(0, min(1, t))
                return [16, 8, 0].reduce(UInt32(0)) { out, shift in
                    let x = Double((a >> UInt32(shift)) & 0xFF), y = Double((b >> UInt32(shift)) & 0xFF)
                    return out | (UInt32((x + (y - x) * t).rounded()) << UInt32(shift))
                }
            }
            return Swatch(light: mix(light, other.light), dark: mix(dark, other.dark))
        }
    }

    /// The numbers behind every color below. The grounds, panels, hairlines and
    /// text are 安排's own; the muted gray is a step darker than 安排's so small
    /// labels keep 4.5:1 on a panel.
    public enum Swatches {
        public static let bg = Swatch(light: 0xFFFFFF, dark: 0x151515)
        public static let panel = Swatch(light: 0xF7F7F8, dark: 0x1C1C1D)
        public static let border = Swatch(light: 0xECECEE, dark: 0x2A2A2C)
        public static let text = Swatch(light: 0x141414, dark: 0xECECEE)
        public static let muted = Swatch(light: 0x6B6B70, dark: 0x9C9CA2)
        public static let track = Swatch(light: 0xE9E9EC, dark: 0x2C2C2F)
        public static let hover = Swatch(light: 0xEFEFF1, dark: 0x252527)
        /// A neutral empty-state swatch retained for callers.
        public static let empty = Swatch(light: 0xEBEBEE, dark: 0x29292C)
        /// 安排's neutral accent: near black in light, near white in dark.
        public static let accent = Swatch(light: 0x18181B, dark: 0xE4E4E7)
        public static let accentDeep = Swatch(light: 0x000000, dark: 0xFFFFFF)
        /// Text and icons on the accent.
        public static let onAccent = Swatch(light: 0xFFFFFF, dark: 0x111111)
        /// Neutral steps for callers needing a graded accent, least intense first.
        /// Evenly spaced in lightness from `empty`, each one apart from the next.
        public static let heat: [Swatch] = [
            Swatch(light: 0xC2C2C7, dark: 0x4A4A4F),
            Swatch(light: 0x8C8C93, dark: 0x76767C),
            Swatch(light: 0x5D5D64, dark: 0xAAAAB0),
            accent,
        ]
        public static let good = Swatch(light: 0x4F7556, dark: 0x7FAE86)
        public static let warn = Swatch(light: 0x9A5F1A, dark: 0xD39A52)
        public static let bad = Swatch(light: 0xB44434, dark: 0xE07A6B)
    }

    public static let bg = Swatches.bg.color
    public static let panel = Swatches.panel.color
    public static let border = Swatches.border.color
    public static let text = Swatches.text.color
    public static let muted = Swatches.muted.color
    public static let track = Swatches.track.color
    public static let hover = Swatches.hover.color
    /// A neutral empty-state color retained for callers.
    public static let empty = Swatches.empty.color
    public static let accent = Swatches.accent.color
    public static let accentDeep = Swatches.accentDeep.color
    public static let onAccent = Swatches.onAccent.color
    /// The four neutral steps, least intense first.
    public static let heat: [Color] = Swatches.heat.map(\.color)

    public static let good = Swatches.good.color
    public static let warn = Swatches.warn.color
    public static let bad = Swatches.bad.color

    /// A neutral series retained for callers that need a graded accent. The
    /// largest (rank 0) takes the accent; the rest step toward the lightest gray.
    public static func seriesSwatch(_ rank: Int, of count: Int) -> Swatch {
        guard count > 1 else { return Swatches.accent }
        let t = Double(max(0, min(rank, count - 1))) / Double(count - 1)
        return Swatches.accent.mixed(with: Swatches.heat[0], t)
    }

    public static func series(_ rank: Int, of count: Int) -> Color { seriesSwatch(rank, of: count).color }

    /// WCAG contrast of two sRGB colors, 1 to 21, either order.
    public static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let value = Double((hex >> shift) & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Share used → color: up to half green, up to 80% amber, beyond that red.
    public static func tone(used: Double) -> Color {
        used <= 50 ? good : (used <= 80 ? warn : bad)
    }

    /// Share left → color, read like a battery: the same bands from the other end.
    public static func tone(left: Double) -> Color {
        tone(used: 100 - left)
    }

    /// A source's name, badge and brand color, used by its mark and usage charts.
    public struct Source {
        public let name: String
        public let badge: String
        public let color: Color
    }

    public static func source(_ id: String) -> Source {
        switch id {
        case "claude": Source(name: "Claude", badge: "C", color: Color(hex: 0xD97757))
        case "codex": Source(name: "Codex", badge: "G", color: dynamic(light: 0x3D3D3A, dark: 0xCFCCC3))
        case "grok": Source(name: "Grok", badge: "X", color: Color(hex: 0x8B7FD6))
        case "grok-team": Source(name: "Grok 团队", badge: "X", color: Color(hex: 0x8B7FD6))
        case "kimi", "kimi-other": Source(name: "Kimi", badge: "K", color: Color(hex: 0x3F7FE0))
        case "antigravity": Source(name: "Antigravity", badge: "A", color: Color(hex: 0x4F9A6B))
        case "opencode-go": Source(name: "OpenCode", badge: "O", color: Color(hex: 0x2F9E8F))
        case "minimax": Source(name: "MiniMax", badge: "M", color: Color(hex: 0xE2465B))
        case "zai": Source(name: "GLM", badge: "Z", color: Color(hex: 0x3859FF))
        case "deepseek": Source(name: "DeepSeek", badge: "D", color: Color(hex: 0x4D6BFE))
        case "claude-code-3p": Source(name: "第三方模型", badge: "3", color: Color(hex: 0xA39E93))
        case "other": Source(name: "其他", badge: "其", color: dynamic(light: 0x4A5A78, dark: 0xA7B4CC))
        default: Source(name: id, badge: String(id.prefix(1)).uppercased(), color: Color(hex: 0x8A877F))
        }
    }

    fileprivate static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension Color {
    public init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension NSColor {
    public convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Numbers as K / M / B — model prices are per million, so M reads like cost.
public enum Format {
    public static func tokens(_ n: Int) -> String {
        let v = Double(n)
        switch v {
        case 1_000_000_000...: return String(format: "%.2fB", v / 1_000_000_000)
        case 1_000_000...: return String(format: "%.2fM", v / 1_000_000)
        case 1_000...: return String(format: "%.0fK", v / 1_000)
        default: return "\(n)"
        }
    }

    /// Dollars to the cent; under a cent says so rather than $0.00.
    public static func money(_ amount: Decimal) -> String {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        if value > 0, value < 0.01 { return "<$0.01" }
        guard value >= 1000 else { return String(format: "$%.2f", value) }
        return "$" + value.formatted(.number.precision(.fractionLength(0)).grouping(.automatic).locale(Locale(identifier: "en_US")))
    }

    /// A quota's short name: 5 小时, 本周, or the model or limit it is for.
    public static func quotaLabel(_ quota: UsageQuota) -> String {
        switch quota.quotaType {
        case .session: "5 小时"
        case .weekly: "本周"
        case .modelSpecific(let name): name
        case .timeLimit(let name): name
        }
    }

    /// A reset within a day shows its time, a later one its date.
    public static func reset(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let f = DateFormatter()
        f.dateFormat = date.timeIntervalSince(now) < 24 * 3600 ? "HH:mm" : "M/d"
        return f.string(from: date)
    }

    /// A quota's reset, or what its source says instead — "已重置" once it has passed.
    public static func reset(_ quota: UsageQuota, now: Date = Date()) -> String {
        quota.resetsAt.map { reset($0, now: now) } ?? (quota.resetText ?? "")
    }

    /// When figures were true, for a source whose figures are old.
    public static func dataTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return "数据 " + f.string(from: date)
    }

    static func lastUpdate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return "上次更新 " + formatter.string(from: date)
    }

    public static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "未刷新" }
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "\(max(s, 0)) 秒前" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        return "\(s / 3600) 小时前"
    }

    /// Money with the quota's own symbol. Whole amounts drop the cents (¥52, ¥500).
    public static func amount(_ value: Decimal, currency: String?) -> String {
        let code = currency ?? "USD"
        let symbol = code.hasPrefix("CUSTOM:") ? String(code.dropFirst("CUSTOM:".count)) : UsageQuota.currencySymbol(for: code)
        let exact = NSDecimalNumber(decimal: value)
        // Some subscription caps are themselves less than a cent.
        if value != 0 && abs(value) < 0.01 { return symbol + exact.stringValue }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = value == Decimal(exact.int64Value) ? 0 : 2
        formatter.maximumFractionDigits = 2
        return symbol + (formatter.string(from: exact) ?? exact.stringValue)
    }

    /// A plan reset in Beijing time, `yyyy-MM-dd HH:mm`. The gateway shows its deadlines in this timezone.
    public static func planReset(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
