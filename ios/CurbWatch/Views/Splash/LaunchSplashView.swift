import SwiftUI

/// The launch splash: the CurbWatch mark draws itself, then fades into the app.
///
/// The Mustang glides in and brakes, its front wheel lights up, and the light leaves the
/// wheel to trace the C: under the car, up the left side and over the top. Where it
/// passes the W's top-left tip it forks and writes the W, and the two lights meet again
/// at the W's top-right tip, which sits on the same circle. A glint crosses the mark and
/// the splash zooms gently away. In light mode the C's trail cools from the gradient to
/// the icon's ink behind the light, so both modes land exactly on their icon.
///
/// With Reduce Motion on, the finished mark fades in and out instead.
struct LaunchSplashView: View {
    var onFinish: @MainActor () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = SplashClock()

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = clock.advance(to: timeline.date)
            SplashFrame(time: time, isDark: colorScheme == .dark, reduceMotion: reduceMotion)
                .onChange(of: time >= SplashTimeline.duration(reduceMotion: reduceMotion)) { _, done in
                    if done { onFinish() }
                }
        }
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel("CurbWatch")
        .accessibilityAddTraits(.isImage)
    }
}

/// The splash's time. It starts at the first frame and moves at most a thirtieth of a
/// second per frame, so if the app's launch work stalls a frame, the splash pauses rather
/// than skipping ahead.
@MainActor
final class SplashClock {
    private var lastDate: Date?
    private var time: Double = 0

    func advance(to date: Date) -> Double {
        if let lastDate {
            time += min(max(date.timeIntervalSince(lastDate), 0), 1.0 / 30)
        }
        lastDate = date
        return time
    }
}

/// One frame of the splash, `time` seconds in. Every frame is a pure function of time, so
/// any moment can be drawn on its own.
struct SplashFrame: View {
    var time: Double
    var isDark: Bool
    var reduceMotion = false

    var body: some View {
        Canvas { context, size in
            SplashPainter(time: time, isDark: isDark, reduceMotion: reduceMotion, size: size)
                .paint(&context)
        }
    }
}

// MARK: - Choreography

/// When each beat of the splash happens, in seconds from its first frame.
enum SplashTimeline {
    /// The launch screen's flat colour gives way to the background gradient.
    static let backgroundEnd = 0.35
    /// The car glides in from the left, braking all the way (a calm moment first, while
    /// the app's launch work settles).
    static let carStart = 0.12, carEnd = 0.70
    static let carDistance: CGFloat = 520
    /// The front wheel lights up as the car stops.
    static let igniteStart = 0.50
    /// The light runs from the wheel round the circle to the W's top-right tip.
    static let sweepStart = 0.78, sweepEnd = 1.86
    /// In light mode, the trail cools to ink this far behind the light.
    static let coolLag = 0.30
    static let glintStart = 1.92, glintEnd = 2.40
    static let exitStart = 2.36, exitEnd = 2.78
    static let reducedHoldEnd = 1.0, reducedEnd = 1.35

    static func duration(reduceMotion: Bool) -> Double {
        reduceMotion ? reducedEnd : exitEnd
    }

    /// The light starts slowly out of the wheel, races round the bottom and settles at the top.
    static let sweepCurve = TimingCurve(0.45, 0, 0.2, 1)
    /// The W's light leaves the fork at the circle's speed there, and slows to meet the C's.
    static let writeCurve = TimingCurve(0.3, 0.48, 0.3, 1)

    /// The share of the circle from the wheel to the W's top-left tip.
    static let forkFraction = (CurbWatchMark.wStartAngle - CurbWatchMark.wheelAngle)
        / (CurbWatchMark.wEndAngle - CurbWatchMark.wheelAngle)
    /// When the light passes the W's top-left tip and the W starts.
    static let writeStart = sweepStart + (sweepEnd - sweepStart) * sweepCurve.time(reaching: forkFraction)

    static func backgroundIn(_ t: Double) -> Double { smooth(progress(t, 0, backgroundEnd)) }

    static func carOffset(_ t: Double) -> CGFloat {
        let left = 1 - progress(t, carStart, carEnd)
        return -carDistance * left * left
    }

