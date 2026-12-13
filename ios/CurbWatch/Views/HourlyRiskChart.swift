import SwiftUI
import UIKit

/// Chance of a ticket in each hour of today, drawn along a little ruler of the day,
/// with the hours of your stay marked on it.
///
/// Slide a finger along the chart to move a knob from now to any hour and read that
/// hour's record above the bars. The bars under your finger swell a little, like a
/// lens passing over them, and the knob clicks from hour to hour. Only a sideways
/// drag moves it, so an up-or-down drag that starts on the chart still scrolls or
/// moves the panel.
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
            HourRuler(
                points: points, now: now, clock: clock,
                selected: $selected, isScrubbing: $isScrubbing
            )
            // Past this, "12 AM" and "6 AM" would run into each other.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .sensoryFeedback(.selection, trigger: selected) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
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

    /// The picked hour, its chance and its record, at a fixed height so the chart and
    /// everything below it never move while you slide along it. The record has the
    /// whole width to itself, so it stays on one line whether or not Now is showing.
    private var readout: some View {
        let point = points.first { $0.hour == shownHour }
        let chance = point?.chance ?? 0
        let percent = Text(chance.percentText)
            .font(.title3.weight(.bold))
            .monospacedDigit()
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 12) {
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
                percent
                    .foregroundStyle(point?.level.color ?? .secondary)
                    .contentTransition(.numericText(value: chance))
            }
            // Floats beside the chance rather than taking room, so it never moves a thing.
            .overlay(alignment: .trailing) {
                HStack(spacing: 12) {
                    if selected != nil, shownHour != nowHour, !isScrubbing {
                        Button("Now") {
                            withAnimation(.snappy(duration: 0.25)) { selected = nil }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.soft(.mini))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                    percent.hidden()
                }
            }
            OneLine(font: .footnote) {
                Text(record(point))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        // Quick, so the digits keep up with a finger sliding across the hours.
        .animation(.snappy(duration: 0.12), value: shownHour)
        .animation(.snappy(duration: 0.2), value: isScrubbing)
    }

    // MARK: - Text

    /// "4 – 5 PM", "11 PM – 12 AM".
    private func hourRange(_ hour: Int) -> String {
        let start = clock.date(forHour: hour)
        let end = clock.calendar.date(byAdding: .hour, value: 1, to: start) ?? start
        return clock.hourRangeText(start..<end)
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

    /// The hours of the stay that fall today, when some hours are highlighted.
    private var stay: ClosedRange<Int>? {
        let hours = points.lazy.filter(\.isInStay).map(\.hour)
        guard let first = hours.min(), let last = hours.max() else { return nil }
        return first...last
    }

    /// Names the stay too, so VoiceOver hears which hours are marked.
    private var accessibilityLabel: String {
        guard let stay else { return String(localized: "Hour by hour chance of a ticket today") }
        return String(localized: "Hour by hour chance of a ticket today. Your stay, \(stayText(stay)), is marked.")
    }

    /// "1 – 4 PM", or "from 8 PM" for a stay that runs to midnight, since the chart
    /// can't tell whether it carries on into tomorrow.
    private func stayText(_ stay: ClosedRange<Int>) -> String {
        if stay.upperBound == 23 { return String(localized: "from \(clock.hourLabel(stay.lowerBound))") }
        let start = clock.date(forHour: stay.lowerBound)
        let end = clock.calendar.date(byAdding: .hour, value: stay.count, to: start) ?? start
        return clock.hourRangeText(start..<end)
    }

    /// "7 – 8 PM, now, during your stay, 4%. Ticketed on 2 of the last 52 Saturdays."
    private var accessibilityValue: String {
        let point = points.first { $0.hour == shownHour }
        var hour = hourRange(shownHour)
        if shownHour == nowHour { hour += ", " + String(localized: "now") }
        if point?.isInStay == true { hour += ", " + String(localized: "during your stay") }
        return "\(hour), \((point?.chance ?? 0).percentText). \(record(point))."
    }
}

// MARK: - Ruler

/// The bars on a ruler of the day: a tick at every hour, a longer one every six
/// hours, the stay as a tinted band between two coloured ticks, now as a blue dot
/// on the ruler, and, once an hour is picked, a knob riding on top of its bar.
///
/// Everything that follows the finger frame by frame (the lens) lives in
/// `RulerBars`; the band, labels and knob only change when the hour does, so a
/// slide redraws the bars and ticks and nothing else.
private struct HourRuler: View {
    let points: [RiskModel.HourRisk]
    let now: Double
    let clock: CityClock
    @Binding var selected: Int?
    @Binding var isScrubbing: Bool

    /// Where the finger is while sliding. Only the bars read it, so only they redraw
    /// as the finger moves; everything else waits for the hour to change.
    @State private var lens = LensTracker()
    /// How strongly the lens swells the bars: 1 while a finger slides, easing back
    /// to 0 after it lifts. Always 0 with Reduce Motion.
    @State private var lensAmount: Double = 0
    /// Bumped to ripple the now dot once: when the chart appears and when it
    /// goes back to following now.
    @State private var nowPing = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room above the bars for the "Your stay" tag and the hour chip.
    @ScaledMetric(relativeTo: .caption2) private var lane: CGFloat = 15
    /// Room for a line of hour labels under the row of ticks.
    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 13.5

    private var ruler: CGFloat { RulerMetrics.tickRow + labelHeight }
    /// The whole ruler is 98 pt tall at the default text size, 12 more than the
    /// chart it replaces, and stays 98 up to the largest standard text size: bigger
    /// labels take their room from the bars. Only at accessibility sizes, where the
    /// bars reach their floor, does it grow, by 4 pt at the most (its text stops
    /// growing at the first accessibility size).
    private var plot: CGFloat { max(40, 98 - lane - ruler) }

    private var nowHour: Int { min(23, max(0, Int(now))) }

    var body: some View {
        GeometryReader { proxy in
            let metrics = RulerMetrics(width: proxy.size.width, lane: lane, plot: plot, ruler: ruler, yMax: yMax)
            ZStack(alignment: .topLeading) {
                RulerBackdrop(
                    points: points, metrics: metrics, now: now, clock: clock,
                    isFollowingNow: selected == nil, isScrubbing: isScrubbing, ping: nowPing
                )
                RulerBars(
                    points: points, metrics: metrics, litHour: selected ?? nowHour, nowHour: nowHour,
                    lens: lens, lensAmount: lensAmount
                )
                RulerKnob(
                    point: selected.flatMap { hour in points.first { $0.hour == hour } },
                    metrics: metrics, clock: clock, isScrubbing: isScrubbing
                )
                Rectangle()
                    .fill(.clear)
                    .contentShape(.rect)
                    .gesture(SidewaysDrag { x in
                        slide(to: x, in: metrics)
                    } onEnd: {
                        endSlide()
                    })
                    .onTapGesture { location in
                        withAnimation(.snappy(duration: 0.12)) {
                            select(metrics.time(atX: location.x))
                        }
                    }
            }
        }
        .frame(height: lane + plot + ruler)
        .onAppear { if !reduceMotion { nowPing += 1 } }
        .onChange(of: selected) { old, new in
            if old != nil, new == nil, !reduceMotion { nowPing += 1 }
        }
    }

    private func slide(to x: CGFloat, in metrics: RulerMetrics) {
        let time = min(24, max(0, metrics.time(atX: x)))
        if !isScrubbing {
            isScrubbing = true
            if !reduceMotion {
                withAnimation(.snappy(duration: 0.22)) { lensAmount = 1 }
            }
        }
        lens.time = time
        select(time)
    }

    private func endSlide() {
        isScrubbing = false
        withAnimation(.smooth(duration: 0.45)) { lensAmount = 0 }
    }

    private func select(_ time: Double) {
        let hour = min(23, max(0, Int(time.rounded(.down))))
        if hour != selected { selected = hour }
    }

    /// Scale to the day's busiest hour so quiet days still show their shape, but never
    /// so far that a 5% hour looks like a tall bar. The headroom keeps the knob on the
    /// tallest bar clear of the hour chip above it.
    private var yMax: Double {
        max(0.25, (points.map(\.chance).max() ?? 0) * 1.1)
    }
}

/// Where things go on the ruler. Hour `h`'s bar fills the slot from `h` to `h + 1`,
/// so times of day (now, the stay's ends, the ticks) land where they really are.
private struct RulerMetrics: Equatable {
    var width: CGFloat
    var lane: CGFloat
    var plot: CGFloat
    var ruler: CGFloat
    var yMax: Double

    static let barWidth: CGFloat = 7
    /// How much wider the bar right under the finger gets.
    static let lensSwell: CGFloat = 4
    /// Hours with no tickets still show as a short dash.
    static let stub: CGFloat = 3

    var slot: CGFloat { width / 24 }
    /// Where the bars stand.
    var baseline: CGFloat { lane + plot }
    /// The row of ticks just under the bars, above the hour labels.
    static let tickRow: CGFloat = 7

    /// A time of day, e.g. 14.5 for 2:30 PM.
    func x(time: Double) -> CGFloat { CGFloat(time) * slot }
    func time(atX x: CGFloat) -> Double { Double(x / max(slot, 1)) }
    func center(of hour: Int) -> CGFloat { x(time: Double(hour) + 0.5) }

    func barHeight(_ chance: Double) -> CGFloat {
        max(Self.stub, plot * CGFloat(min(1, chance / yMax)))
    }

    /// How much of the lens reaches something `distance` hours from the finger: all
    /// of it right underneath, two thirds an hour away, a third an hour and a half
    /// away, almost none three hours away.
    static func lens(_ distance: Double, amount: Double) -> Double {
        guard amount > 0 else { return 0 }
        let spread = distance / 1.5
        return amount * exp(-spread * spread)
    }
}

/// The bars and the ticks under them: the only part that changes every frame of a
/// slide. Plain capsules and gradients, no blur or offscreen passes.
///
/// The lens's strength is animated here, as data, so it eases in and out smoothly
/// even while the finger moves it every frame.
@Animatable
private struct RulerBars: View {
    @AnimatableIgnored var points: [RiskModel.HourRisk]
    @AnimatableIgnored var metrics: RulerMetrics
    /// The hour the readout shows: picked, or the current one.
    @AnimatableIgnored var litHour: Int
    @AnimatableIgnored var nowHour: Int
    /// Read in `body`, so a finger moving within an hour redraws these and no more.
    @AnimatableIgnored var lens: LensTracker
    var lensAmount: Double

    @AnimatableIgnored @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0...24, id: \.self) { tick in
                tickMark(tick)
            }
            ForEach(points) { point in
                bar(point)
            }
        }
    }

    /// Short ticks every hour, growing a little under the lens, and long ones every
    /// six hours that run down beside their labels, like a tape measure.
    private func tickMark(_ tick: Int) -> some View {
        let lens = RulerMetrics.lens(Double(tick) - self.lens.time, amount: lensAmount)
        let isMajor = tick % 6 == 0
        let length = isMajor ? metrics.ruler - 4 : 3 + 2 * lens
        let x = min(max(metrics.x(time: Double(tick)), 0.5), metrics.width - 0.5)
        return Capsule()
            .fill(Color.primary.opacity((isMajor ? 0.28 : 0.16) + 0.3 * lens))
            .frame(width: 1, height: length)
            .position(x: x, y: metrics.baseline + 2 + length / 2)
    }

    /// Each hour's capsule: in its level's colour for the stay and the hour on show, a
    /// quiet grey for the rest. Under the lens a bar widens and firms up, and past
    /// hours come back to full strength.
    private func bar(_ point: RiskModel.HourRisk) -> some View {
        let lens = RulerMetrics.lens(Double(point.hour) + 0.5 - self.lens.time, amount: lensAmount)
        let height = metrics.barHeight(point.chance)
        let isLit = point.hour == litHour || point.isInStay
        let isPast = point.hour < nowHour && point.hour != litHour
        let colors: [Color]
        if isLit {
            colors = litColors(point.level)
        } else {
            let quiet = (colorScheme == .dark ? 0.3 : 0.2) + 0.1 * lens
            colors = [Color.primary.opacity(quiet), Color.primary.opacity(quiet * 0.6)]
        }
        return Capsule()
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .frame(width: RulerMetrics.barWidth + RulerMetrics.lensSwell * lens, height: height)
            .opacity(isPast ? 0.6 + 0.4 * lens : 1)
            .position(x: metrics.center(of: point.hour), y: metrics.baseline - height / 2)
    }

    /// The level's colour, softening toward the ruler on a light panel and catching a
    /// little light at the top on a dark one, where fading it would turn amber brown.
    /// Opaque mixes rather than transparency, so the map under the glass can't tint it.
    private func litColors(_ level: RiskLevel) -> [Color] {
        let color = level.color
        return colorScheme == .dark
            ? [color.mix(with: .white, by: 0.2), color]
            : [color, color.mix(with: .white, by: 0.4)]
    }
}

