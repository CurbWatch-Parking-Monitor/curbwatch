import SwiftUI
import UIKit

/// Both charts keep their selection. The surrounding stack gets the actual height
/// of the transition, so the history card and everything below it move together.
struct RiskChartPager<Today: View, Week: View>: View {
    @Binding var showsWeek: Bool
    @ViewBuilder let today: Today
    @ViewBuilder let week: Week

    @Environment(\.isPanelFull) private var isFull
    @Environment(FirstRunTour.self) private var tour: FirstRunTour?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var todaySize = CGSize.zero
    @State private var weekHeight: CGFloat = 0
    @State private var drag: CGFloat?

    var body: some View {
        let progress = drag ?? (showsWeek ? 1 : 0)
        let width = todaySize.width
        let height = ChartSlide.height(today: todaySize.height, week: weekHeight, progress: progress)
        let distance = width + 12
        ZStack(alignment: .topLeading) {
            today
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self, of: \.size) { todaySize = $0 }
                .scaleEffect(scale(for: todaySize.height, in: height), anchor: .topTrailing)
                .offset(x: reduceMotion ? 0 : -progress * distance)
                .opacity(reduceMotion ? 1 - progress : (progress == 1 ? 0 : 1))
                .accessibilityHidden(showsWeek)
                .allowsHitTesting(!showsWeek)
            week
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { weekHeight = $0 }
                .scaleEffect(scale(for: weekHeight, in: height), anchor: .topLeading)
                .offset(x: reduceMotion ? 0 : (1 - progress) * distance)
                .opacity(reduceMotion ? progress : (progress == 0 ? 0 : 1))
                .accessibilityHidden(!showsWeek)
                .allowsHitTesting(showsWeek)
        }
        .frame(height: height, alignment: .top)
        // Keep the time capsule's lift and shadow clear of the horizontal mask.
        .padding(.vertical, 10)
        .clipped()
        .padding(.vertical, -10)
        .animation(settle, value: showsWeek)
        // Include the gutter so the gesture can start just outside the last bar.
        .padding(.horizontal, ChartSlide.gutter)
        .contentShape(.rect)
        .gesture(ChartEdgePan(width: width, showsWeek: showsWeek, enabled: isFull && tour?.isSpotlit != true) { translation in
            drag = ChartSlide.progress(fromWeek: showsWeek, translation: translation, width: width)
        } ended: { translation, velocity in
            let projected = ChartSlide.progress(fromWeek: showsWeek, translation: translation + velocity * 0.16, width: width)
            withAnimation(settle) {
                if projected >= 0.5 && !showsWeek { Analytics.shared.record("history_explored", ["mode": "weekday"]) }
                showsWeek = projected >= 0.5
                drag = nil
            }
        })
        .padding(.horizontal, -ChartSlide.gutter)
        .onChange(of: isFull) { drag = nil }
    }

    private var settle: Animation { reduceMotion ? .easeOut(duration: 0.16) : .smooth(duration: 0.32) }

    /// The incoming card grows to full size as space opens up. Neither chart
    /// has to reflow its labels or draw underneath the following row.
    private func scale(for natural: CGFloat, in height: CGFloat?) -> CGFloat {
        guard let height, natural > 0 else { return 1 }
        return min(1, height / natural)
    }
}

enum ChartSlide {
    static let gutter: CGFloat = 10

    static func progress(fromWeek: Bool, translation: CGFloat, width: CGFloat) -> CGFloat {
        min(1, max(0, (fromWeek ? 1 : 0) - translation / max(1, width)))
    }

    static func height(today: CGFloat, week: CGFloat, progress: CGFloat) -> CGFloat? {
        guard today > 0, week > 0 else { return nil }
        // Make room early and ease into place before the taller page finishes sliding in.
        let t = min(1, (week >= today ? progress : 1 - progress) / 0.75)
        return min(today, week) + abs(week - today) * t * t * (3 - 2 * t)
    }

    static func canStart(x: CGFloat, width: CGFloat, velocity: CGPoint, fromWeek: Bool) -> Bool {
        let inward = fromWeek ? velocity.x : -velocity.x
        let fromEdge = fromWeek ? x : width - x
        return width > 0 && fromEdge >= -gutter && fromEdge <= 12 && inward > abs(velocity.y) * 1.25
    }
}

/// Decide once using the touch-down point. Crossing the edge during an hour
/// scrub can never switch pages. Taps, including 11 PM, still reach the chart.
private struct ChartEdgePan: UIGestureRecognizerRepresentable {
    let width: CGFloat
    let showsWeek: Bool
    let enabled: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(converter: converter)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.width = width
        context.coordinator.fromWeek = showsWeek
        pan.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: changed(delta)
        case .ended: ended(delta, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var width: CGFloat = 0
        var fromWeek = false
        private var downX: CGFloat = 0

        init(converter: CoordinateSpaceConverter) { self.converter = converter }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            downX = touch.location(in: recognizer.view).x
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            // UIKit can reset translation when the pan crosses its recognition threshold.
            let travel = pan.location(in: pan.view).x - downX
            let start = converter.localLocation.x - travel - ChartSlide.gutter
            return ChartSlide.canStart(x: start, width: width, velocity: pan.velocity(in: pan.view), fromWeek: fromWeek)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}
