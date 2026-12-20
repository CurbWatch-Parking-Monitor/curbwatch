import SwiftUI
import UIKit

/// Keep the map interactive between the map controls.
struct MapButtonFrames: Equatable {
    private static let spacing: CGFloat = 9
    let profile: CGRect
    let statusColumn: CGSize
    var locate: CGRect { profile.offsetBy(dx: 0, dy: profile.height + Self.spacing) }
    var visibleBottom: CGFloat = .infinity

    func visible(_ frame: CGRect) -> Bool { frame.maxY + 4 <= visibleBottom }

    init(profile: CGRect = .zero, railTop: CGFloat = .infinity, statusColumn: CGSize = .zero) {
        self.statusColumn = statusColumn
        // In short landscape windows, move the controls beside the navigation rail.
        let besideRail = profile.maxY + profile.height + 2 * Self.spacing > railTop
        self.profile = besideRail ? profile.offsetBy(dx: -PanelRail.width - Self.spacing, dy: 0) : profile
    }

    func contains(_ point: CGPoint) -> Bool {
        [profile, locate].contains { visible($0) && $0.contains(point) }
    }
}

/// Position the native bar in window coordinates. It stays attached and
/// fully opaque while moving clear of the collapsed sheet, so UIKit doesn't
/// have to rebuild a transparent glass backdrop after the sheet settles.
struct RailLayer: View {
    let model: RiskModel
    let panel: PanelModel
    let overlay: RailOverlay
    let profile: ProfileStore
    @Binding var settingsVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .snappy(duration: 0.25)))
    private var pull: CGSize = .zero
    let onLocate: () -> Void
    let onSettings: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let screen = ScreenLayout(proxy)
            let vertical = panel.verticalTabs
            let anchor = Self.railFrame(window: screen.window, inPanel: panel.isBottomPanel,
                                        vertical: vertical, trailing: screen.railTrailing, bottom: screen.railBottom,
                                        panelEdge: panel.placement.maxX)
            let frame = Self.revealedFrame(anchor, windowHeight: screen.window.height,
                                           sheetTop: panel.liveTop, inPanel: panel.isBottomPanel,
                                           peekHeight: panel.peekHeight, vertical: vertical)
            let buttons = visibleButtons()
            let isFollowing = model.isFollowingLocation && model.location.authorization == .allowed
            let visible = frame.minY < screen.window.height
            let button = buttons.profile
            ZStack(alignment: .topLeading) {
                Color.clear
                PanelRail(model: model, panel: panel)
                    .frame(width: frame.width, height: frame.height)
                    .accessibilityHidden(!visible || (panel.tour.isSpotlit && panel.tour.step != .welcome))
                    .offset(x: frame.minX, y: frame.minY)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.19), value: panel.size == .peek)
                if !button.isEmpty {
                    Button(action: onSettings) {
                        ProfileAvatar(avatar: profile.current.avatar, size: button.width - 4)
                            .scaleEffect(settingsVisible && !reduceMotion ? 0.55 : 1)
                            .rotationEffect(.degrees(settingsVisible && !reduceMotion ? 35 : 0))
                            .blur(radius: settingsVisible && !reduceMotion ? 1.5 : 0)
                            .frame(width: button.width, height: button.height)
                            .contentShape(.circle)
                    }
                    .buttonStyle(MapGlassStyle(pull: pull))
                    .simultaneousGesture(profileDrag(in: button.size), isEnabled: !reduceMotion)
                    .accessibilityLabel("Profile and settings")
                    .offset(x: button.minX, y: button.minY)
                    .mapVisibility(buttons.visible(button), guiding: panel.tour.isSpotlit)

                    Button(action: onLocate) {
                        Image(systemName: isFollowing ? "location.fill" : "location")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(isFollowing ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: button.width, height: button.height)
                            .contentShape(.circle)
                    }
                    .buttonStyle(MapGlassStyle(pull: .zero))
                    .accessibilityLabel("Use my location")
                    .offset(x: buttons.locate.minX, y: buttons.locate.minY)
                    .mapVisibility(buttons.visible(buttons.locate), guiding: panel.tour.isSpotlit)
                }
            }
            .overlay {
                TourOverlay(panel: panel, model: model, rail: frame, buttons: buttons,
                            screen: screen, overlay: overlay)
            }
            .onChange(of: buttons, initial: true) { _, frames in
                overlay.mapButtons = frames
            }
            // Lay out in window coordinates, the same ones the panel reports.
            .ignoresSafeArea()
            .onChange(of: visible ? frame : .null, initial: true) { _, area in
                overlay.touchArea = area
            }
            // The system adds the sheet to the window after the app's own view; once the
            // panel has settled, make sure the rail is above it.
            .onChange(of: anchor, initial: true) { overlay.raise() }
            .onChange(of: panel.placement) { overlay.raise() }
            .onChange(of: panel.liveTop > 0) { overlay.raise() }
            .onChange(of: panel.hasRail) { overlay.raise() }
            .onChange(of: panel.size) { overlay.raise() }
        }
    }

    private func visibleButtons() -> MapButtonFrames {
        var buttons = panel.mapButtons
        // A standard phone uses the entire sheet width. Controls disappear
        // individually as the sheet covers them, including their hit areas.
        if panel.hasBottomTabs, panel.liveTop > 0 {
            buttons.visibleBottom = panel.liveTop
        }
        return buttons
    }

    private func profileDrag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($pull) { value, offset, _ in
                // Limit travel to six points, leaving the hit area in place.
                let delta = value.translation
                let resistance = 6 / (12 + hypot(delta.width, delta.height))
                offset = CGSize(width: delta.width * resistance, height: delta.height * resistance)
            }
            .onEnded { value in
                // A recognized drag can cancel the button's tap. Only accept
                // a release inside its original circle, just like a tap.
                let bounds = CGRect(origin: .zero, size: size)
                if Circle().path(in: bounds).contains(value.location) { onSettings() }
            }
    }

    /// Always use full window coordinates. The Duo's safe-area width excludes
    /// the status column, and a sheet can first report a transitional frame.
    /// The floating sheet leaves eight points outside its bottom and sides.
    nonisolated static func railFrame(window: CGSize, inPanel: Bool, vertical: Bool,
                                        trailing: CGFloat, bottom: CGFloat, panelEdge: CGFloat = 0) -> CGRect {
        let inset = PanelMetrics.cornerInset + 8
        if vertical {
            return CGRect(x: window.width - (inPanel ? inset : trailing) - PanelRail.width,
                          y: window.height - (inPanel ? inset : bottom) - PanelRail.height,
                          width: PanelRail.width, height: PanelRail.height)
        }
        // In landscape, center the tabs below the visible map beside the leading panel.
        // At the narrowest landscape size leave at least 44 points per tab.
        let minimumWidth = CGFloat(PanelTab.allCases.count) * 44
        let left = inPanel ? 0 : min(panelEdge, max(0, window.width - minimumWidth - 44))
        let width = min(430, max(0, window.width - left - 44))
        return CGRect(x: left + (window.width - left - width) / 2,
                      y: window.height - PanelRail.bottomHeight - (inPanel ? inset : bottom),
                      width: width, height: PanelRail.bottomHeight)
    }

    /// Follow the drag before the selected detent changes. Arrive slightly
    /// before medium, then stay fixed through the entire pull to full height.
    nonisolated static func revealedFrame(_ anchor: CGRect, windowHeight: CGFloat, sheetTop: CGFloat,
                                           inPanel: Bool, peekHeight: CGFloat, vertical: Bool) -> CGRect {
        guard inPanel else { return anchor }
        let hiddenY = windowHeight + 12
        let start = windowHeight - peekHeight - 50
        let end = anchor.minY - (vertical ? 12 : peekHeight + 8)
        let progress = min(1, max(0, (start - sheetTop) / max(1, start - end)))
        return anchor.offsetBy(dx: 0, dy: (hiddenY - anchor.minY) * (1 - progress))
    }
}