/// Where the finger is along the day while it slides, in hours since midnight.
@MainActor @Observable
private final class LensTracker {
    var time: Double

    init(time: Double = 0) {
        self.time = time
    }
}

/// What sits behind the bars and only changes with the hour: the stay band and its
/// tag, the hour labels, and now.
private struct RulerBackdrop: View {
    let points: [RiskModel.HourRisk]
    let metrics: RulerMetrics
    let now: Double
    let clock: CityClock
    let isFollowingNow: Bool
    let isScrubbing: Bool
    let ping: Int

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let stay {
                stayBand(stay)
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text(clock.hourLabel(hour))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(height: metrics.ruler - RulerMetrics.tickRow, alignment: .bottom)
                    .offset(x: metrics.x(time: Double(hour)) + 4, y: metrics.baseline + RulerMetrics.tickRow)
            }
            nowMarker
        }
    }

    // MARK: Stay

    private struct Stay {
        let first: Int
        let last: Int
        /// Blue like now and "You're on": the band says whose hours these are and
        /// leaves the risk colours to the bars.
        let color = Color.accentColor
    }

    /// The hours of the stay that fall today.
    private var stay: Stay? {
        let hours = points.filter(\.isInStay)
        guard let first = hours.first?.hour, let last = hours.last?.hour else { return nil }
        return Stay(first: first, last: last)
    }

    private func stayBand(_ stay: Stay) -> some View {
        let start = metrics.x(time: Double(stay.first))
        let end = metrics.x(time: Double(stay.last + 1))
        let tickLength = RulerMetrics.tickRow + 1
        let strength = colorScheme == .dark ? 0.2 : 0.14
        return ZStack(alignment: .topLeading) {
            // A soft wash that deepens toward the ruler.
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(LinearGradient(
                    colors: [stay.color.opacity(0.02), stay.color.opacity(strength)],
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(width: max(0, end - start - 2), height: metrics.plot + 2)
                .position(x: (start + end) / 2, y: metrics.lane + metrics.plot / 2 + 1)
            // Start and end ticks on the ruler, like the jaws of a caliper. A stay that
            // runs to midnight may carry on into tomorrow, so it gets no end tick.
            ForEach(stay.last == 23 ? [start] : [start, end], id: \.self) { x in
                Capsule()
                    .fill(stay.color)
                    .frame(width: 1.5, height: tickLength)
                    .position(
                        x: min(max(x, 0.75), metrics.width - 0.75),
                        y: metrics.baseline + tickLength / 2
                    )
            }
            Text("Your stay")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(stay.color.mix(with: .primary, by: colorScheme == .dark ? 0.15 : 0.35))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(stay.color.opacity(colorScheme == .dark ? 0.2 : 0.14), in: .capsule)
                .placed(leadingAt: start + 1, within: metrics.width)
                .frame(height: metrics.lane - 1, alignment: .bottom)
                // Steps aside for the hour chip while a finger slides.
                .opacity(isScrubbing ? 0 : 1)
                .animation(.snappy(duration: 0.2), value: isScrubbing)
        }
    }

    // MARK: Now

    /// A blue dot on the ruler at the current time, and, while the chart follows
    /// now, a dashed line up from it.
    private var nowMarker: some View {
        let x = metrics.x(time: min(24, max(0, now)))
        let y = metrics.baseline + 1 + RulerMetrics.tickRow / 2
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: x, y: metrics.lane))
                path.addLine(to: CGPoint(x: x, y: metrics.baseline))
            }
            .stroke(Color.primary.opacity(0.4), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
            .opacity(isFollowingNow ? 1 : 0)
            .animation(.snappy(duration: 0.25), value: isFollowingNow)

            Circle()
                .stroke(.tint, lineWidth: 1.5)
                .frame(width: 6, height: 6)
                .keyframeAnimator(initialValue: 1.0, trigger: ping) { ring, progress in
                    ring
                        .scaleEffect(1 + 1.7 * progress)
                        .opacity(0.7 * (1 - progress))
                } keyframes: { _ in
                    MoveKeyframe(0.0)
                    LinearKeyframe(1.0, duration: 1.1, timingCurve: .easeOut)
                    MoveKeyframe(0.0)
                    LinearKeyframe(1.0, duration: 1.1, timingCurve: .easeOut)
                }
                .position(x: x, y: y)
            Circle()
                .fill(.tint)
                .frame(width: 6, height: 6)
                .position(x: x, y: y)
        }
    }
}