    /// Degrees, nose down. The body dips while braking and rocks back once the car stops.
    static func carPitch(_ t: Double) -> Double {
        let dip = 2.2
        guard t > carEnd else { return dip }
        let since = t - carEnd
        let omega = 2 * Double.pi / 0.36, damping = 0.42
        let ringing = omega * (1 - damping * damping).squareRoot()
        return dip * exp(-damping * omega * since)
            * (cos(ringing * since) + damping * omega / ringing * sin(ringing * since))
    }

    static func carOpacity(_ t: Double) -> Double { smooth(progress(t, carStart, carStart + 0.3)) }

    /// Points of blur while the car comes into focus.
    static func carBlur(_ t: Double) -> CGFloat {
        let left = 1 - progress(t, carStart, carStart + 0.45)
        return 7 * left * left
    }

    /// How far round the circle the light is, from the wheel (0) to the W's top-right tip (1).
    static func sweep(_ t: Double) -> Double { sweepCurve(progress(t, sweepStart, sweepEnd)) }

    /// How much of the W is written.
    static func write(_ t: Double) -> Double { writeCurve(progress(t, writeStart, sweepEnd)) }

    /// The light at the head of the C, from when the wheel lights up until the lights meet.
    static func ringLight(_ t: Double) -> Double {
        smooth(progress(t, igniteStart, sweepStart)) * (1 - smooth(progress(t, sweepEnd, sweepEnd + 0.22)))
    }

    static func writeLight(_ t: Double) -> Double {
        smooth(progress(t, writeStart, writeStart + 0.08)) * (1 - smooth(progress(t, sweepEnd, sweepEnd + 0.22)))
    }

    /// The bright streak behind the light on the C.
    static func tail(_ t: Double) -> Double {
        smooth(progress(t, sweepStart, sweepStart + 0.15)) * (1 - smooth(progress(t, sweepEnd - 0.3, sweepEnd + 0.1)))
    }

    /// The bloom where the two lights meet, from 0 to 1 (nil before and after).
    static func meeting(_ t: Double) -> Double? {
        t >= sweepEnd && t <= sweepEnd + 0.6 ? progress(t, sweepEnd, sweepEnd + 0.6) : nil
    }

    /// The soft light behind the mark, which builds as the C is drawn.
    static func ambient(_ t: Double) -> Double {
        let bloom = meeting(t).map { 0.6 * sin(Double.pi * $0) } ?? 0
        return smooth(progress(t, igniteStart, sweepEnd)) * (1 + bloom)
    }

    /// The mark's scale: a small spring when the lights meet.
    static func pop(_ t: Double) -> CGFloat {
        guard t > sweepEnd else { return 1 }
        let since = t - sweepEnd
        let omega = 2 * Double.pi / 0.5, damping = 0.5
        let ringing = omega * (1 - damping * damping).squareRoot()
        return 1 + 0.03 * exp(-damping * omega * since) * sin(ringing * since)
    }

    /// Where the glint is across the mark, from 0 to 1 (nil before and after).
    static func glint(_ t: Double) -> Double? {
        t > glintStart && t < glintEnd ? smooth(progress(t, glintStart, glintEnd)) : nil
    }

    struct Exit {
        var mark: Double = 1, background: Double = 1, scale: CGFloat = 1, blur: CGFloat = 0
    }

    static func exit(_ t: Double, reduceMotion: Bool) -> Exit {
        if reduceMotion {
            let markIn = smooth(progress(t, 0.1, 0.4))
            let out = 1 - smooth(progress(t, reducedHoldEnd, reducedEnd))
            return Exit(mark: markIn * out, background: out)
        }
        let zoom = TimingCurve(0.5, 0, 0.75, 0)(progress(t, exitStart, exitEnd))
        return Exit(
            mark: 1 - smooth(progress(t, exitStart + 0.04, exitEnd - 0.04)),
            background: 1 - smooth(progress(t, exitStart + 0.08, exitEnd)),
            scale: 1 + 0.14 * zoom,
            blur: 8 * zoom
        )
    }

    static func progress(_ t: Double, _ start: Double, _ end: Double) -> Double {
        min(1, max(0, (t - start) / (end - start)))
    }

    static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}

