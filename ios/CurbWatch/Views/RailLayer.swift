import SwiftUI
import UIKit

/// Keep the map interactive between the two glass buttons.
struct MapButtonFrames: Equatable {
    private static let spacing: CGFloat = 10
    let profile: CGRect
    var report: CGRect { profile.offsetBy(dx: 0, dy: profile.height + Self.spacing) }

    init(profile: CGRect = .zero, railTop: CGFloat = .infinity) {
        // In short landscape windows, move the pair beside the navigation rail.
        let besideRail = profile.maxY + profile.height + 2 * Self.spacing > railTop
        self.profile = besideRail ? profile.offsetBy(dx: -PanelRail.width - Self.spacing, dy: 0) : profile
    }

    func contains(_ point: CGPoint) -> Bool {
        profile.contains(point) || report.contains(point)
    }
}

/// The rail and map buttons float above the sheet, including when it fills the display.
///
/// When the sheet settles at a new height it lays its content out at that height in one
/// step and lets the system animate the sheet itself, so anything inside it that should
/// stay put on screen, like a rail pinned to the panel's bottom corner, jumps or comes
/// apart for a few frames. Up here the rail never moves: it sits in the screen's
/// bottom-trailing corner, on the panel along the bottom of a narrow screen and on the
/// map beside the panel on a wide one. Touches anywhere else fall through to the app.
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
    let onReport: () -> Void
    let onSettings: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let screen = ScreenLayout(proxy)
            let frame = railFrame(on: screen)
            let opacity = visibility(below: frame)
            let buttons = panel.mapButtons
            let button = buttons.profile
            ZStack(alignment: .topLeading) {
                Color.clear
                if let frame {
                    PanelRail(model: model, panel: panel, onLocate: onLocate)
                        .opacity(opacity)
                        .animation(.smooth(duration: 0.25), value: panel.size == .peek)
                        .offset(x: frame.minX, y: frame.minY)
                }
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

                    Button(action: onReport) {
                        Image(systemName: "ladybug.fill")
                            .font(.system(size: (button.width - 4) / 2, weight: .semibold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                            .frame(width: button.width, height: button.height)
                            .contentShape(.circle)
                    }
                    .buttonStyle(MapGlassStyle(pull: .zero))
                    .accessibilityLabel("Report a bug")
                    .offset(x: buttons.report.minX, y: buttons.report.minY)
                }
            }
            .onChange(of: buttons, initial: true) { _, frames in
                overlay.mapButtons = frames
            }
            // Lay out in window coordinates, the same ones the panel reports.
            .ignoresSafeArea()
            .onChange(of: opacity > 0.3 ? frame ?? .null : .null, initial: true) { _, area in
                overlay.touchArea = area
            }
            // The system adds the sheet to the window after the app's own view; once the
            // panel has settled, make sure the rail is above it.
            .onChange(of: frame, initial: true) { overlay.raise() }
            .onChange(of: panel.hasRail) { overlay.raise() }
            .onChange(of: panel.size) { overlay.raise() }
        }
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

    /// Where the rail sits in window coordinates, once the panel has a width.
    private func railFrame(on screen: ScreenLayout) -> CGRect? {
        let size = CGSize(width: PanelRail.width, height: PanelRail.height)
        if panel.hasRail {
            // The 18 Pro can report a content height that never matches the medium
            // detent exactly. Use the floating sheet's edge until a rest sample arrives.
            let trailing = panel.trailingEdge > 0 ? panel.trailingEdge : panel.placement.maxX
            guard trailing > 0 else { return nil }
            let bottom = panel.restingBottom > 0 ? panel.restingBottom : screen.window.height - 8
            let inset = PanelMetrics.cornerInset
            return CGRect(
                origin: CGPoint(x: trailing - inset - size.width, y: bottom - inset - size.height),
                size: size
            )
        }
        return CGRect(
            origin: CGPoint(
                x: screen.window.width - screen.railTrailing - size.width,
                y: screen.window.height - screen.railBottom - size.height
            ),
            size: size
        )
    }

    /// On the panel, the rail fades as the panel's header closes in on it, and hides
    /// while the panel is collapsed. On the map it's always there.
    private func visibility(below frame: CGRect?) -> Double {
        guard panel.hasRail else { return 1 }
        guard let frame, panel.size != .peek else { return 0 }
        let room = frame.minY - (panel.liveTop + panel.headerHeight)
        // At rest the five-button rail fills the room below the header to within a few
        // points; it stays fully opaque there and is gone once the header covers 24 points of it.
        return min(1, max(0, (room + 24) / 30))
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

    func detach() {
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

/// Only the map buttons and rail intercept touches.
private final class PassthroughView: UIView {
    var touchArea: CGRect = .null
    var mapButtons = MapButtonFrames()

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        (mapButtons.contains(point) || touchArea.contains(point)) ? super.hitTest(point, with: event) : nil
    }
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
