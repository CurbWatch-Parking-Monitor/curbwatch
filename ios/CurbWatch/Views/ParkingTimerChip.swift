import SwiftUI

/// The stay's countdown, floating in the map's top-leading corner while the panel is
/// collapsed, so the time left stays in view with the map clear. It leaves as soon as
/// the panel opens, which shows the same time larger. Tap it to open the Parked page.
struct ParkingTimerChip: View {
    let session: ParkingSession
    /// The city's time zone, so "Leave by" reads the same as on the Parked page.
    var timeZone: TimeZone?
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(left: session.end.timeIntervalSince(context.date))
            }
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens your parking")
    }

    private func content(left: TimeInterval) -> some View {
        let color = StayRing.color(left)
        let total = max(1, session.end.timeIntervalSince(session.start))
        let fraction = left <= 0 ? 1 : min(1, max(0.012, left / total))
        return HStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke(.quaternary, lineWidth: 4)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(color.gradient, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.45), radius: 2.5)
                Image(systemName: "car.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
            }
            .frame(width: 34, height: 34)
            .animation(.smooth(duration: 0.6), value: fraction)

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(StayRing.clockText(left))
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                        .foregroundStyle(left <= 0 ? color : .primary)
                    Text(left <= 0 ? "over" : "left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Text(left <= 0 ? "Time's up" : "Leave by \(session.end.formatted(timeStyle))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(left <= 0 ? color : .secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            .animation(.snappy(duration: 0.25), value: Int(left))
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .contentShape(.capsule)
    }

    private var timeStyle: Date.FormatStyle {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        if let timeZone { style.timeZone = timeZone }
        return style
    }
}
