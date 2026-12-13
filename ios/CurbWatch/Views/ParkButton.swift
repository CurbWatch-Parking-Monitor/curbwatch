import SwiftUI

/// The Ready page's main action: a Liquid Glass capsule with a little curbside scene at
/// its end. A car waits just short of an empty bay under a parking sign, and the bay's
/// curb is painted in the block's risk colour, like real curb paint.
///
/// Tapping it parks the car. It pulls into the bay and stops with a dip of its nose,
/// its brake lights flash, the painted curb lights up and the sign gives a little
/// bounce, all with one solid tap of haptics as the car stops. Then the page turns to
/// the parked view. From tap to `action` is under half a second, and everything has
/// settled by 0.56 s.
///
/// Only the scene moves, and only with offsets, rotation and scale, so the button and
/// the rows around it never change size. With Reduce Motion the car fades from its
/// waiting place into the bay instead of driving there.
///
///     ParkButton(risk: result?.level) { model.parkHere() }
struct ParkButton: View {
    /// The block's risk for the chosen stay. Paints the bay's curb; nil leaves it white.
    var risk: RiskLevel? = nil
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the car set off for the bay, or nil while it waits.
    @State private var departure: Date?
    /// The car is in the bay and the animation has finished.
    @State private var isParked = false
    /// Bumped as the car stops: the haptic.
    @State private var stops = 0

    var body: some View {
        Button(action: park) {
            Text("I Parked Here")
        }
        .buttonStyle(ParkButtonStyle(paint: risk?.color, departure: departure, isParked: isParked, reduceMotion: reduceMotion))
        .sensoryFeedback(.impact(flexibility: .solid, intensity: 0.9), trigger: stops)
        .accessibilityHint("Saves this spot and starts timing your stay.")
        .accessibilityInputLabels([Text("I Parked Here"), Text("Park Here"), Text("Park")])
        // Plays the moment of parking, then hands over.
        .task(id: departure) {
            guard departure != nil else { return }
            var handedOver = false
            do {
                if reduceMotion {
                    stops += 1
                    try await Task.sleep(for: .seconds(ParkMotion.reducedHandoff))
                } else {
                    try await Task.sleep(for: .seconds(ParkMotion.stop))
                    stops += 1
                    try await Task.sleep(for: .seconds(ParkMotion.handoff - ParkMotion.stop))
                }
                handedOver = true
                action()
                if !reduceMotion {
                    try await Task.sleep(for: .seconds(ParkMotion.duration - ParkMotion.handoff))
                }
                isParked = true
                // Parking normally swaps this page for the parked one well before this.
                // If the button is still here, nothing was parked: pull back out so it
                // can be tapped again.
                try await Task.sleep(for: .seconds(1.5))
                withAnimation(.smooth(duration: 0.35)) {
                    isParked = false
                    departure = nil
                }
            } catch {
                // The button went away part-way, say the page was switched: the tap
                // still parks.
                if !handedOver { action() }
            }
        }
    }

    private func park() {
        guard departure == nil else { return }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) { departure = .now }
        } else {
            departure = .now
        }
    }
}

// MARK: - Motion

/// Where everything in the scene is at one moment of parking.
private struct ParkPose: Equatable {
    /// 0 waiting short of the bay, 1 in it.
    var travel = 0.0
    /// The car's nose dipping as it brakes, in degrees.
    var dip = 0.0
    /// Brake lights, 0 off to 1 fully on.
    var brake = 0.0
    /// The sign's size, for its bounce.
    var sign = 1.0
    /// The bay's curb, 0 resting to 1 lit.
    var spot = 0.0
    /// The whole button, which gives a little as the car stops.
    var bump = 1.0

    static let waiting = ParkPose()
    static let parked = ParkPose(travel: 1, spot: 1)
}

private enum ParkMotion {
    /// The car reaches the bay: the haptic.
    static let stop = 0.34
    /// `action` runs, and the page starts turning.
    static let handoff = 0.46
    /// Everything has settled.
    static let duration = 0.56
    /// With Reduce Motion, after the car has faded into the bay.
    static let reducedHandoff = 0.22

