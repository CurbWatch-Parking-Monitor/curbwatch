import SwiftUI
import UIKit

/// Tips follow the live navigation stack. They never present a page, start
/// parking, request permission or move the user on after a delay.
@MainActor @Observable
final class FirstRunTour {
    enum Step: String, CaseIterable {
        case welcome, search, risk, hourly, parked, vehicles, discover
        case broadway, busyBlock, history

        /// The practice stops share the existing search and hourly account tips.
        var accountTip: Step {
            switch self {
            case .broadway, .busyBlock: .search
            case .history: .hourly
            default: self
            }
        }

        var needsFullPanel: Bool { self == .hourly || self == .history }

        var icon: String {
            switch self {
            case .welcome, .search: "magnifyingglass"
            case .broadway: "road.lanes"
            case .busyBlock: "mappin.and.ellipse"
            case .risk: "gauge.with.dots.needle.33percent"
            case .hourly: "chart.bar.fill"
            case .history: "ticket.fill"
            case .parked: "parkingsign.square.fill"
            case .discover: "sparkles"
            case .vehicles: "car.fill"
            }
        }
    }

    enum Page: Equatable { case home, search, practiceStreet, parked, vehicles, discover, detail }
    private(set) var step: Step?
    private(set) var target: CGRect?
    private(set) var contextFrame: CGRect?
    /// A tip without a visible control must never lock the screen.
    var isSpotlit = false
    private(set) var seen: Set<Step> = []
    private(set) var inspected: RiskResult?
    private var peak: RiskResult?
    var foundPeak: Bool { inspected != nil && inspected?.chance == peak?.chance }
    var targetHour: Int? { foundPeak ? nil : peak?.window.startHour }
    private var page: Page = .home
    // Unseen tips alone never opt a returning driver into the tour.
    private enum Mode { case inactive, firstRun, replay }
    private var mode = Mode.inactive

    func start(seen: Set<Step> = [], replay: Bool = false) {
        mode = replay ? .replay : .firstRun
        self.seen = replay ? [] : seen
        page = .home
        offer(.welcome)
    }

    func enter(_ destination: Page) {
        guard destination != page else { return }
        page = destination
        switch destination {
        case .home: offer(.risk)
        case .search: offer(step == .welcome ? .broadway : .search)
        case .practiceStreet:
            if step == .broadway { offer(.busyBlock) } else { finish() }
        case .parked: offer(.parked)
        case .vehicles: offer(.vehicles)
        case .discover: offer(.discover)
        case .detail: finish()
        }
    }

    func pickedBlock() {
        if page == .home { offer(.risk) }
    }

    enum CardButton { case next, done }

    /// Reading a tip should never require starting a timer or adding a plate.
    func cardButton(for tip: Step, model: RiskModel) -> CardButton? {
        switch tip {
        case .risk: .next
        case .hourly: foundPeak || (peak == nil && inspected != nil) ? .next : nil
        case .parked: model.parking.session == nil ? .next : nil
        case .history, .vehicles, .discover: .done
        default: nil
        }
    }

    /// During Broadway practice, mark a real peak. On other blocks or a flat
    /// chart, the user can inspect any hour to complete the lesson.
    fileprivate func compareHours(model: RiskModel) {
        offer(.hourly)
        guard step == .hourly, seen.contains(.busyBlock), let block = model.focusedBlock else { return }
        let points = model.hourlyRisk(for: block)
        guard let busiest = points.max(by: { $0.chance < $1.chance }),
              points.contains(where: { $0.chance < busiest.chance }) else { return }
        peak = busiest.result
    }

    func inspect(_ result: RiskResult) {
        guard step == .hourly else { return }
        inspected = result
    }

    func finish() {
        step = nil
        target = nil
        contextFrame = nil
        inspected = nil
        peak = nil
    }