private extension View {
    func mapVisibility(_ visible: Bool, guiding: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: visible)
            .allowsHitTesting(visible && !guiding)
            .accessibilityHidden(!visible || guiding)
    }
}

/// Let the glass move the entire button under the finger without fading the avatar.
private struct MapGlassStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let pull: CGSize

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
            .scaleEffect(x: 1 + abs(pull.width) / 90, y: 1 + abs(pull.height) / 90)
            .offset(pull)
    }
}

/// Puts the rail's layer in the app's window, above the panel's sheet.
///
/// A layer in the same window rather than a window of its own, so it shares the
/// window's coordinates, safe area and trait changes (folding, dark mode) with the panel.
@MainActor
final class RailOverlay {
    private weak var window: UIWindow?
    private var host: UIHostingController<AnyView>?
    private let container = PassthroughView()

    func guide(_ focus: TourInteraction?) {
        container.guide = focus
    }

    var mapButtons = MapButtonFrames() {
        didSet { container.mapButtons = mapButtons }
    }

    /// The part of the screen the rail answers touches in, in window coordinates.
    var touchArea: CGRect = .null {
        didSet { container.touchArea = touchArea }
    }

    func attach(to window: UIWindow, content: some View) {
        guard window !== self.window else { return }
        self.window = window
        container.frame = window.bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if host == nil {
            let host = UIHostingController(rootView: AnyView(content))
            host.view.backgroundColor = .clear
            host.view.frame = container.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(host.view)
            self.host = host
        }
        window.addSubview(container)
        raise()
    }