    @MainActor static let timeline = KeyframeTimeline(initialValue: ParkPose.waiting) {
        // Pulls away briskly and brakes smoothly into the bay.
        KeyframeTrack(\.travel) {
            CubicKeyframe(1, duration: stop, startVelocity: 3.2, endVelocity: 0)
        }
        // The nose dips as it stops, then the car settles back on its springs.
        KeyframeTrack(\.dip) {
            LinearKeyframe(0, duration: 0.29)
            CubicKeyframe(3.5, duration: 0.07)
            SpringKeyframe(0, duration: 0.20, spring: .bouncy(duration: 0.22, extraBounce: 0.05))
        }
        // Brake lights come on as it slows and go off once it's parked.
        KeyframeTrack(\.brake) {
            LinearKeyframe(0, duration: 0.19)
            LinearKeyframe(1, duration: 0.06)
            LinearKeyframe(1, duration: 0.15)
            CubicKeyframe(0, duration: 0.16)
        }
        KeyframeTrack(\.spot) {
            LinearKeyframe(0, duration: 0.24)
            CubicKeyframe(1, duration: 0.14)
        }
        KeyframeTrack(\.sign) {
            LinearKeyframe(1, duration: 0.33)
            SpringKeyframe(1.16, duration: 0.09, spring: .snappy)
            SpringKeyframe(1, duration: 0.14, spring: .smooth)
        }
        KeyframeTrack(\.bump) {
            LinearKeyframe(1, duration: 0.33)
            CubicKeyframe(0.985, duration: 0.06)
            SpringKeyframe(1, duration: 0.17, spring: .bouncy(duration: 0.2))
        }
    }
}

/// Freezes a park button in one state, for previews and design reviews.
struct ParkButtonPreviewPose: Equatable {
    var isPressed = false
    /// Seconds into parking, or nil for waiting.
    var time: Double?

    /// When everything has come to rest.
    static let settled = ParkMotion.duration
}

extension EnvironmentValues {
    @Entry var parkButtonPreviewPose: ParkButtonPreviewPose? = nil
}

// MARK: - Style

private struct ParkButtonStyle: ButtonStyle {
    let paint: Color?
    let departure: Date?
    let isParked: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        ParkButtonBody(
            label: configuration.label,
            isPressed: configuration.isPressed,
            paint: paint,
            departure: departure,
            isParked: isParked,
            reduceMotion: reduceMotion
        )
    }
}

private struct ParkButtonBody<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let paint: Color?
    let departure: Date?
    let isParked: Bool
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.parkButtonPreviewPose) private var preview

    private var glassTint: Color {
        contrast == .increased ? Color.signBlue.mix(with: .black, by: 0.2) : Color.signBlue
    }

    var body: some View {
        if let preview {
            capsule(pose: preview.time.map(previewPose) ?? .waiting, isPressed: preview.isPressed, isMoving: preview.time != nil)
        } else if reduceMotion {
            // No driving: the car fades into the bay, animated by the button.
            capsule(pose: departure == nil ? .waiting : .parked, isPressed: isPressed, isMoving: departure != nil)
        } else {
            // Redrawn every frame only while the car is moving.
            TimelineView(.animation(paused: departure == nil || isParked)) { context in
                capsule(pose: pose(at: context.date), isPressed: isPressed, isMoving: departure != nil)
            }
        }
    }

    /// The pose `time` seconds after a tap, as the button would show it.
    private func previewPose(_ time: Double) -> ParkPose {
        guard reduceMotion else { return ParkMotion.timeline.value(time: time) }
        let faded = min(max(time / 0.2, 0), 1)
        return ParkPose(travel: faded, spot: faded)
    }

    private func pose(at date: Date) -> ParkPose {
        guard let departure else { return .waiting }
        let time = isParked ? ParkMotion.duration : min(max(date.timeIntervalSince(departure), 0), ParkMotion.duration)
        return ParkMotion.timeline.value(time: time)
    }

    private func capsule(pose: ParkPose, isPressed: Bool, isMoving: Bool) -> some View {
        // Holding the button eases off the brake: the car creeps toward the bay.
        let creep = isPressed && !isMoving && !reduceMotion ? 1.0 : 0
        // The label always gets one whole line first. The scene steps down to a shorter
        // stretch of curb when room is tight, and makes way at the largest text sizes.
        return ViewThatFits(in: .horizontal) {
            row(scene(pose: pose, creep: creep, span: .full))
            row(scene(pose: pose, creep: creep, span: .short))
            title
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 15)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 22)
        .padding(.trailing, 16)
        .frame(minHeight: 50)
        .opacity(isEnabled ? 1 : 0.5)
        .contentShape(.capsule)
        .glassEffect(.regular.tint(glassTint).interactive(isEnabled), in: .capsule)
        .scaleEffect(pose.bump)
    }

    private func scene(pose: ParkPose, creep: Double, span: CurbScene.Span) -> some View {
        CurbScene(pose: pose, creep: creep, fades: reduceMotion, span: span, paint: paint,
                  isHighContrast: contrast == .increased)
            // A new stay length can change the risk: repaint the curb rather than snap.
            .animation(.easeInOut(duration: 0.3), value: paint)
    }

    private func row(_ scene: some View) -> some View {
        HStack(spacing: 12) {
            title
                .fixedSize()
                // As tall as the large glass button (PrimaryButton) at every text size.
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, alignment: .leading)
            scene
                .padding(.vertical, 8)
                .accessibilityHidden(true)
        }
    }

    private var title: some View {
        label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
    }
}

