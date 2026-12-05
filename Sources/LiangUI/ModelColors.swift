import AppKit
import SwiftUI

/// A model's color as Artificial Analysis marks it on a chart, one color per
/// maker. Light and dark are the same hue, lifted only when the original
/// would disappear on Liang's ground. An unmatched model keeps one fallback
/// color, chosen from its name so it doesn't change between launches.
public enum ModelColors {
    private struct File: Decodable {
        let creators: [Creator]
        let fallback: [Swatch]
    }

    private struct Creator: Decodable {
        let id: String
        let maker: String?
        let match: [String]
        let light: String
        let dark: String

        var color: Color { Swatch(light: light, dark: dark).color }
    }

    private struct Swatch: Decodable {
        let light: String
        let dark: String

        var color: Color {
            let light = Self.hex(self.light)
            let dark = Self.hex(self.dark)
            return Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor(hex: isDark ? dark : light)
            })
        }

        private static func hex(_ text: String) -> UInt32 {
            var s = text.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("#") { s.removeFirst() }
            return UInt32(s, radix: 16) ?? 0x8A877F
        }
    }

    private static let file: File = {
        guard let url = Logos.bundle.url(forResource: "aa-model-colors", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(File.self, from: data) else {
            return File(creators: [], fallback: [])
        }
        return decoded
    }()

    @MainActor private static var reported: Set<String> = []

    @MainActor
    public static func color(for model: String) -> Color {
        if let hit = creator(of: model) { return hit.color }
        note(model)
        return fallback(for: model)
    }

    private static func creator(of model: String) -> Creator? {
        if let maker = Logos.maker(of: model),
           let hit = file.creators.first(where: { $0.maker == maker || $0.id == maker }) {
            return hit
        }
        let leaf = model.lowercased().split(separator: "/").last.map(String.init) ?? model.lowercased()
        return file.creators.first { creator in
            creator.match.contains { token in
                let token = token.lowercased()
                return leaf == token || leaf.hasPrefix(token) || leaf.contains("-" + token) || leaf.contains(token)
            }
        }
    }

    private static func fallback(for model: String) -> Color {
        let palette = file.fallback
        guard !palette.isEmpty else { return Color(hex: 0x8A877F) }
        var hash = 5381
        for byte in model.utf8 { hash = ((hash << 5) &+ hash) &+ Int(byte) }
        let index = abs(hash) % palette.count
        return palette[index].color
    }

    /// Prints each unmatched model once, while an offscreen picture is being drawn.
    @MainActor
    private static func note(_ model: String) {
        let name = model.isEmpty ? "未标明的模型" : model
        guard reported.insert(name).inserted else { return }
        let rendering = ProcessInfo.processInfo.environment["LIANG_RENDER_FULL"] != nil
            || ProcessInfo.processInfo.environment["LIANG_RENDER_PROMO"] != nil
        if rendering { print("aa-color fallback \(name)") }
    }
}
