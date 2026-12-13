import SwiftUI

/// The Ready page's main action: a Liquid Glass capsule with a city scene that
/// follows the daylight in Syracuse. A car waits just short of an empty bay
/// under a parking sign. The curb is painted in the block's risk colour.
///
/// Tapping it parks the car. It pulls into the bay and stops with a dip of its nose,
/// its brake lights glow, the painted curb lights up and the sign gives a little
/// bounce as its P turns into a checkmark. One solid haptic marks the stop.
/// From tap to `action` is under half a second. Everything settles by 0.56 s.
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
    /// Degrees above the horizon, for inspecting daylight without changing the clock.
    var sunElevation: Double?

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
        TimelineView(.everyMinute) { context in
            ParkButtonBody(
                sky: .syracuse(at: context.date),
                label: configuration.label,
                isPressed: configuration.isPressed,
                paint: paint,
                departure: departure,
                isParked: isParked,
                reduceMotion: reduceMotion
            )
        }
    }
}

private struct ParkButtonBody<Label: View>: View {
    let sky: ParkLight
    let label: Label
    let isPressed: Bool
    let paint: Color?
    let departure: Date?
    let isParked: Bool
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.parkButtonPreviewPose) private var preview

    private var light: ParkLight {
        if let elevation = preview?.sunElevation { return ParkLight(elevation: elevation) }
        return sky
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
        .background { ParkSky(light: light, highContrast: contrast == .increased) }
        .clipShape(.capsule)
        .overlay {
            Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .opacity(isEnabled ? 1 : 0.5)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(isEnabled), in: .capsule)
        .scaleEffect(pose.bump)
    }

    private func scene(pose: ParkPose, creep: Double, span: CurbScene.Span) -> some View {
        CurbScene(light: light, pose: pose, creep: creep, fades: reduceMotion, span: span, paint: paint,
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
            .font(.system(.body, design: .rounded, weight: .bold))
            .foregroundStyle(light.darkText ? Color(red: 0.04, green: 0.08, blue: 0.15) : .white)
            .multilineTextAlignment(.leading)
    }
}

// MARK: - Time of day

/// Approximate sun height over Syracuse. UTC keeps the scene tied to the city
/// even when travelling, without requesting the device's location or network.
/// Solar equations adapted from https://gml.noaa.gov/grad/solcalc/solareqns.PDF
struct ParkLight {
    let elevation: Double

    static func syracuse(at date: Date) -> Self {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let days = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        let minutes = date.timeIntervalSince(calendar.startOfDay(for: date)) / 60
        let year = 2 * Double.pi * (Double(day - 1) + minutes / 1440 - 0.5) / Double(days)
        let correction = 229.18 * (0.000075 + 0.001868 * cos(year) - 0.032077 * sin(year)
                                   - 0.014615 * cos(2 * year) - 0.040849 * sin(2 * year))
        let declination = 0.006918 - 0.399912 * cos(year) + 0.070257 * sin(year)
            - 0.006758 * cos(2 * year) + 0.000907 * sin(2 * year)
            - 0.002697 * cos(3 * year) + 0.00148 * sin(3 * year)
        let degrees = Double.pi / 180
        let latitude = 43.05 * degrees
        let longitude = -76.15
        let angle = ((minutes + correction) / 4 + longitude - 180) * degrees
        let height = sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(angle)
        return Self(elevation: asin(height) / degrees)
    }

    // The horizon warms before sunrise. Daylight washes out the last pink
    // once the sun climbs above the rooftops. Both fades reverse at dusk.
    var twilight: Double { min(1, max(0, (elevation + 10) / 10)) }
    var day: Double { min(1, max(0, elevation / 14)) }
    var moon: Double { max(0, 1 - twilight * 2) }
    var sun: Double { max(0, twilight * 2 - 1) }
    var darkText: Bool { twilight >= 0.58 }

    func tint(_ night: Color, _ horizon: Color, _ noon: Color) -> Color {
        night.mix(with: horizon, by: twilight, in: .perceptual)
            .mix(with: noon, by: day, in: .perceptual)
    }

    var buildings: Color {
        tint(Color(red: 0.06, green: 0.07, blue: 0.20),
             Color(red: 0.28, green: 0.15, blue: 0.32),
             Color(red: 0.09, green: 0.32, blue: 0.39))
    }
}

