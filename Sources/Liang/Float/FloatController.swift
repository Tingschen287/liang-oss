import AppKit
import LiangUI
import Observation
import SwiftUI

/// What the floating capsule shows and where it sits, kept between launches.
@MainActor
@Observable
final class FloatState: QuotaRingState {
    enum Edge: String { case left, right, top }

    var visible: Bool { didSet { defaults.set(visible, forKey: "float.visible") } }
    /// Rings with their numbers beside them, or rings alone.
    var numbers: Bool { didSet { defaults.set(numbers, forKey: "float.numbers") } }
    var edge: Edge { didSet { defaults.set(edge.rawValue, forKey: "float.edge") } }
    /// Where along its edge the capsule's middle is, 0 at the bottom or left.
    var along: Double { didSet { defaults.set(along, forKey: "float.along") } }

    var hover: String?
    var open: String?
    /// The VPS day the person clicked to read all its accounts.
    var pinnedVPSDay: String?
    var dragging = false

    private let defaults = UserDefaults.standard

    init() {
        visible = defaults.object(forKey: "float.visible") as? Bool ?? true
        numbers = defaults.bool(forKey: "float.numbers")
        edge = Edge(rawValue: defaults.string(forKey: "float.edge") ?? "") ?? .left
        along = defaults.object(forKey: "float.along") as? Double ?? 0.62
    }

    var vertical: Bool { edge != .top }
}

/// The capsule's measures, shared by the view that draws it and the panel that holds it.
enum FloatGeometry {
    static let padding: CGFloat = 6
    static let head: CGFloat = 40
    static let row = QuotaRingMetrics.row
    static let gap: CGFloat = 8

    /// One ring's slot along the capsule.
    static func slot(numbers: Bool, vertical: Bool) -> CGFloat {
        QuotaRingMetrics.slot(numbers: numbers, vertical: vertical)
    }

    /// The head's length along the capsule.
    static func headLength(numbers: Bool, vertical: Bool) -> CGFloat {
        vertical ? head : (numbers ? 84 : row)
    }

    /// The capsule's rings in order: each source, the Other group, then
    /// this Mac's own VPS — on a Mac that has none configured, nothing.
    static func ringIDs(capsule: [String], vps: Bool) -> [String] {
        capsule + (vps ? ["vps"] : [])
    }

    static func size(rows: Int, numbers: Bool, vertical: Bool) -> CGSize {
        let along = headLength(numbers: numbers, vertical: vertical)
            + CGFloat(rows) * slot(numbers: numbers, vertical: vertical) + padding * 2
        let across: CGFloat = vertical ? (numbers ? 124 : 56) : 56
        return vertical ? CGSize(width: across, height: along) : CGSize(width: along, height: across)
    }
}

/// A borderless panel that floats over every app and Space without taking focus.
final class FloatPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 56, height: 56),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
}

/// A hosting view that answers the first click, so a panel that isn't key
/// still presses its buttons.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The floating capsule on a screen edge and the detail beside it: a line
/// while a ring is hovered, a card while one is open.
@MainActor
final class FloatController: QuotaRingActions {
    static let shared = FloatController()

    let state = FloatState()
    private var model: AppModel?
    private var openFull: () -> Void = {}
    private let capsule = FloatPanel()
    private let detail = FloatPanel()
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var lastDragEnd = Date.distantPast
    /// An open card closes once the mouse has been off it and the capsule this long.
    private static let idleClose: TimeInterval = 10
    private var idleCheck: Timer?
    private var watchedOpen: String?
    private var lastInside = Date()