    /// Record only tips with a visible anchor, never offscreen or absent controls.
    func presented(_ tip: Step, model: RiskModel) {
        guard tip == step, seen.insert(tip).inserted else { return }
        seen.insert(tip.accountTip)
        if mode == .firstRun { model.rememberTips([tip.accountTip]) }
    }

    static let accountTips = Set(Step.allCases.map(\.accountTip))

    func skip(model: RiskModel) {
        seen = Set(Step.allCases)
        if mode == .firstRun { model.rememberTips(Self.accountTips) }
        mode = .inactive
        finish()
    }

    fileprivate func offer(_ tip: Step) {
        guard mode != .inactive, step != tip else { return }
        finish()
        if !seen.contains(tip) { step = tip }
    }

    func measure(_ rect: CGRect, for tip: Step, context: Bool = false) {
        guard tip == step, !rect.isEmpty, !rect.isInfinite else { return }
        if context {
            if contextFrame != rect { contextFrame = rect }
        } else if target != rect {
            target = rect
        }
    }
}

extension PanelModel {
    func advanceTour(from step: FirstRunTour.Step, model: RiskModel) {
        // A card can still be visible while the next spotlight moves into place.
        guard tour.step == step, tour.cardButton(for: step, model: model) != nil else { return }
        switch step {
        case .risk:
            size = .full
            tour.compareHours(model: model)
        case .hourly:
            tour.offer(.history)
        default:
            tour.finish()
        }
    }

    var tourPage: FirstRunTour.Page {
        switch section {
        case .risk:
            switch page {
            case .home: .home
            case .search: .search
            case .street: practiceBlock == nil ? .detail : .practiceStreet
            }
        case .parked: .parked
        case .discover: discoverPage == nil ? .discover : .detail
        case .vehicles: vehiclePage == .list ? .vehicles : .detail
        }
    }
}

extension View {
    func tourTarget(_ tip: FirstRunTour.Step) -> some View {
        background { TargetReader(tip: tip) }
    }

    func tourContext(_ tip: FirstRunTour.Step) -> some View {
        background { TargetReader(tip: tip, context: true) }
    }
}

private struct TargetReader: View {
    let tip: FirstRunTour.Step
    var context = false
    @Environment(FirstRunTour.self) private var tour: FirstRunTour?

    var body: some View {
        if let tour, tour.step == tip {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    tour.measure($0, for: tip, context: context)
                }
                .allowsHitTesting(false)
        }
    }
}

/// The cutout is visual. Input follows the live control in window coordinates.
@Animatable
private struct Aperture: Shape {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
    @AnimatableIgnored let inverted: Bool

    init(_ frame: CGRect, inverted: Bool = false) {
        x = frame.minX
        y = frame.minY
        width = frame.width
        height = frame.height
        self.inverted = inverted
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if inverted { path.addRect(rect) }
        let radius = min(min(width, height) / 2, 24)
        path.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: height),
                            cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        return path
    }
}

/// Interpolate the system blur itself. Fading a fully blurred layer to a
/// partial opacity would leave a second, sharp copy of the text underneath.
private struct TourBlur: UIViewRepresentable {
    func makeUIView(context: Context) -> BlurView { BlurView(effect: nil) }
    func updateUIView(_ view: BlurView, context: Context) {}

    final class BlurView: UIVisualEffectView {
        private var animator: UIViewPropertyAnimator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            animator?.stopAnimation(true)
            animator = nil
            effect = nil
            guard window != nil else { return }
            // Install outside SwiftUI's insertion transaction. It may have
            // UIKit animations disabled, which would apply the full effect.
            Task { @MainActor [weak self] in
                guard let self, window != nil, animator == nil else { return }
                let blur = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in
                    self?.effect = UIBlurEffect(style: .systemUltraThinMaterial)
                }
                blur.pauseAnimation()
                blur.fractionComplete = 0.13
                animator = blur
            }
        }
    }
}

