import SwiftUI
import UIKit

/// Chance of a ticket in each hour of today, drawn along a little ruler of the day,
/// with the hours of your stay marked on it.
///
/// Tap or slide to inspect an hour. The label stays above the bars as they
/// widen under the finger. Vertical drags still scroll or resize the panel.
struct HourlyRiskChart: View {
    let points: [RiskModel.HourRisk]
    /// Hours since midnight, e.g. 14.5 for 2:30 PM.
    let now: Double
    let clock: CityClock
    var practiceHour: Int?
    var onInspect: ((RiskResult) -> Void)?

    /// The hour picked by sliding or tapping; nil follows the current hour.
    @State private var selected: Int?
    @State private var isScrubbing = false

    private var nowHour: Int { min(23, max(0, Int(now))) }
    private var shownHour: Int { selected ?? nowHour }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            readout
            HourRuler(
                points: points, now: now, clock: clock, practiceHour: practiceHour,
                selected: $selected, isScrubbing: $isScrubbing, onInspect: inspect
            )
            // Past this, "12 AM" and "6 AM" would run into each other.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .tourTarget(.hourly)
        }
        .sensoryFeedback(.selection, trigger: selected) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(chartHint)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selected = min(23, shownHour + 1)
            case .decrement: selected = max(0, shownHour - 1)
            @unknown default: break
            }
            inspect(shownHour)
        }
    }

    private var chartHint: LocalizedStringKey {
        if let practiceHour {
            "Swipe up or down to select \(clock.hourLabel(practiceHour))."
        } else {
            "Swipe up or down to move between hours."
        }
    }

    private func inspect(_ hour: Int) {
        if let onInspect, let point = points.first(where: { $0.hour == hour }) {
            onInspect(point.result)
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
                    if selected != nil, shownHour != nowHour, !isScrubbing, practiceHour == nil {
                        Button("Now") {
                            withAnimation(.snappy(duration: 0.25)) { selected = nil }
                            inspect(nowHour)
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
        guard let stay else { return String(localized: "Historical ticket activity by hour today") }
        return String(localized: "Historical ticket activity by hour today. Your stay, \(stayText(stay)), is marked.")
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

/// The stay band, moving selection and risk bars share a 24-hour scale.
private struct HourRuler: View {
    let points: [RiskModel.HourRisk]
    let now: Double
    let clock: CityClock
    let practiceHour: Int?
    @Binding var selected: Int?
    @Binding var isScrubbing: Bool
    let onInspect: (Int) -> Void

    /// Where the finger is while sliding. Only the bars read it, so only they redraw
    /// as the finger moves; everything else waits for the hour to change.
    @State private var lens = LensTracker()
    /// How strongly the lens swells the bars: 1 while a finger slides, easing back
    /// to 0 after it lifts. Always 0 with Reduce Motion.
    @State private var lensAmount: Double = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room above the bars for the "Your stay" tag and the hour chip.
    @ScaledMetric(relativeTo: .caption2) private var lane: CGFloat = 26
    /// Room for a line of hour labels under the row of ticks.
    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 13.5

    private var ruler: CGFloat { RulerMetrics.tickRow + labelHeight }
    /// Keep the ruler compact, allowing extra room when the labels grow.
    private var plot: CGFloat { max(40, 98 - lane - ruler) }

    private var nowHour: Int { min(23, max(0, Int(now))) }

    var body: some View {
        GeometryReader { proxy in
            let metrics = RulerMetrics(width: proxy.size.width, lane: lane, plot: plot, ruler: ruler, yMax: yMax)
            let selection = selected.map { HourAccent(hour: $0, clock: clock) }
            ZStack(alignment: .topLeading) {
                RulerBackdrop(
                    points: points, metrics: metrics, now: now, clock: clock,
                    selection: selected ?? practiceHour
                )
                RulerBars(
                    points: points, metrics: metrics, selection: selection, nowHour: nowHour,
                    lens: lens, lensAmount: lensAmount
                )
                if let practiceHour {
                    PracticeHourMarker(hour: practiceHour, clock: clock, metrics: metrics,
                                       showsTime: !isScrubbing)
                }
                if let selection, practiceHour == nil || isScrubbing {
                    HourSelection(accent: selection, metrics: metrics, clock: clock, isScrubbing: isScrubbing)
                        .transition(.opacity)
                }
                Rectangle()
                    .fill(.clear)
                    .contentShape(.rect)
                    .gesture(SidewaysDrag { x in
                        slide(to: x, in: metrics)
                    } onEnd: {
                        endSlide()
                    })
                    .onTapGesture { location in
                        Analytics.shared.record("history_explored", ["mode": "hour"])
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.12)) {
                            select(metrics.time(atX: location.x))
                        }
                        onInspect(selected ?? nowHour)
                    }
            }
        }
        .frame(height: lane + plot + ruler)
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
        if isScrubbing {
            Analytics.shared.record("history_explored", ["mode": "hour"])
            onInspect(selected ?? nowHour)
        }
        isScrubbing = false
        if selected == nowHour { selected = nil }
        withAnimation(.smooth(duration: 0.45)) { lensAmount = 0 }
    }

    private func select(_ time: Double) {
        let hour = min(23, max(0, Int(time.rounded(.down))))
        selected = hour == nowHour && !isScrubbing ? nil : hour
    }

    /// Scale to the day's busiest hour so quiet days still show their shape, but never
    /// so far that a 5% hour looks like a tall bar.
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
    @AnimatableIgnored var selection: HourAccent?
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

    /// The inspected bar matches its time label. Stay bars retain their risk
    /// colours, and the other hours recede as the finger moves away.
    private func bar(_ point: RiskModel.HourRisk) -> some View {
        let lens = RulerMetrics.lens(Double(point.hour) + 0.5 - self.lens.time, amount: lensAmount)
        let height = metrics.barHeight(point.chance)
        let picked = selection?.hour == point.hour
        let isPast = point.hour < nowHour && !picked
        let colors: [Color]
        if let selection, picked {
            let color = selection.end
            colors = colorScheme == .dark ? [color.mix(with: .white, by: 0.5), color] : [color, selection.start]
        } else if point.isInStay || (selection == nil && point.hour == nowHour) {
            colors = litColors(point.level)
        } else {
            let quiet = (colorScheme == .dark ? 0.3 : 0.2) + 0.1 * lens
            colors = [Color.primary.opacity(quiet), Color.primary.opacity(quiet * 0.6)]
        }
        let width = RulerMetrics.barWidth + RulerMetrics.lensSwell * lens
        return RoundedRectangle(cornerRadius: picked ? 2.5 : width / 2)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .frame(width: width, height: height)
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
    let selection: Int?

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
                // Keep the stay marked while the time label uses the top lane.
                .opacity(selection == nil ? 1 : 0)
                .animation(.smooth(duration: 0.15), value: selection == nil)
        }
    }

    // MARK: Now

    /// A small notch marks the actual minute, including while exploring another hour.
    private var nowMarker: some View {
        let x = metrics.x(time: min(24, max(0, now)))
        return Image(systemName: "arrowtriangle.up.fill")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.tint)
            .position(x: min(max(4, x), metrics.width - 4), y: metrics.baseline + 5)
    }
}

