import SwiftUI
import UIKit

/// Keeps the panel perfectly still under your finger.
///
/// The system's sheets respond to touch in two ways. Their Liquid Glass is interactive,
/// so while you drag, a light sheen spreads across it; and the sheet itself flexes,
/// swelling a few points and brightening as soon as a finger rests on it. Both lift
/// every gray in the panel and make the text look brighter, then let go again, so the
/// panel seemed to shift and change colour on its way up. The panel has its own solid
/// backdrop and its own feel when dragged, so it opts out of both:
///
/// - each of its heights uses glass that doesn't react to touch (public API, iOS 26.1
///   and later; on 26.0 only the next point applies), and
/// - the sheet's flex response is removed. UIKit doesn't offer a switch for it, so this
///   looks the interaction up by name; if a later iOS renames it, nothing breaks and
///   the panel simply flexes again.
///
/// SwiftUI hands the sheet new heights whenever the measured ones change
/// (`PanelModel.detentGeneration`) and whenever dragging switches between resizing and
/// scrolling (opening search or a street, say), and the sheet may rebuild its chrome when
/// it settles at another height or the appearance changes, so this runs again on each of
/// those. It only touches what isn't set yet, so running it again costs next to nothing.
struct PanelSheetGlass: UIViewRepresentable {
    var generation: Int
    /// The height the panel rests at.
    var size: PanelModel.Size
    var peekHeight: CGFloat
    /// Whether dragging the content resizes the panel or scrolls it.
    var resizes: Bool
    var colorScheme: ColorScheme

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.peekHeight = peekHeight
        probe.update(size: size)
    }

    final class Probe: UIView {
        private var lastSize: PanelModel.Size?
        var peekHeight: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            // UIKit can lay out the capsule one frame before SwiftUI reports
            // the new selection. Catch the landing in that first layout.
            if lastSize != .peek, bounds.height <= peekHeight + 1, let sheet {
                softenLanding(in: sheet)
            }
        }

        func update(size: PanelModel.Size) {
            let collapsing = lastSize != nil && lastSize != .peek && size == .peek
            lastSize = size
            // Catch a release in this transaction, before the first frame.
            // SwiftUI can also install the spring during the ensuing layout.
            if collapsing, let sheet { softenLanding(in: sheet) }
            apply(collapsing: collapsing)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// After SwiftUI has handed the sheet its heights for this update.
        func apply(collapsing: Bool = false) {
            Task { @MainActor [weak self] in
                guard let sheet = self?.sheet else { return }
                if collapsing, self?.lastSize == .peek {
                    self?.softenLanding(in: sheet)
                }
                if #available(iOS 26.1, *) {
                    var changed = false
                    for detent in sheet.detents {
                        if let glass = detent.backgroundEffect as? UIGlassEffect, !glass.isInteractive { continue }
                        let glass = UIGlassEffect(style: .regular)
                        glass.isInteractive = false
                        detent.backgroundEffect = glass
                        changed = true
                    }
                    // The effect is only read when the sheet looks at its heights again.
                    if changed { sheet.invalidateDetents() }
                }
                var view = sheet.presentedView
                while let current = view, current !== sheet.containerView {
                    for interaction in current.interactions
                    where String(describing: type(of: interaction)).hasSuffix("FlexInteraction") {
                        current.removeInteraction(interaction)
                    }
                    view = current.superview
                }
            }
        }

        // UIKit carries release velocity into the height spring. On a short
        // remaining trip it can overshoot by half the capsule's height. Keep
        // the system spring and its timing, limiting just the excess velocity.
        private func softenLanding(in sheet: UISheetPresentationController) {
            guard let view = sheet.presentedView, let container = sheet.containerView,
                  !UIAccessibility.isReduceMotionEnabled else { return }
            // Past the collapsed height UIKit can spring just the wrapper's
            // position back, with a negative velocity and no resize at all.
            Self.limitLandingVelocity(on: view.layer, upTo: container.layer)
        }

        static func limitLandingVelocity(on layer: CALayer, upTo container: CALayer? = nil) {
            // Normalized velocity is measured in remaining distances per second.
            // Ten matches a gentle release on the sheet's native spring.
            let limit: CGFloat = 10
            var root = layer
            var motion: [CASpringAnimation] = []
            while true {
                for key in root.animationKeys() ?? [] {
                    guard let spring = root.animation(forKey: key) as? CASpringAnimation,
                          spring.isAdditive, abs(spring.initialVelocity) > limit,
                          spring.keyPath == "position" || spring.keyPath == "bounds.size" || spring.keyPath == "transform"
                    else { continue }
                    motion.append(spring)
                }
                if root.superlayer === container { break }
                guard let parent = root.superlayer else { return }
                root = parent
            }
            guard !motion.isEmpty else { return }

            // The clipping mask, background and content resize independently.
            // Keep their matching springs together, leaving other effects alone.
            func visit(_ layer: CALayer) {
                for key in layer.animationKeys() ?? [] {
                    guard let spring = layer.animation(forKey: key) as? CASpringAnimation,
                          motion.contains(where: { $0.duration == spring.duration && $0.initialVelocity == spring.initialVelocity }),
                          let adjusted = spring.copy() as? CASpringAnimation else { continue }
                    adjusted.initialVelocity = spring.initialVelocity < 0 ? -limit : limit
                    layer.add(adjusted, forKey: key)
                }
                if let mask = layer.mask { visit(mask) }
                for child in layer.sublayers ?? [] { visit(child) }
            }
            visit(root)
        }

        /// The sheet this view is presented in.
        private var sheet: UISheetPresentationController? {
            var responder: UIResponder? = self
            while let next = responder, !(next is UIViewController) { responder = next.next }
            var controller = responder as? UIViewController
            while let current = controller {
                if current.presentingViewController != nil, let sheet = current.sheetPresentationController {
                    return sheet
                }
                controller = current.parent
            }
            return nil
        }
    }
}