struct TourOverlay: View {
    let panel: PanelModel
    let model: RiskModel
    let rail: CGRect
    let buttons: MapButtonFrames
    let screen: ScreenLayout
    let overlay: RailOverlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var direction
    private var tour: FirstRunTour { panel.tour }

    private struct Focus: Equatable {
        let step: FirstRunTour.Step
        let frame: CGRect
        let action: TourInteraction
    }

    @State private var focus: Focus?

    var body: some View {
        let measured = spotlight()
        let interaction: TourInteraction? = focus == nil ? nil : (measured?.action ?? .cardOnly)
        let transition: AnyTransition = reduceMotion ? .opacity :
            .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.98))
        ZStack(alignment: .topLeading) {
            if let focus {
                let frame = focus.frame
                let room = Self.cardSpace(window: screen.window, safe: screen.safe, target: frame,
                                          column: buttons.statusColumn, rail: rail, vertical: panel.verticalTabs,
                                          profile: buttons.profile, panelTop: panel.liveTop)
                ZStack {
                    ZStack {
                        if !reduceTransparency {
                            TourBlur()
                        }
                        Color.black.opacity(reduceTransparency ? 0.43 : 0.10)
                    }
                    .mask { Aperture(frame, inverted: true).fill(style: FillStyle(eoFill: true)) }
                    Aperture(frame).stroke(.white.opacity(0.7), lineWidth: 3)
                    Aperture(frame).stroke(.indigo.opacity(0.85), lineWidth: 1.5)
                        .shadow(color: .indigo.opacity(0.28), radius: 6)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                TourCard(step: focus.step, tour: tour, model: model) {
                    panel.advanceTour(from: focus.step, model: model)
                }
                    .frame(width: room.width)
                    .background { TipBounds(overlay: overlay) }
                    .frame(height: room.height, alignment: room.maxY < frame.minY ? .bottom : .top)
                    .offset(x: room.minX, y: room.minY)
                    .transition(transition)
                    .onChange(of: focus.step, initial: true) { _, tip in tour.presented(tip, model: model) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Animate between lessons, but track the actual control directly during a drag.
        .animation(.smooth(duration: 0.42), value: reduceMotion ? nil : focus?.step)
        .animation(reduceMotion ? .easeOut(duration: 0.16) : .smooth(duration: 0.42), value: focus != nil)
        .onChange(of: interaction, initial: true) { _, next in
            overlay.guide(next)
            tour.isSpotlit = next != nil
        }
        .onDisappear {
            overlay.guide(nil)
            tour.isSpotlit = false
        }
        .onChange(of: measured, initial: true) { _, next in
            if let next {
                if focus == nil { overlay.raise() }
                focus = next
            } else if tour.step == nil || tour.step == focus?.step || panel.size == .peek {
                focus = nil
            }
        }
        // A new page reports its anchor one layout pass after navigation.
        // Bridge that gap without flashing the map or retaining a missing tip.
        .task(id: tour.step) {
            guard let step = tour.step else { focus = nil; return }
            guard let previous = focus, previous.step != step else { return }
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            if tour.step == step, focus?.step == previous.step { focus = nil }
        }
    }

    private func spotlight() -> Focus? {
        guard let step = tour.step, panel.size != .peek else { return nil }
        let window = CGRect(origin: .zero, size: screen.window)
        let rect: CGRect
        let action: TourInteraction
        if step == .welcome {
            rect = Self.tabFrame(.search, in: rail, vertical: panel.verticalTabs, rtl: direction == .rightToLeft)
            action = .searchTab(rect)
        } else {
            let bottom = panel.hasBottomTabs ? rail.minY : window.maxY
            guard let target = tour.target, window.contains(target), target.minY >= panel.liveTop - 1,
                  target.maxY <= bottom else { return nil }
            action = tour.cardButton(for: step, model: model) == nil ? .control(target) : .cardOnly
            if let context = tour.contextFrame, window.contains(context), context.contains(target),
               context.minY >= panel.liveTop - 1, context.maxY <= bottom {
                rect = context
            } else {
                rect = target
            }
        }
        guard window.contains(rect) else { return nil }
        let halo = rect.insetBy(dx: -5, dy: -5).intersection(window.insetBy(dx: 3, dy: 3))
        return Focus(step: step, frame: halo, action: action)
    }

    static func tabFrame(_ tab: PanelTab, in rail: CGRect, vertical: Bool, rtl: Bool) -> CGRect {
        let count = CGFloat(PanelTab.allCases.count)
        let index = CGFloat(tab.rawValue)
        if vertical {
            let length = rail.height / count
            return CGRect(x: rail.minX, y: rail.minY + index * length, width: rail.width, height: length)
        }
        let length = rail.width / count
        return CGRect(x: rail.minX + (rtl ? count - 1 - index : index) * length,
                      y: rail.minY, width: length, height: rail.height)
    }

    /// Keep the menu usable. Prefer open map space above or beside the panel,
    /// then the roomier side of the control when the sheet is fully expanded.
    static func cardSpace(window: CGSize, safe: EdgeInsets, target: CGRect,
                          column: CGSize = .zero, rail: CGRect = .null, vertical: Bool = false,
                          profile: CGRect = .null, panelTop: CGFloat = 0) -> CGRect {
        let left = safe.leading + 14
        let top = max(16, safe.top + 8)
        let right = min(window.width - max(safe.trailing, column.width) - 14,
                        vertical ? rail.minX - 10 : .infinity, profile.minX - 10)
        let bottom = min(window.height - safe.bottom - 12, vertical ? .infinity : rail.minY - 10)
        var area = CGRect(x: left, y: top, width: max(1, right - left), height: max(1, bottom - top))
        if window.width >= 700, right - target.maxX > 315 {
            area.origin.x = target.maxX + 16
            area.size.width = right - area.minX
        } else if window.width >= 700, target.minX - left > 315 {
            area.size.width = target.minX - 16 - left
        } else if panelTop - top >= 160, panelTop <= target.minY + 6 {
            area.size.height = panelTop - top - 10
        } else if target.minY - top > bottom - target.maxY {
            area.size.height = max(1, target.minY - top - 12)
        } else {
            area.origin.y = target.maxY + 12
            area.size.height = max(1, bottom - area.minY)
        }
        let width = min(area.width, 340)
        return CGRect(x: area.midX - width / 2, y: area.minY, width: width, height: area.height)
    }
}

private struct TourCard: View {
    let step: FirstRunTour.Step
    let tour: FirstRunTour
    let model: RiskModel
    let onAdvance: () -> Void
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var title: LocalizedStringKey {
        switch step {
        case .welcome: "Try a stop on Broadway"
        case .search: "Look up a street"
        case .broadway: "Find Broadway"
        case .busyBlock: "Pick a busy block"
        case .risk: "Read the risk dial"
        case .hourly:
            if let hour = tour.targetHour, let clock = model.clock {
                "Slide to \(clock.hourLabel(hour))"
            } else if tour.foundPeak {
                "You found a peak!"
            } else {
                "Compare by hour"
            }
        case .history: "This block’s ticket history"
        case .parked: model.parking.session == nil ? "Remember your spot" : "Find your car"
        case .vehicles: "Add a vehicle"
        case .discover: "Pick a report"
        }
    }

    private var riskExplanation: LocalizedStringKey {
        guard let block = model.focusedBlock, let result = model.risk(for: block), let clock = model.clock else {
            return "The dial shows how often tickets were issued on this block during hours like these."
        }
        let days = clock.weekdayName(result.window.weekday) + "s"
        if result.ticketedDays == 0 {
            return "No tickets were recorded on this block during these hours on the last \(result.comparableDays) \(days). Always check the posted signs."
        }
        return "\(result.chance.percentText) means this block had tickets on \(result.ticketedDays) of the last \(result.comparableDays) \(days) during these hours."
    }

    private var explanation: LocalizedStringKey {
        switch step {
        case .welcome:
            "Tap Search to try a parking check in Manhattan. You can practice from anywhere without starting a timer."
        case .search:
            "Search for a street or address, or tap a suggestion. Pick a block to see its ticket history."
        case .broadway:
            "Tap Broadway to see its blocks. Ticket activity can look very different just one block away."
        case .busyBlock:
            "This block had the most recorded tickets on Broadway in Manhattan. Tap it to check your time window."
        case .risk:
            riskExplanation
        case .hourly:
            if let result = tour.inspected, tour.targetHour == nil {
                "This block had tickets during that hour on \(result.ticketedDays) of \(result.comparableDays) comparable days. Check the signs even at quieter times."
            } else if let result = tour.inspected, let hour = tour.targetHour, let clock = model.clock {
                if result.window.startHour < hour {
                    "You picked \(clock.hourLabel(result.window.startHour)). Slide right to the outlined bar at \(clock.hourLabel(hour)), then lift your finger."
                } else {
                    "You picked \(clock.hourLabel(result.window.startHour)). Slide left to the outlined bar at \(clock.hourLabel(hour)), then lift your finger."
                }
            } else if tour.targetHour != nil {
                "Compare ticket activity by hour. Slide to the outlined bar and lift your finger, or tap the bar."
            } else {
                "Slide across the bars or tap an hour to see how often this block got tickets at that time."
            }
        case .history:
            "See how many tickets this block got in the past year, the typical fine, and the most common violation. Some city departments don’t publish fine amounts, so you may see “Not listed.”"
        case .parked:
            if model.parking.session != nil {
                "Tap Find Car to see your saved spot. You can also add time or end your stay here."
            } else if model.focusedBlock == nil {
                "Once you choose a street, you can save your spot and start a timer here."
            } else {
                "When you park, choose how long you’ll stay. I Parked Here saves your spot and starts a timer."
            }
        case .vehicles:
            "Use Add to scan or type your plate. You can review tickets here and manage alerts in your profile."
        case .discover:
            "Compare streets in Leaderboards or explore the numbers behind each punchline in Data for Nerds."
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let opaque = reduceTransparency || contrast == .increased
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(18)
        // Keep the text on a consistent local tone, even over bright map labels.
        // The glass and its edge remain mounted as the copy changes.
        .background(Color(uiColor: .systemBackground).opacity(opaque ? 1 : (scheme == .dark ? 0.36 : 0.32)), in: shape)
        .glassEffect(opaque ? .identity : .regular, in: shape)
        .shadow(color: .black.opacity(0.07), radius: 12, y: 5)
        .task(id: step) { titleFocused = true }
        .accessibilityAction(.escape) { dismiss() }
    }

    private func dismiss() {
        if step == .welcome { tour.skip(model: model) }
        else { tour.finish() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: step.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.opacity)
                    .frame(width: 30, height: 30)
                    .background(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .padding(-7)
                .accessibilityLabel(step == .welcome ? "Skip all tips" : "Dismiss tip")
                .accessibilityIdentifier("tour.dismiss")
            }
            Text(explanation)
                .font(.subheadline)
                .contentTransition(.opacity)
                .foregroundStyle(.primary.opacity(contrast == .increased ? 1 : 0.9))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if let button = tour.cardButton(for: step, model: model) {
                Button(action: onAdvance) {
                    HStack(spacing: 7) {
                        if button == .next {
                            Text("Next")
                            Image(systemName: "arrow.forward").accessibilityHidden(true)
                        } else {
                            Text("Done")
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing),
                                in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(PosterPress())
                .padding(.top, 3)
                .accessibilityIdentifier(button == .next ? "tour.next" : "tour.done")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: tour.foundPeak)
    }
}