/// Keep the destination on its exact bar. The moving cursor borrows the
/// label lane during a drag, but the outline stays visible under it.
private struct PracticeHourMarker: View {
    let hour: Int
    let clock: CityClock
    let metrics: RulerMetrics
    let showsTime: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let x = metrics.center(of: hour)
        let color = scheme == .dark ? Color.indigo.mix(with: .white, by: 0.55) : Color.indigo
        ZStack(alignment: .topLeading) {
            Capsule()
                .strokeBorder(color, lineWidth: 1.7)
                .background(color.opacity(0.12), in: .capsule)
                .frame(width: min(15, metrics.slot + 1), height: metrics.plot + 2)
                .position(x: x, y: metrics.lane + metrics.plot / 2 + 1)
            if showsTime {
                Text(clock.hourLabel(hour))
                    .font(.system(.caption, design: .rounded, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .frame(height: metrics.lane - 5)
                    .background(Color(red: 0.29, green: 0.27, blue: 0.77), in: .capsule)
                    .placed(centeredAt: x, within: metrics.width)
                    .offset(y: -4)
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(color)
                    .position(x: x, y: metrics.lane - 4)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showsTime)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A consistent blue selection, independent of the risk colours and time of day.
private struct HourAccent {
    let hour: Int
    let label: String
    let start = Color(red: 0.19, green: 0.22, blue: 0.61)
    let end = Color(red: 0.18, green: 0.39, blue: 0.78)

    init(hour: Int, clock: CityClock) {
        self.hour = hour
        label = clock.hourLabel(hour)
    }
}

/// A fixed-height time label glides above the plot while the selected bar
/// keeps its actual height, including hours with no recorded tickets.
private struct HourSelection: View {
    let accent: HourAccent
    let metrics: RulerMetrics
    let clock: CityClock
    let isScrubbing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let x = metrics.center(of: accent.hour)
        let highlight = scheme == .dark ? accent.end.mix(with: .white, by: 0.4) : accent.end
        let lift: CGFloat = isScrubbing && !reduceMotion ? 4 : 0

        ZStack(alignment: .topLeading) {
            // Draw one uninterrupted cursor over the bars. Extend it under the
            // floating label when it lifts, even at an hour with no tickets.
            let top = metrics.lane - 6 - lift
            Capsule()
                .fill(highlight)
                .frame(width: 2, height: metrics.baseline - top)
                .background(Capsule().fill(Color(uiColor: .systemBackground)).padding(-1))
                .position(x: x, y: (top + metrics.baseline) / 2)
            Circle()
                .fill(highlight)
                .frame(width: 6, height: 6)
                .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1))
                .position(x: x, y: metrics.baseline)

            // Reserve both localized day periods. Draw from the same center
            // every frame so changing digit widths can't shift the label.
            let font = Font.system(.caption, design: .rounded, weight: .bold).monospacedDigit()
            ZStack {
                Text(clock.hourLabel(0))
                Text(clock.hourLabel(12))
            }
            .font(font)
            .lineLimit(1)
            .fixedSize()
            .hidden()
            .padding(.horizontal, 9)
            .frame(height: metrics.lane - 4)
            .background(LinearGradient(colors: [accent.start, accent.end], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: .capsule)
            .overlay {
                Canvas { context, size in
                    let label = Text(accent.label).font(font).foregroundStyle(.white)
                    context.draw(label, at: CGPoint(x: size.width / 2, y: size.height / 2), anchor: .center)
                }
            }
            .clipShape(.capsule)
            .overlay { Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.75) }
            .geometryGroup()
            .shadow(color: accent.start.opacity(0.24), radius: 2.5, y: 1.5)
            .placed(centeredAt: x, within: metrics.width)
            .offset(y: -lift)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.14, extraBounce: 0), value: accent.hour)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isScrubbing)
        .allowsHitTesting(false)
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

extension CityClock {
    func date(forHour hour: Int) -> Date {
        let day = calendar.startOfDay(for: .now)
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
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