/// A cubic Bézier timing curve, like CSS's `cubic-bezier()`.
struct TimingCurve {
    var x1, y1, x2, y2: Double

    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2)
    }

    func callAsFunction(_ time: Double) -> Double {
        guard time > 0 else { return 0 }
        guard time < 1 else { return 1 }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if bezier(mid, x1, x2) < time { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, y1, y2)
    }

    /// The time at which the curve reaches `value`.
    func time(reaching value: Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if self(mid) < value { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }

    private func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double {
        3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s
    }
}

// MARK: - Drawing

private struct SplashPainter {
    typealias Mark = CurbWatchMark
    typealias Beats = SplashTimeline

    let time: Double
    let isDark: Bool
    let reduceMotion: Bool
    let size: CGSize

    /// The circle from the wheel to the W's top-right tip, the way the light runs.
    private static let sweepLine = Path { path in
        let steps = 268
        for step in 0...steps {
            let degrees = Mark.wheelAngle + (Mark.wEndAngle - Mark.wheelAngle) * Double(step) / Double(steps)
            let point = Mark.ringPoint(at: degrees)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
    }

    private static let writeLine = Path { $0.addLines(Mark.wSpine) }

    /// A little wider than the C (72 units) and the W (75), so a trimmed stroke uncovers
    /// the whole of each, round end caps included.
    private static let ringReveal = StrokeStyle(lineWidth: 88, lineCap: .round)
    private static let writeReveal = StrokeStyle(lineWidth: 100, lineCap: .round, lineJoin: .round)

    func paint(_ context: inout GraphicsContext) {
        let exit = Beats.exit(time, reduceMotion: reduceMotion)
        paintBackground(context, opacity: exit.background)

        // Effects on the whole mark need a layer, so they apply to it as one picture.
        // Before the exit, draw straight onto the background, so the lights add to it.
        let exiting = exit.mark < 1 || exit.blur > 0
        if exiting {
            var group = context
            group.opacity = exit.mark
            if exit.blur > 0.05 { group.addFilter(.blur(radius: exit.blur)) }
            group.drawLayer { layer in
                paintMark(layer, zoom: exit.scale)
            }
        } else {
            paintMark(context, zoom: exit.scale)
        }
    }

    private func paintBackground(_ context: GraphicsContext, opacity: Double) {
        guard opacity > 0 else { return }
        let screen = CGRect(origin: .zero, size: size)
        var background = context
        background.opacity = opacity
        background.drawLayer { layer in
            layer.fill(Path(screen), with: .color(Mark.launchColor(isDark: isDark).color()))
            layer.opacity = Beats.backgroundIn(time)
            layer.fill(Path(screen), with: isDark ? Mark.darkBackground : Mark.lightBackground, in: screen)
        }
    }

    // MARK: The mark

    private func paintMark(_ base: GraphicsContext, zoom: CGFloat) {
        let side = min(min(size.width, size.height) * 0.7, 300)
        let scale = side / 1024 * zoom * (reduceMotion ? 1 : Beats.pop(time))
        func enterMark(_ context: inout GraphicsContext) {
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -Mark.center.x, y: -Mark.center.y)
        }

        var mark = base
        enterMark(&mark)
        if reduceMotion {
            fillCar(mark)
            fillRing(mark, inkAmount: 1)
            fillW(mark)
            return
        }

        paintAmbient(mark)

        // The car, with the C: until the light leaves it, the C is just the car's front wheel.
        var car = base
        let blur = Beats.carBlur(time), opacity = Beats.carOpacity(time)
        if blur > 0.05 || opacity < 1 {
            car.opacity = opacity
            if blur > 0.05 { car.addFilter(.blur(radius: blur)) }
            car.drawLayer { layer in
                enterMark(&layer)
                moveWithCar(&layer)
                fillCar(layer)
                paintRing(layer)
            }
        } else {
            enterMark(&car)
            moveWithCar(&car)
            fillCar(car)
            paintRing(car)
        }

        paintW(mark)

        // The lights, on top of everything.
        var wheelSpace = base
        enterMark(&wheelSpace)
        moveWithCar(&wheelSpace)
        let sweep = Beats.sweep(time)
        let headAngle = Mark.wheelAngle + (Mark.wEndAngle - Mark.wheelAngle) * sweep
        let head = Mark.ringPoint(at: headAngle)
        let ringLight = Beats.ringLight(time)
        if ringLight > 0 {
            glow(wheelSpace, at: head, color: Mark.ringGradient.color(at: head, in: Mark.ringBox),
                 intensity: ringLight, radius: 110)
        }
        let writeLight = Beats.writeLight(time)
        if writeLight > 0 {
            let pen = writePoint(at: Beats.write(time))
            glow(mark, at: pen, color: Mark.wAndCarGradient.color(at: pen, in: Mark.wAndCarBox),
                 intensity: writeLight, radius: 110)
        }
        if let meeting = Beats.meeting(time) {
            let tip = Mark.wSpine[Mark.wSpine.count - 1]
            let fade = (1 - meeting) * (1 - meeting)
            glow(mark, at: tip, color: Mark.ringGradient.color(at: tip, in: Mark.ringBox),
                 intensity: fade, radius: 120 + 220 * CGFloat(1 - fade))
        }
        if let glint = Beats.glint(time) {
            paintGlint(mark, at: glint)
        }
    }

