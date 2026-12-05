import SwiftUI

/// How long a hover fill takes to come and go.
private let hoverFade = Animation.easeOut(duration: 0.12)

/// An icon button that answers the mouse: the icon darkens and the fill
/// deepens on hover, once more on press. Boxed ones sit in a bordered square.
public struct QuietStyle: ButtonStyle {
    public var boxed = false
    public var radius: CGFloat = 8

    public init(boxed: Bool = false, radius: CGFloat = 8) {
        self.boxed = boxed
        self.radius = radius
    }

    public func makeBody(configuration: Configuration) -> some View {
        QuietBody(configuration: configuration, boxed: boxed, radius: radius)
    }
}

private struct QuietBody: View {
    let configuration: ButtonStyleConfiguration
    let boxed: Bool
    let radius: CGFloat
    @State private var hovering = false

    var body: some View {
        let fill: Color = configuration.isPressed ? Theme.border
            : hovering ? (boxed ? Theme.track : Theme.hover)
            : (boxed ? Theme.panel : .clear)
        configuration.label
            .foregroundStyle(hovering ? Theme.text : Theme.muted)
            .background(RoundedRectangle(cornerRadius: radius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(boxed ? Theme.border : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(hoverFade, value: hovering)
    }
}

/// A short text button: the accent when filled, a bordered chip when not; both
/// deepen a little under the mouse.
public struct PillStyle: ButtonStyle {
    let filled: Bool

    public init(filled: Bool) { self.filled = filled }

    public func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, filled: filled)
    }
}

private struct PillBody: View {
    let configuration: ButtonStyleConfiguration
    let filled: Bool
    @State private var hovering = false

    var body: some View {
        let fill = filled ? (hovering ? Theme.accentDeep : Theme.accent) : (hovering ? Theme.hover : Theme.bg)
        configuration.label
            .font(.system(size: 12))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(filled ? Theme.onAccent : Theme.text)
            .background(RoundedRectangle(cornerRadius: 7).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(filled ? Color.clear : Theme.border))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .onHover { hovering = $0 }
            .animation(hoverFade, value: hovering)
    }
}

extension View {
    /// Tracks the mouse over this view into `hovering`, fading what depends on it.
    public func hovering(_ hovering: Binding<Bool>) -> some View {
        onHover { hovering.wrappedValue = $0 }.animation(hoverFade, value: hovering.wrappedValue)
    }
}

/// The gear: a menu drawn as a 30-point square, its icon centered — the
/// borderless menu style pads its label off center.
public struct SettingsMenu<Items: View>: View {
    @ViewBuilder let items: Items
    @State private var hovering = false

    public init(@ViewBuilder items: () -> Items) {
        self.items = items()
    }

    public var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "gearshape").font(.system(size: 13)).foregroundStyle(hovering ? Theme.text : Theme.muted)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.track : Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .hovering($hovering)
        .accessibilityLabel("设置")
    }
}
