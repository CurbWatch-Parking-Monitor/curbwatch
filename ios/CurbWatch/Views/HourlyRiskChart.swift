import Charts
import SwiftUI
import UIKit

/// Chance of a ticket in each hour of today, with the hours of your stay lit up.
///
/// Slide a finger along the chart to move the line from now to any hour and read
/// that hour's record above the bars. Only a sideways drag moves the line, so an
/// up-or-down drag that starts on the chart still scrolls or moves the panel.
struct HourlyRiskChart: View {
    let points: [RiskModel.HourRisk]
    /// Hours since midnight, e.g. 14.5 for 2:30 PM.
    let now: Double
    let clock: CityClock

    /// The hour picked by sliding or tapping; nil follows the current hour.
    @State private var selected: Int?
    @State private var isScrubbing = false

    private var nowHour: Int { min(23, max(0, Int(now))) }
    private var shownHour: Int { selected ?? nowHour }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            readout
            chart
        }
        .sensoryFeedback(.selection, trigger: selected) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hour by hour chance of a ticket today")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Swipe up or down to move between hours.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selected = min(23, shownHour + 1)
            case .decrement: selected = max(0, shownHour - 1)
            @unknown default: break
            }
        }
    }

    // MARK: - Readout

    /// The picked hour's record: always two lines of a fixed height, so the chart
    /// and everything below it never move while you slide along it.
    private var readout: some View {
        let point = points.first { $0.hour == shownHour }
        let chance = point?.chance ?? 0
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                OneLine(font: .subheadline.weight(.semibold)) {
                    HStack(spacing: 6) {
                        Text(hourRange(shownHour))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(shownHour)))
                        if shownHour == nowHour {
                            Text("Now")
                                .font(.caption2.weight(.bold))
                                .textCase(.uppercase)
                                .foregroundStyle(.tint)
                        }
                    }
                }
                OneLine(font: .footnote, lines: 2) {
                    Text(record(point))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if selected != nil, shownHour != nowHour, !isScrubbing {
                Button("Now") {
                    withAnimation(.snappy(duration: 0.25)) { selected = nil }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.soft(.mini))
                .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
            Text(chance.percentText)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(point?.level.color ?? .secondary)
                .contentTransition(.numericText(value: chance))
        }
        // Quick, so the digits keep up with a finger sliding across the hours.
        .animation(.snappy(duration: 0.12), value: shownHour)
        .animation(.snappy(duration: 0.2), value: isScrubbing)
    }

    // MARK: - Chart

    private var chart: some View {
        let lineHour = selected.map(Double.init) ?? now
        return Chart {
            ForEach(points) { point in
                BarMark(
                    x: .value("Hour", point.hour),
                    y: .value("Chance", max(point.chance, yMax * 0.025)),
                    width: .fixed(7)
                )
                .foregroundStyle(barStyle(point))
                .cornerRadius(3.5)
            }
            RuleMark(x: .value("Hour", lineHour))
                .foregroundStyle(Color.primary.opacity(selected == nil ? 0.55 : 0.85))
                .lineStyle(StrokeStyle(lineWidth: selected == nil ? 1.2 : 2, lineCap: .round, dash: selected == nil ? [3, 3] : []))
        }
        .chartXScale(domain: -0.5...23.5)
        .chartYScale(domain: 0...yMax)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel {
                    if let hour = value.as(Int.self) { Text(label(for: hour)) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                let plot = proxy.plotFrame.map { geometry[$0] } ?? .zero
                Rectangle()
                    .fill(.clear)
                    .contentShape(.rect)
                    .gesture(SidewaysDrag { x in
                        isScrubbing = true
                        select(proxy.value(atX: x - plot.minX, as: Double.self))
                    } onEnd: {
                        isScrubbing = false
                    })
                    .onTapGesture { location in
                        withAnimation(.snappy(duration: 0.12)) {
                            select(proxy.value(atX: location.x - plot.minX, as: Double.self))
                        }
                    }
            }
        }
        .frame(height: 86)
    }

    private func select(_ value: Double?) {
        guard let value else { return }
        let hour = min(23, max(0, Int(value.rounded())))
        if hour != selected { selected = hour }
    }

    /// Stay hours in their level's colour, others muted. While an hour is picked, it
    /// takes its colour too.
    private func barStyle(_ point: RiskModel.HourRisk) -> Color {
        if point.hour == selected { return point.level.color }
        return point.isInStay ? point.level.color : Color.secondary.opacity(0.3)
    }

    /// Scale to the day's busiest hour so quiet days still show their shape, but never
    /// so far that a 5% hour looks like a tall bar.
    private var yMax: Double {
        max(0.25, (points.map(\.chance).max() ?? 0) * 1.1)
    }

    // MARK: - Text

    private func date(for hour: Int) -> Date {
        let day = clock.calendar.startOfDay(for: .now)
        return clock.calendar.date(byAdding: .hour, value: hour, to: day) ?? day
    }

    private func label(for hour: Int) -> String {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = clock.calendar.timeZone
        return date(for: hour).formatted(style)
    }

    /// "4 – 5 PM".
    private func hourRange(_ hour: Int) -> String {
        let start = date(for: hour)
        let end = clock.calendar.date(byAdding: .hour, value: 1, to: start) ?? start
        return (start..<end).formatted(Date.IntervalFormatStyle(timeZone: clock.calendar.timeZone).hour())
    }

    /// "Ticketed on 2 of the last 52 Saturdays".
    private func record(_ point: RiskModel.HourRisk?) -> String {
        guard let result = point?.result else { return String(localized: "No record for this hour") }
        let days = clock.weekdayName(result.window.weekday) + "s"
        if result.ticketedDays == 0 {
            return String(localized: "No tickets on any of the last \(result.comparableDays) \(days)")
        }
        return String(localized: "Ticketed on \(result.ticketedDays) of the last \(result.comparableDays) \(days)")
    }

    private var accessibilityValue: String {
        let point = points.first { $0.hour == shownHour }
        return "\(hourRange(shownHour)), \((point?.chance ?? 0).percentText). \(record(point))."
    }
}

/// Text that always keeps the height of `lines` lines of `font`, so the readout never
/// changes height as you slide: text too long for the width shrinks a little to fit,
/// and shorter text leaves the rest of the space empty. At accessibility text sizes
/// the text wraps as far as it needs to instead.
private struct OneLine<Content: View>: View {
    let font: Font
    var lines = 1
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(verbatim: Array(repeating: " ", count: lines).joined(separator: "\n"))
                .font(font)
                .lineLimit(lines, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .overlay(alignment: .topLeading) {
                    content
                        .lineLimit(lines)
                        .minimumScaleFactor(0.8)
                }
        }
    }
}

/// A drag that only starts when it heads sideways, so vertical drags that start
/// on the chart still go to the scroll view and the panel.
private struct SidewaysDrag: UIGestureRecognizerRepresentable {
    let onChange: (CGFloat) -> Void
    let onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChange(context.converter.localLocation.x)
        case .ended, .cancelled, .failed:
            onEnd()
        default:
            break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}
