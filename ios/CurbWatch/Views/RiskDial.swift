import SwiftUI

/// A 270° gauge with historical ticket activity in the middle.
struct RiskDial: View {
    let chance: Double
    let level: RiskLevel
    var diameter: CGFloat = 118
    var showsCaption = true

    private let sweep = 0.75
    private var lineWidth: CGFloat { diameter * 0.095 }

    var body: some View {
        ZStack {
            // Inset by half the line so the whole ring, caps included, stays inside
            // the dial's frame and nothing around it can clip it.
            Circle()
                .inset(by: lineWidth / 2)
                .trim(from: 0, to: sweep)
                .stroke(.quaternary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .inset(by: lineWidth / 2)
                .trim(from: 0, to: sweep * max(chance, 0.012))
                .stroke(level.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
                .shadow(color: level.color.opacity(0.45), radius: lineWidth * 0.6)
            VStack(spacing: 0) {
                Text(chance, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: diameter * 0.27, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: chance))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                if showsCaption {
                    Text("activity")
                        .font(.caption2.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, lineWidth * 1.6)
            .offset(y: diameter * 0.03)
        }
        .frame(width: diameter, height: diameter)
        .animation(.spring(duration: 0.7, bounce: 0.18), value: chance)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Share of comparable days with tickets")
        .accessibilityValue(Text("\(chance.percentText), \(Text(level.title))"))
    }
}

#Preview {
    HStack(spacing: 24) {
        RiskDial(chance: 0.06, level: .low)
        RiskDial(chance: 0.38, level: .moderate)
        RiskDial(chance: 0.81, level: .high)
    }
    .padding()
}