private extension Color {
    /// Sign blue: the app's accent at its light-mode depth, in both modes. The accent's
    /// dark-mode blue is lighter, for text on dark backgrounds; under white text and a
    /// white car, glass washes it out (about 2.7:1 against 4.6:1 for this blue).
    static let signBlue: Color = {
        let accent = UIColor(named: "AccentColor") ?? UIColor(red: 0.18, green: 0.42, blue: 1.0, alpha: 1)
        return Color(uiColor: accent.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)))
    }()
}

// MARK: - Scene

/// A curb seen from the side: an empty bay under a parking sign, and a car waiting
/// just short of it. Drawn 34 pt tall and scaled a little with the text.
private struct CurbScene: View {
    enum Span {
        /// 86 pt wide; the car drives 34 pt.
        case full
        /// 68 pt wide; the car drives 18 pt, for narrow buttons and large text.
        case short

        var width: Double { self == .full ? 86 : 68 }
        var travel: Double { self == .full ? 34 : 18 }
    }

    let pose: ParkPose
    /// 0 to 1: how far the car has crept forward while the button is held.
    let creep: Double
    /// Fade the car into the bay instead of driving it there.
    let fades: Bool
    let span: Span
    /// The bay's curb paint: the block's risk colour, or nil for plain white.
    let paint: Color?
    let isHighContrast: Bool

    @ScaledMetric(relativeTo: .body) private var textScale = 1.0

    // Layout at scale 1.
    private static let height = 34.0
    private static let curbY = 31.0
    private static let carFont = 17.0
    private static let carSize = CGSize(width: 34.7, height: 16.7)
    private static let creepDistance = 3.0
    /// The symbol's frame runs a little below its wheels; this sets them on the curb.
    private static let carDrop = 1.4

    private var postX: Double { span.width - 6.5 }

    var body: some View {
        let scale = min(max(textScale, 1), 1.15)
        let car = Self.carSize
        let parkedX = postX - 6 - car.width / 2
        let spotStart = parkedX - car.width / 2 - 4
        let carY = Self.curbY - car.height / 2 + Self.carDrop
        ZStack(alignment: .topLeading) {
            curb(spotStart: spotStart)
            sign
            if fades {
                carView
                    .position(x: parkedX - span.travel, y: carY)
                    .opacity(1 - pose.travel)
                carView
                    .position(x: parkedX, y: carY)
                    .opacity(pose.travel)
            } else {
                carView
                    .offset(x: Self.creepDistance * creep)
                    .animation(.snappy(duration: 0.2), value: creep)
                    .position(x: parkedX - span.travel * (1 - pose.travel), y: carY)
            }
        }
        .frame(width: span.width, height: Self.height, alignment: .topLeading)
        // A drawing, not text: the car drives toward the sign whatever the language.
        .environment(\.layoutDirection, .leftToRight)
        .scaleEffect(scale)
        .frame(width: span.width * scale, height: Self.height * scale)
    }

