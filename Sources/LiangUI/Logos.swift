import AppKit
import SwiftUI

/// Each source's mark (LobeHub Icons, see Resources/Logos/README.txt), in the
/// variant that reads on the current appearance: one-color marks come dark on
/// a light ground and light on a dark one.
public enum Logos {
    /// The packaged app keeps its resource bundles in `Contents/Resources`;
    /// `swift run` keeps them beside the binary, where `Bundle.module` looks.
    static let bundle: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Liang_LiangUI.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()

    @MainActor private static var cache: [String: NSImage] = [:]

    /// The mark for a source id, or `nil` for a source without one.
    @MainActor
    public static func image(for id: String, dark: Bool) -> NSImage? {
        let file: String
        switch id {
        case "claude": file = "claude"
        case "codex": file = dark ? "openai-dark" : "openai-light"
        case "grok", "grok-team": file = dark ? "grok-dark" : "grok-light"
        case "antigravity": file = "antigravity"
        case "kimi", "kimi-other": file = dark ? "kimi-dark" : "kimi-light"
        case "opencode-go": file = dark ? "opencode-dark" : "opencode-light"
        case "minimax": file = "minimax"
        case "zai": file = "zhipu"
        case "deepseek": file = "deepseek"
        // VMISS's own blue tile, the same in light and dark.
        case "vps": file = "vmiss"
        default: return nil
        }
        return load(file)
    }

    /// The maker of a model, as the source whose mark it shares — a GLM run
    /// through Claude Code still shows Zhipu's mark. `nil` when unknown.
    public static func maker(of model: String) -> String? {
        let name = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        let makers: [(String, [String])] = [
            ("claude", ["claude", "opus", "sonnet", "haiku", "fable", "mythos"]),
            ("codex", ["gpt", "codex", "o3", "o4"]),
            ("grok", ["grok"]),
            ("zai", ["glm", "zhipu"]),
            ("kimi", ["kimi", "moonshot"]),
            ("minimax", ["minimax"]),
            ("deepseek", ["deepseek"]),
        ]
        if let maker = makers.first(where: { $0.1.contains { name.hasPrefix($0) || name.contains("-" + $0) } }) {
            return maker.0
        }
        // Kimi's own ids: k2, k3, k3.1-pro…
        if name.first == "k", name.dropFirst().first?.isNumber == true { return "kimi" }
        return nil
    }

    @MainActor
    private static func load(_ file: String) -> NSImage? {
        if let image = cache[file] { return image }
        guard let url = bundle.url(forResource: file, withExtension: "svg", subdirectory: "Logos")
                ?? bundle.url(forResource: file, withExtension: "png", subdirectory: "Logos"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[file] = image
        return image
    }
}

/// A source's mark at `size`, following the appearance it is drawn in.
public struct SourceLogo: View {
    let id: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    public init(id: String, size: CGFloat) {
        self.id = id
        self.size = size
    }

    public var body: some View {
        if let image = Logos.image(for: id, dark: scheme == .dark) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
        } else {
            let source = Theme.source(id)
            Text(source.badge)
                .font(.system(size: size * 0.7, weight: .bold))
                .foregroundStyle(source.color)
                .frame(width: size, height: size)
        }
    }
}

/// A model's maker's mark; the source's when the maker is unknown.
public struct ModelLogo: View {
    let model: String
    var source: String?
    let size: CGFloat

    public init(model: String, source: String? = nil, size: CGFloat) {
        self.model = model
        self.source = source
        self.size = size
    }

    public var body: some View {
        if let id = Logos.maker(of: model) ?? source {
            SourceLogo(id: id, size: size)
        } else {
            Image(systemName: "cube").font(.system(size: size * 0.75)).foregroundStyle(Theme.muted).frame(width: size, height: size)
        }
    }
}