/// A continuous background behind the label and the miniature street.
/// Keep the middle of the left side quiet, even with larger type.
private struct ParkSky: View {
    let light: ParkLight
    let highContrast: Bool

    var body: some View {
        let zenith = light.tint(Color(red: 0.08, green: 0.07, blue: 0.25),
                                Color(red: 0.67, green: 0.39, blue: 0.68),
                                Color(red: 0.22, green: 0.73, blue: 0.92))
        let horizon = light.tint(Color(red: 0.57, green: 0.43, blue: 0.87),
                                 Color(red: 1, green: 0.62, blue: 0.35),
                                 Color(red: 1, green: 0.95, blue: 0.72))
        let haze = light.tint(Color(red: 0.09, green: 0.09, blue: 0.22),
                              Color(red: 1, green: 0.80, blue: 0.67),
                              Color(red: 0.85, green: 0.98, blue: 0.98))
        let violet = Color(red: 0.46, green: 0.30, blue: 0.75)
        let twilight = 4 * light.twilight * (1 - light.twilight)
        let gold = Color(red: 1, green: 0.87, blue: 0.57)
        let dusk = haze.mix(with: violet, by: 0.42 * twilight, in: .perceptual)
            .mix(with: gold, by: 2 * light.day * (1 - light.day), in: .perceptual)
        let ink: Color = light.darkText ? .white : .black
        let wash = dusk.mix(with: ink, by: highContrast ? 0.65 : 0.12 + twilight * 0.2)
        ZStack {
            LinearGradient(colors: [zenith, horizon], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.65))
            LinearGradient(stops: [
                .init(color: wash, location: 0), .init(color: wash.opacity(0.95), location: 0.44),
                .init(color: wash.opacity(0), location: 0.76)
            ], startPoint: .leading, endPoint: .trailing)
            Canvas { context, size in
                let w = size.width
                let h = size.height
                // Distant hills along the bottom edge.
                for i in [0.0, 0.08] {
                    var hills = Path()
                    hills.move(to: CGPoint(x: 0, y: h * (0.74 + i)))
                    hills.addCurve(to: CGPoint(x: w, y: h * 0.75),
                                   control1: CGPoint(x: w * 0.36, y: h * (1.1 + i)),
                                   control2: CGPoint(x: w * 0.53, y: h * (0.38 + i * 4)))
                    hills.addLine(to: CGPoint(x: w, y: h))
                    hills.addLine(to: CGPoint(x: 0, y: h))
                    context.fill(hills, with: .color(light.buildings.opacity(0.17)))
                }
                for (x, y) in [(0.09, 0.2), (0.26, 0.13), (0.39, 0.22), (0.49, 0.12), (0.54, 0.31)] {
                    context.fill(Path(ellipseIn: CGRect(x: w * x, y: h * y, width: 1.3, height: 1.3)),
                                 with: .color(.white.opacity(0.72 * (1 - light.twilight))))
                }
            }
        }
    }
}

// MARK: - Scene

/// A curb seen from the side: an empty bay under a parking sign, and a car waiting
/// just short of it. Drawn 34 pt tall and scaled a little with the text.
private struct CurbScene: View {
    enum Span {
        /// 96 pt wide; the car drives 42 pt.
        case full
        /// 68 pt wide; the car drives 14 pt, for narrow buttons and large text.
        case short

        var width: Double { self == .full ? 96 : 68 }
        var travel: Double { self == .full ? 42 : 14 }
    }

    let light: ParkLight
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
    private static let carSize = CGSize(width: 38, height: 17)
    private static let creepDistance = 3.0

    private var postX: Double { span.width - 6.5 }

    var body: some View {
        let scale = min(max(textScale, 1), 1.15)
        let car = Self.carSize
        let parkedX = postX - 6 - car.width / 2
        let spotStart = parkedX - car.width / 2 - 4
        let carY = Self.curbY - car.height / 2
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
        .background(alignment: .leading) { streetscape }
        // A drawing, not text: the car drives toward the sign whatever the language.
        .environment(\.layoutDirection, .leftToRight)
        .scaleEffect(scale)
        .frame(width: span.width * scale, height: Self.height * scale)
    }