    func trackTip(_ view: UIView) {
        container.tip = view
    }

    func detach() {
        container.guide = nil
        container.removeFromSuperview()
        host?.view.removeFromSuperview()
        host = nil
        window = nil
    }

    /// Leave the glass visible beneath the fading cover, without intercepting
    /// taps or coming to the front during a display change.
    func setCovered(_ covered: Bool) {
        container.isUserInteractionEnabled = !covered
        container.accessibilityElementsHidden = covered
        if !covered { raise() }
    }

    /// Brings the layer back above anything the system has since added to the window.
    func raise() {
        guard container.isUserInteractionEnabled, let window, window.subviews.last !== container else { return }
        window.bringSubviewToFront(container)
    }
}

/// The halo can include context like the dial. Only the control itself accepts input.
enum TourInteraction: Equatable {
    case cardOnly
    case searchTab(CGRect)
    case control(CGRect)

    enum Destination { case overlay, panel, blocked }

    func destination(at point: CGPoint, inCard: Bool) -> Destination {
        if inCard { return .overlay }
        switch self {
        case .searchTab(let bounds) where bounds.contains(point): return .overlay
        case .control(let bounds) where bounds.contains(point): return .panel
        default: return .blocked
        }
    }
}

/// During a lesson this view absorbs unrelated touches before they can reach
/// the map, the sheet's gestures or any of the floating controls.
private final class PassthroughView: UIView {
    var touchArea: CGRect = .null
    var mapButtons = MapButtonFrames()
    var guide: TourInteraction?

    weak var tip: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, bounds.contains(point) else { return nil }
        let inCard = tip.map { $0.isDescendant(of: self) && $0.bounds.contains($0.convert(point, from: self)) } ?? false
        if let guide {
            switch guide.destination(at: point, inCard: inCard) {
            case .overlay: return super.hitTest(point, with: event) ?? self
            case .panel: return nil
            case .blocked: return self
            }
        }
        guard inCard || mapButtons.contains(point) || touchArea.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// Use the live card's bounds. Two consecutive tips may have exactly the
/// same frame, in which case a geometry-change callback need not run again.
struct TipBounds: UIViewRepresentable {
    let overlay: RailOverlay

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { overlay.trackTip(view) }
}

/// Reports the window a view lands in.
struct WindowReader: UIViewRepresentable {
    let onDetach: () -> Void
    let onWindow: (UIWindow) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.onWindow = onWindow
        probe.onDetach = onDetach
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onWindow = onWindow
    }

    static func dismantleUIView(_ probe: Probe, coordinator: ()) {
        probe.onDetach()
    }

    final class Probe: UIView {
        var onDetach: () -> Void = {}
        var onWindow: (UIWindow) -> Void = { _ in }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