    private func moveWithCar(_ context: inout GraphicsContext) {
        let pivot = Mark.carPivot
        context.translateBy(x: Beats.carOffset(time) + pivot.x, y: pivot.y)
        context.rotate(by: .degrees(Beats.carPitch(time)))
        context.translateBy(x: -pivot.x, y: -pivot.y)
    }

    private func paintAmbient(_ context: GraphicsContext) {
        let amount = Beats.ambient(time)
        guard amount > 0 else { return }
        let center = CGPoint(x: 512, y: 540), radius: CGFloat = 620
        let color = isDark ? MarkColor(0x4A5BFF) : MarkColor(0x8E38F5)
        let alpha = (isDark ? 0.20 : 0.08) * amount
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
            with: .radialGradient(
                Gradient(colors: [color.color(opacity: alpha), color.color(opacity: alpha * 0.35), color.color(opacity: 0)]),
                center: center, startRadius: 0, endRadius: radius
            )
        )
    }

    // MARK: The C

    /// The C as far as the light has drawn it, with its bright tail and, in light mode,
    /// the ink cooling behind it.
    private func paintRing(_ context: GraphicsContext) {
        let sweep = Beats.sweep(time)
        var drawn = context
        if sweep < 1 {
            drawn.clip(to: Self.ringRevealed(sweep))
        }

        let cooled = isDark ? 0 : Beats.sweep(time - Beats.coolLag)
        if cooled < 1 || time < Beats.sweepEnd + Beats.coolLag {
            drawn.fill(Mark.ring, with: Mark.ringGradient, in: Mark.ringBox)
        }

        let tail = Beats.tail(time)
        if tail > 0, sweep > 0 {
            let headAngle = Mark.wheelAngle + (Mark.wEndAngle - Mark.wheelAngle) * sweep
            let length = 110.0
            var streak = drawn
            streak.clip(to: Mark.ring)
            streak.fill(
                Path(CGRect(x: 0, y: 0, width: 1024, height: 1024)),
                with: .conicGradient(
                    Gradient(stops: [
                        .init(color: MarkColor.white.color(opacity: 0), location: 0),
                        .init(color: MarkColor.white.color(opacity: 0.55 * tail), location: length / 360),
                        .init(color: MarkColor.white.color(opacity: 0), location: length / 360 + 0.001),
                        .init(color: MarkColor.white.color(opacity: 0), location: 1),
                    ]),
                    center: Mark.center, angle: .degrees(headAngle - length)
                )
            )
        }

        if !isDark && cooled > 0 {
            fillRing(drawn, inkAmount: cooled)
        }
    }

    /// The navy C of the light icon, drawn round from the wheel as far as `inkAmount`,
    /// with a soft edge where it meets the gradient.
    private func fillRing(_ context: GraphicsContext, inkAmount: Double) {
        guard !isDark else {
            context.fill(Mark.ring, with: Mark.ringGradient, in: Mark.ringBox)
            return
        }
        guard inkAmount < 1 else {
            context.fill(Mark.ring, with: .color(Mark.ink.color()))
            return
        }
        let start = Mark.wheelAngle - 12, soft = 45.0
        let reach = (Mark.wEndAngle - Mark.wheelAngle) * inkAmount + 12
        context.fill(
            Mark.ring,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: Mark.ink.color(), location: 0),
                    .init(color: Mark.ink.color(), location: reach / 360),
                    .init(color: Mark.ink.color(opacity: 0), location: (reach + soft) / 360),
                    .init(color: Mark.ink.color(opacity: 0), location: 1),
                ]),
                center: Mark.center, angle: .degrees(start)
            )
        )
    }

    /// Where the C is uncovered: a stroke along its centre line from the wheel, whose round
    /// start is the wheel itself.
    private static func ringRevealed(_ sweep: Double) -> Path {
        guard sweep > 0.0005 else {
            let wheel = Mark.ringPoint(at: Mark.wheelAngle), radius = ringReveal.lineWidth / 2
            return Path(ellipseIn: CGRect(x: wheel.x - radius, y: wheel.y - radius, width: 2 * radius, height: 2 * radius))
        }
        return sweepLine.trimmedPath(from: 0, to: sweep).strokedPath(ringReveal)
    }

    // MARK: The W and the car

    private func paintW(_ context: GraphicsContext) {
        let written = Beats.write(time)
        guard written > 0 else { return }
        var w = context
        if written < 1 {
            w.clip(to: Self.writeLine.trimmedPath(from: 0, to: written).strokedPath(Self.writeReveal))
        }
        fillW(w)
    }

    private func fillW(_ context: GraphicsContext) {
        if isDark {
            context.fill(Mark.w, with: .color(.white))
        } else {
            context.fill(Mark.w, with: Mark.wAndCarGradient, in: Mark.wAndCarBox)
        }
    }

    private func fillCar(_ context: GraphicsContext) {
        if isDark {
            context.fill(Mark.car, with: .color(.white), style: FillStyle(eoFill: true))
        } else {
            context.fill(Mark.car, with: Mark.wAndCarGradient, in: Mark.wAndCarBox, eoFill: true)
        }
    }

    /// The point `fraction` of the way along the W's centre line.
    private func writePoint(at fraction: Double) -> CGPoint {
        let points = Mark.wSpine
        let lengths = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        var remaining = lengths.reduce(0, +) * fraction
        for (index, length) in lengths.enumerated() {
            if remaining <= length || index == lengths.count - 1 {
                let share = length > 0 ? min(1, remaining / length) : 0
                let from = points[index], to = points[index + 1]
                return CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
            }
            remaining -= length
        }
        return points[points.count - 1]
    }

    // MARK: Light

    /// A soft point of light: a white core in a halo of `color`. In dark mode it adds to
    /// what's beneath, like light.
    private func glow(_ context: GraphicsContext, at point: CGPoint, color: MarkColor, intensity: Double, radius: CGFloat) {
        var context = context
        context.blendMode = isDark ? .plusLighter : .normal
        let white = MarkColor.white
        context.fill(
            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: white.color(opacity: 0.95 * intensity), location: 0),
                    .init(color: white.color(opacity: 0.7 * intensity), location: 0.09),
                    .init(color: color.color(opacity: 0.55 * intensity), location: 0.2),
                    .init(color: color.color(opacity: 0.16 * intensity), location: 0.5),
                    .init(color: color.color(opacity: 0), location: 1),
                ]),
                center: point, startRadius: 0, endRadius: radius
            )
        )
    }

    /// A band of light crossing the mark from top left to bottom right.
    private func paintGlint(_ context: GraphicsContext, at position: Double) {
        let direction = CGVector(dx: 0.62, dy: 0.785)
        let along = CGFloat(-660 + 1320 * position), half: CGFloat = 150
        let center = CGPoint(x: 512 + direction.dx * along, y: 512 + direction.dy * along)
        let band = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [.white.opacity(0), .white, .white.opacity(0)]),
            startPoint: CGPoint(x: center.x - direction.dx * half, y: center.y - direction.dy * half),
            endPoint: CGPoint(x: center.x + direction.dx * half, y: center.y + direction.dy * half)
        )
        let shapes: [(Path, Double, Bool)] = isDark
            ? [(Mark.ring, 0.45, false)]
            : [(Mark.ring, 0.22, false), (Mark.w, 0.5, false), (Mark.car, 0.5, true)]
        for (shape, strength, eoFill) in shapes {
            var shine = context
            shine.clip(to: shape, style: FillStyle(eoFill: eoFill))
            shine.opacity = strength
            shine.fill(Path(CGRect(x: 0, y: 0, width: 1024, height: 1024)), with: band)
        }
    }
}