/// The picked hour: a knob with a little depth riding on top of its bar, a fine line
/// rising from it, and, while a finger slides, a chip with the hour above.
private struct RulerKnob: View {
    let point: RiskModel.HourRisk?
    let metrics: RulerMetrics
    let clock: CityClock
    let isScrubbing: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size: CGFloat = 15

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let point {
                knob(point)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.5)))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: point?.hour)
        .animation(.snappy(duration: 0.2), value: isScrubbing)
    }

    private func knob(_ point: RiskModel.HourRisk) -> some View {
        let color = point.level.color
        let x = metrics.center(of: point.hour)
        let radius = Self.size / 2
        // Sits on the bar's top, sunk in a touch; on a dash it rests on the ruler.
        let y = min(metrics.baseline - metrics.barHeight(point.chance) + 1.5, metrics.baseline - radius)
        let isDark = colorScheme == .dark
        // Up to the chip while one shows, otherwise to the top of the bars, clear of the stay tag.
        let top = metrics.lane - (isScrubbing ? 2 : 0)
        return ZStack(alignment: .topLeading) {
            // A fine line up from the knob, brightening as it nears it.
            Rectangle()
                .fill(LinearGradient(colors: [color.opacity(0), color.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                .frame(width: 1.5, height: max(0, y - top))
                .position(x: x, y: (top + y) / 2)

            ZStack {
                // Glow: a radial wash, not a blur.
                Circle()
                    .fill(RadialGradient(
                        colors: [color.opacity(isDark ? 0.5 : 0.35), color.opacity(0)],
                        center: .center, startRadius: radius - 2, endRadius: radius + 11
                    ))
                    .frame(width: Self.size + 22, height: Self.size + 22)
                // Contact shadow, also a gradient.
                Ellipse()
                    .fill(RadialGradient(
                        colors: [Color.black.opacity(isDark ? 0.5 : 0.22), .clear],
                        center: .center, startRadius: 0, endRadius: radius + 1
                    ))
                    .frame(width: Self.size + 2, height: Self.size * 0.7)
                    .offset(y: radius * 0.75)
                // The knob: a lit bead with a ring in the hour's colour.
                Circle()
                    .fill(LinearGradient(
                        colors: isDark ? [Color(white: 1), Color(white: 0.8)] : [Color(white: 1), Color(white: 0.9)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .overlay { Circle().strokeBorder(color, lineWidth: 3) }
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white.opacity(0.6), lineWidth: 0.75)
                            .padding(3)
                    }
                    .frame(width: Self.size, height: Self.size)
            }
            // Lifts a little under the finger.
            .scaleEffect(isScrubbing && !reduceMotion ? 1.15 : 1)
            .position(x: x, y: y)

            if isScrubbing {
                Text(clock.hourLabel(point.hour))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    // Rolls like the readout's hours rather than crossfading two labels.
                    .contentTransition(.numericText(value: Double(point.hour)))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background {
                        Capsule()
                            .fill(isDark ? Color(white: 0.26) : .white)
                            .overlay { Capsule().strokeBorder(color.opacity(0.55), lineWidth: 1) }
                    }
                    .placed(centeredAt: x, within: metrics.width)
                    .frame(height: metrics.lane - 1, alignment: .bottom)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)))
            }
        }
    }
}

private extension View {
    /// Puts the view's leading edge at `x`, kept inside a row `width` wide.
    func placed(leadingAt x: CGFloat, within width: CGFloat) -> some View {
        alignmentGuide(.leading) { size in -min(max(0, x), max(0, width - size.width)) }
            .frame(width: width, alignment: .leading)
    }

    /// Centres the view on `x`, kept inside a row `width` wide.
    func placed(centeredAt x: CGFloat, within width: CGFloat) -> some View {
        alignmentGuide(.leading) { size in -min(max(0, x - size.width / 2), max(0, width - size.width)) }
            .frame(width: width, alignment: .leading)
    }
}

private extension CityClock {
    func date(forHour hour: Int) -> Date {
        let day = calendar.startOfDay(for: .now)
        return calendar.date(byAdding: .hour, value: hour, to: day) ?? day
    }

    /// "6 AM"
    func hourLabel(_ hour: Int) -> String {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = calendar.timeZone
        return date(forHour: hour).formatted(style)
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
