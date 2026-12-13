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
    /// Whether dragging the content resizes the panel or scrolls it.
    var resizes: Bool
    var colorScheme: ColorScheme

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.apply()
    }

    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// After SwiftUI has handed the sheet its heights for this update.
        func apply() {
            Task { @MainActor [weak self] in
                guard let sheet = self?.sheet else { return }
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