    /// The skyline is anchored to the sign. The road bleeds into
    /// the capsule's padding without contributing to the button's measured size.
    private var streetscape: some View {
        Canvas { context, size in
            // Coordinates relative to the curb at the base of the sign.
            context.translateBy(x: size.width - 30, y: size.height / 2 + Self.curbY - Self.height / 2)
            let warm = Color(red: 1, green: 0.91, blue: 0.66)
            let navy = light.buildings
            // The sun rises from the warm horizon as the moon and stars fade.
            let sunY = -13 - 9 * light.sun - 9 * light.day
            context.drawLayer { layer in
                layer.opacity = light.sun
                layer.addFilter(.shadow(color: warm, radius: 5))
                layer.fill(Path(ellipseIn: CGRect(x: -36, y: sunY - 5.5, width: 11, height: 11)),
                           with: .color(Color(red: 1, green: 0.96, blue: 0.71)))
            }
            for (x, y) in [(-88.0, -30.0), (-61.0, -31.5), (-23.0, -26.0)] {
                let cloud = Path { path in
                    path.move(to: CGPoint(x: x, y: y))
                    path.addQuadCurve(to: CGPoint(x: x + 5, y: y - 2), control: CGPoint(x: x + 1, y: y - 3))
                    path.addCurve(to: CGPoint(x: x + 14, y: y - 2),
                                  control1: CGPoint(x: x + 7, y: y - 7), control2: CGPoint(x: x + 12, y: y - 7))
                    path.addQuadCurve(to: CGPoint(x: x + 19, y: y), control: CGPoint(x: x + 18, y: y - 2))
                }
                context.fill(cloud, with: .color(.white.opacity(0.85 * light.day)))
            }
            let moon = Path { path in
                path.move(to: CGPoint(x: -31, y: -35))
                path.addCurve(to: CGPoint(x: -26, y: -29), control1: CGPoint(x: -38, y: -33),
                              control2: CGPoint(x: -33, y: -22))
                path.addCurve(to: CGPoint(x: -31, y: -35), control1: CGPoint(x: -30, y: -28),
                              control2: CGPoint(x: -32, y: -31))
            }
            context.drawLayer { layer in
                layer.opacity = light.moon
                layer.addFilter(.shadow(color: warm.opacity(0.6), radius: 4))
                layer.fill(moon, with: .color(warm))
            }
            for (x, y) in [(-71, -32), (-53, -27), (-42, -34), (-21, -29), (-14, -34), (10, -26)] {
                context.fill(Path(ellipseIn: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.2, height: 1.2)), with: .color(.white.opacity(1 - light.twilight)))
            }

            func block(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                context.fill(Path(CGRect(x: x, y: -height, width: width, height: height)), with: .color(color))
            }
            let distant = navy.opacity(0.42)
            for (index, height) in [14, 8, 12, 17, 10, 14, 21, 16, 11, 20, 14, 18, 12, 21].enumerated() {
                block(CGFloat(index * 9 - 105), 9, CGFloat(height), distant)
            }
            // Stepped tower, rooftops and a few lit windows.
            block(-64, 16, 12, navy)
            block(-48, 10, 19, navy)
            block(-46, 6, 22, navy)
            block(-43.5, 1, 26, navy)
            block(-38, 14, 10, navy)
            block(-24, 10, 16, navy)
            block(-14, 11, 12, navy)
            block(-3, 17, 9, navy)
            block(14, 16, 15, navy)
            for (x, y) in [(-46,-17), (-42,-17), (-42,-13), (-35,-8), (-22,-13), (-18,-10), (-11,-8), (9,-6), (16,-12)] {
                context.fill(Path(CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.5, height: 2)), with: .color(warm.opacity(0.8 - 0.48 * light.day)))
            }
            context.fill(Path(CGRect(x: -size.width, y: 0, width: size.width + 30, height: 24)), with: .color(navy))
        }
        .frame(width: span.width + 60, height: 72)
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .white, location: 0.62)
        ], startPoint: .leading, endPoint: .trailing))
        .offset(x: postX - span.width - 30)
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
        let plate = CGSize(width: 15, height: 17)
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
                        .opacity(1 - pose.spot)
                    Image(systemName: "checkmark")
                        .opacity(pose.spot)
                }
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(green)
                .frame(width: plate.width, height: plate.height)
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                .scaleEffect(pose.sign, anchor: .bottom)
        }
        .frame(width: plate.width)
        .offset(x: postX - plate.width / 2, y: 0)
    }

    /// A small coupe in a 38 × 17 point coordinate space. The beam spills
    /// beyond the bumper and dims as the brake lights come on.
    private var carView: some View {
        let navy = Color(red: 0.04, green: 0.08, blue: 0.22)
        let lamp = Color(red: 1, green: 0.96, blue: 0.77)
        return ZStack(alignment: .topLeading) {
            Path { beam in
                beam.move(to: CGPoint(x: 36, y: 9))
                beam.addLine(to: CGPoint(x: 54, y: 6))
                beam.addLine(to: CGPoint(x: 54, y: 16))
                beam.addLine(to: CGPoint(x: 36, y: 11))
                beam.closeSubpath()
            }
            .fill(LinearGradient(colors: [lamp.opacity(0.65), lamp.opacity(0)],
                                 startPoint: UnitPoint(x: 0.94, y: 0.5), endPoint: UnitPoint(x: 1.42, y: 0.5)))
            .opacity((1 - pose.spot) * (1 - light.day))

            Path { body in
                body.move(to: CGPoint(x: 1, y: 7))
                body.addLine(to: CGPoint(x: 7, y: 5))
                body.addCurve(to: CGPoint(x: 17, y: 0.5), control1: CGPoint(x: 11, y: 2), control2: CGPoint(x: 13, y: 0.5))
                body.addCurve(to: CGPoint(x: 28, y: 6), control1: CGPoint(x: 23, y: 0.5), control2: CGPoint(x: 24, y: 3))
                body.addQuadCurve(to: CGPoint(x: 37.5, y: 10), control: CGPoint(x: 37, y: 7))
                body.addLine(to: CGPoint(x: 38, y: 13))
                body.addLine(to: CGPoint(x: 34, y: 14))
                body.addLine(to: CGPoint(x: 3, y: 14))
                body.addQuadCurve(to: CGPoint(x: 1, y: 7), control: CGPoint(x: -1, y: 13))
            }
            .fill(LinearGradient(colors: [.white, .white, Color(red: 0.62, green: 0.78, blue: 1)],
                                 startPoint: .top, endPoint: .bottom))
            Path { glass in
                glass.move(to: CGPoint(x: 9, y: 6))
                glass.addQuadCurve(to: CGPoint(x: 16, y: 2), control: CGPoint(x: 13, y: 2))
                glass.addLine(to: CGPoint(x: 15, y: 6))
                glass.closeSubpath()
                glass.move(to: CGPoint(x: 16.5, y: 6))
                glass.addLine(to: CGPoint(x: 17.5, y: 2))
                glass.addQuadCurve(to: CGPoint(x: 25.5, y: 6), control: CGPoint(x: 21, y: 1.5))
                glass.closeSubpath()
            }
            .fill(navy)
            ForEach([8, 30], id: \.self) { x in
                Circle().fill(navy)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1).padding(1.8))
                    .frame(width: 8, height: 8)
                    .position(x: CGFloat(x), y: 13)
            }
            Capsule().fill(lamp)
                .frame(width: 4, height: 2)
                .shadow(color: lamp, radius: 2)
                .offset(x: 33.5, y: 9)
            Capsule().fill(.red)
                .frame(width: 3.5, height: 2.5)
                .shadow(color: .red.opacity(pose.brake), radius: 3)
                .shadow(color: .red.opacity(pose.brake), radius: 5)
                .offset(x: 0.5, y: 8)
        }
        .frame(width: Self.carSize.width, height: Self.carSize.height)
        .shadow(color: navy.opacity(0.45), radius: 1, y: 1)
        .rotationEffect(.degrees(pose.dip), anchor: UnitPoint(x: 0.79, y: 1))
    }
}

#Preview("Park button") {
    VStack(spacing: 16) {
        ParkButton(risk: .low) {}.environment(\.parkButtonPreviewPose, .init(sunElevation: 30))
        ParkButton(risk: .moderate) {}.environment(\.parkButtonPreviewPose, .init(time: 0.16, sunElevation: 0))
        ParkButton(risk: .high) {}.environment(\.parkButtonPreviewPose, .init(time: 0.4, sunElevation: -12))
    }
    .padding(20)
}