    func start(model: AppModel, openFull: @escaping () -> Void) {
        guard self.model == nil else { return }
        self.model = model
        self.openFull = openFull
        capsule.contentView = ClickThroughHostingView(rootView: CapsuleView(model: model, state: state, controller: self))
        detail.contentView = ClickThroughHostingView(rootView: DetailView(model: model, state: state, controller: self))
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.capsCardHeight == true { self?.relayout() }
            }
        }
        // `LIANG_FLOAT_OPEN=<source id>` opens that card at launch, for checking the card's look.
        // `opencode` is the name on the card; the source id is `opencode-go`.
        if var asked = ProcessInfo.processInfo.environment["LIANG_FLOAT_OPEN"] {
            if asked == "opencode" { asked = "opencode-go" }
            state.open = asked
        }
        observe()
        relayout()
    }

    // MARK: - What the views ask for

    func hover(_ id: String, _ inside: Bool) {
        if inside { state.hover = id } else if state.hover == id { state.hover = nil }
    }

    /// Opens or closes a ring's card — not as a drag ends over it.
    func toggle(_ id: String) {
        guard Date().timeIntervalSince(lastDragEnd) > 0.3 else { return }
        state.open = state.open == id ? nil : id
        if state.open != "vps" { state.pinnedVPSDay = nil }
    }

    func close() {
        state.open = nil
        state.pinnedVPSDay = nil
    }

    func showFull() {
        state.open = nil
        state.pinnedVPSDay = nil
        openFull()
    }

    func dragChanged() {
        let mouse = NSEvent.mouseLocation
        if dragStart == nil {
            dragStart = (mouse, capsule.frame.origin)
            state.dragging = true
            state.open = nil
            state.hover = nil
            state.pinnedVPSDay = nil
        }
        guard let start = dragStart else { return }
        capsule.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                       y: start.origin.y + mouse.y - start.mouse.y))
    }

    /// Sticks the capsule to the screen edge nearest where it was let go.
    func dragEnded() {
        dragStart = nil
        state.dragging = false
        lastDragEnd = Date()
        let frame = capsule.frame
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let distances: [(FloatState.Edge, CGFloat)] = [
            (.left, frame.midX - visible.minX), (.right, visible.maxX - frame.midX), (.top, visible.maxY - frame.midY),
        ]
        let edge = distances.min { $0.1 < $1.1 }!.0
        state.edge = edge
        state.along = edge == .top
            ? Double((frame.midX - visible.minX) / visible.width)
            : Double((frame.midY - visible.minY) / visible.height)
        relayout()
    }

    // MARK: - Placing the panels

    /// Re-places both panels whenever what they show changes.
    private func observe() {
        withObservationTracking {
            _ = model?.rows
            // The VPS ring's figures arrive after the rows, and a failed read
            // changes what its ring and open card say.
            _ = VPSMonitor.isConfigured ? (VPSMonitor.shared.reading, VPSMonitor.shared.error) : nil
            _ = (state.visible, state.numbers, state.edge, state.hover, state.open, state.pinnedVPSDay, state.dragging)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.relayout()
                self?.observe()
            }
        }
    }

    private func relayout() {
        followOpen()
        guard model != nil else { return }
        guard state.visible else {
            capsule.orderOut(nil)
            detail.orderOut(nil)
            return
        }
        if dragStart == nil { placeCapsule(rows: ringIDs.count) }
        capsule.orderFrontRegardless()
        // The detail's size comes from its content, once SwiftUI has laid it out.
        DispatchQueue.main.async { [weak self] in self?.placeDetail() }
    }

    /// Checks the mouse once a second while a card is open, and only then.
    private func followOpen() {
        guard state.open != watchedOpen else { return }
        watchedOpen = state.open
        lastInside = Date()
        if state.open == nil {
            idleCheck?.invalidate()
            idleCheck = nil
        } else if idleCheck == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeIfIdle() }
            }
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common)
            idleCheck = timer
        }
    }

    private func closeIfIdle() {
        let mouse = NSEvent.mouseLocation
        if capsule.frame.contains(mouse) || (detail.isVisible && detail.frame.contains(mouse)) {
            lastInside = Date()
        } else if Date().timeIntervalSince(lastInside) >= Self.idleClose {
            state.open = nil
        }
    }

    /// The capsule's rings in order: every shown source, the Other group,
    /// then this Mac's own VPS when it has one.
    private var ringIDs: [String] {
        FloatGeometry.ringIDs(capsule: model?.capsule ?? [], vps: VPSMonitor.isConfigured)
    }

    private func placeCapsule(rows: Int) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: capsule.frame.midX, y: capsule.frame.midY)) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = FloatGeometry.size(rows: rows, numbers: state.numbers, vertical: state.vertical)
        let inset: CGFloat = 6
        var origin: NSPoint
        switch state.edge {
        case .left:
            origin = NSPoint(x: visible.minX + inset, y: visible.minY + visible.height * state.along - size.height / 2)
        case .right:
            origin = NSPoint(x: visible.maxX - inset - size.width, y: visible.minY + visible.height * state.along - size.height / 2)
        case .top:
            origin = NSPoint(x: visible.minX + visible.width * state.along - size.width / 2, y: visible.maxY - inset - size.height)
        }
        origin.x = min(max(origin.x, visible.minX + inset), visible.maxX - inset - size.width)
        origin.y = min(max(origin.y, visible.minY + inset), visible.maxY - inset - size.height)
        capsule.setFrame(NSRect(origin: origin, size: size), display: true)
        capsule.invalidateShadow()
    }

    private var capsCardHeight: Bool {
        switch state.open {
        case "other", "vps", "opencode-go", "kimi": true
        default: false
        }
    }

    private func placeDetail() {
        guard state.visible, !state.dragging,
              let id = state.open ?? state.hover, let index = ringIDs.firstIndex(of: id),
              let view = detail.contentView as? ClickThroughHostingView<DetailView> else {
            detail.orderOut(nil)
            return
        }
        let frame = capsule.frame
        let visible = (capsule.screen ?? NSScreen.main)?.visibleFrame ?? frame
        let inset: CGFloat = 4
        if capsCardHeight {
            let height = max(0, visible.height - 2 * inset)
            if view.rootView.maxCardHeight != height {
                var root = view.rootView
                root.maxCardHeight = height
                view.rootView = root
            }
        }
        let size = view.fittingSize
        if ProcessInfo.processInfo.environment["LIANG_PERF_LOG"] != nil {
            print("detail", id, "size", size, "capsule", capsule.frame, "screen", capsule.screen?.visibleFrame ?? .zero)
        }
        guard size.width > 1, size.height > 1 else {
            detail.orderOut(nil)
            return
        }
        let numbers = state.numbers, vertical = state.vertical
        let slot = FloatGeometry.slot(numbers: numbers, vertical: vertical)
        let lead = FloatGeometry.padding + FloatGeometry.headLength(numbers: numbers, vertical: vertical)
        let card = state.open != nil
        var origin: NSPoint
        switch state.edge {
        case .left, .right:
            let rowMid = frame.maxY - lead - (CGFloat(index) + 0.5) * slot
            let x = state.edge == .left ? frame.maxX + FloatGeometry.gap : frame.minX - FloatGeometry.gap - size.width
            // A line sits level with its ring; a card hangs from just above it.
            let y = card ? rowMid + 34 - size.height : rowMid - size.height / 2
            origin = NSPoint(x: x, y: y)
        case .top:
            let rowMid = frame.minX + lead + (CGFloat(index) + 0.5) * slot
            origin = NSPoint(x: rowMid - (card ? 40 : size.width / 2), y: frame.minY - FloatGeometry.gap - size.height)
        }
        origin.x = min(max(origin.x, visible.minX + inset), visible.maxX - inset - size.width)
        origin.y = min(max(origin.y, visible.minY + inset), visible.maxY - inset - size.height)
        detail.setFrame(NSRect(origin: origin, size: size), display: true)
        detail.invalidateShadow()
        detail.orderFrontRegardless()
    }
}