    /// The curb's edge, fading in from the left, and the bay's stretch of it painted
    /// in the risk colour with a pale concrete lip, lighting up as the car parks.
    private func curb(spotStart: Double) -> some View {
        let edge = isHighContrast ? 0.7 : 0.4
        let color = paint ?? .white
        // Painted curb reads at full strength; a bare one stays quiet until it lights.
        let resting = paint == nil ? (isHighContrast ? 0.8 : 0.5) : 0.9
        return ZStack(alignment: .topLeading) {
            Capsule()
                .fill(LinearGradient(
                    stops: [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(edge), location: 0.25)],
                    startPoint: .leading, endPoint: .trailing
                ))
                .frame(width: span.width, height: 1.5)
            Capsule()
                .fill(color.opacity(resting + (1 - resting) * pose.spot))
                .overlay(alignment: .top) {
                    if paint != nil {
                        Capsule()
                            .fill(.white.opacity(0.6))
                            .frame(height: 0.75)
                    }
                }
                .brightness(0.08 * pose.spot)
                .frame(width: postX - spotStart + 1, height: 2.75)
                .shadow(color: color.opacity(0.85 * pose.spot), radius: 3.5)
                .offset(x: spotStart, y: -0.6)
        }
        .offset(y: Self.curbY - 0.75)
    }

    /// A white parking sign with a green P on a post at the head of the bay.
    private var sign: some View {
        let plate = CGSize(width: 13, height: 15)
        let green = Color(red: 0.02, green: 0.50, blue: 0.30)
        return ZStack(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.85))
                .frame(width: 1.5, height: Self.curbY - plate.height + 1)
                .offset(y: plate.height - 1)
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(.white)
                .overlay {
                    RoundedRectangle(cornerRadius: 1.6, style: .continuous)
                        .strokeBorder(green, lineWidth: 0.8)
                        .padding(1.3)
                }
                .overlay {
                    Image(systemName: "parkingsign")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundStyle(green)
                }
                .frame(width: plate.width, height: plate.height)
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                .scaleEffect(pose.sign, anchor: .bottom)
        }
        .frame(width: plate.width)
        .offset(x: postX - plate.width / 2, y: 0)
    }

    /// The car, facing the bay, with its brake lights.
    private var carView: some View {
        let car = Self.carSize
        return Image(systemName: "car.side.fill")
            .font(.system(size: Self.carFont, weight: .semibold))
            .foregroundStyle(.white)
            // The symbol faces left; this car drives right, toward the bay.
            .scaleEffect(x: -1)
            .frame(width: car.width, height: car.height)
            .overlay(alignment: .topLeading) {
                Capsule()
                    .fill(Color(red: 1, green: 0.16, blue: 0.18))
                    .frame(width: 2.4, height: 2.8)
                    .shadow(color: Color(red: 1, green: 0.1, blue: 0.1), radius: 2.5)
                    .shadow(color: Color(red: 1, green: 0.2, blue: 0.1).opacity(0.6), radius: 5)
                    .offset(x: 0.6, y: car.height * 0.38)
                    .opacity(pose.brake)
            }
            .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            // Pitches forward over its front wheels as it brakes.
            .rotationEffect(.degrees(pose.dip), anchor: UnitPoint(x: 0.82, y: 1))
    }
}

#Preview("Park button") {
    VStack(spacing: 16) {
        ParkButton(risk: .low) {}
        ParkButton(risk: .moderate) {}.environment(\.parkButtonPreviewPose, ParkButtonPreviewPose(isPressed: true))
        ParkButton(risk: .high) {}.environment(\.parkButtonPreviewPose, ParkButtonPreviewPose(time: 0.34))
        ParkButton {}.environment(\.parkButtonPreviewPose, ParkButtonPreviewPose(time: ParkButtonPreviewPose.settled))
    }
    .padding(20)
}
