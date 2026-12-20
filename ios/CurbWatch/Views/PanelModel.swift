import Synchronization
import SwiftUI

/// The state of the Liquid Glass panel: which section and page it shows, and how far
/// it's pulled up.
///
/// The panel is a system sheet, so dragging, snapping and scroll hand-off behave
/// exactly like Apple Maps. Its three heights come from the risk page: its header
/// alone (peek), its header plus its summary, and the full screen. Every other page
/// lays itself out to those same heights, so switching pages never resizes the panel.
@MainActor
@Observable
final class PanelModel {
    enum Size { case peek, summary, full }
    var community: CommunityPage?

    /// The panel's top-level pages, switched from the rail, in the rail's order.
    enum Section: Int, Hashable { case risk, parked, vehicles, discover }

    /// How the last change moved: deeper or back within a section, or down or up
    /// the rail between sections. Pages animate in from that direction.
    enum Move { case forward, back, down, up }

    enum Page: Hashable {
        case home
        case search
        case street(StreetEntry)

        var depth: Int {
            switch self {
            case .home: 0
            case .search: 1
            case .street: 2
            }
        }
    }

    var size: Size = .summary
    private(set) var section: Section = .risk
    /// The page within the risk section.
    private(set) var page: Page = .home {
        didSet {
            if case .street = page { return }
            riskPreview = nil
            practiceBlock = nil
        }
    }
    /// The page within the vehicles section, kept while another section shows.
    private(set) var vehiclePage: VehiclePage = .list
    private(set) var move: Move = .forward
    enum DiscoverDestination: Hashable { case leaderboard, facts }
    /// A spotlight can open a fact directly, without the list underneath it.
    private(set) var discoverReport: DiscoverDestination?
    var discoverPage: DiscoverDestination? { selectedFact == nil ? discoverReport : .facts }
    /// Keep both counts and their reporting period together while exploring a street.
    private(set) var selectedFact: WeeklySpotlight?
    let discovery = StreetLeaderboard()
    let tour = FirstRunTour()
    var showsAllTickets = false
    var query = ""
    private var riskPreview: StreetPreview?
    private(set) var practiceBlock: StreetBlock?
    private var streetParent: Page = .search
    private(set) var rankedStreet: StreetPreview?
    var streetPreview: StreetPreview? { section == .discover ? rankedStreet : riskPreview }
    /// The hour picked in search's week grid; nil follows the clock. Kept while a
    /// street opened from search shows, cleared with the query.
    var insightSlot: Int?
    /// Remember where browsing started while a street is open and on Back.
    private(set) var showsCityFirst = false
    // Sheet placement and device type are independent. Rotating a regular
    // iPhone can move the panel to the side without rotating its tabs.
    var isBottomPanel = true { didSet { syncDetentHeights() } }
    var verticalTabs = false { didSet { syncDetentHeights() } }
    var hasRail: Bool { isBottomPanel && verticalTabs }
    var hasBottomTabs: Bool { isBottomPanel && !verticalTabs }

    /// Space above the bottom safe area needed to keep content clear of the bar.
    var bottomTabInset: CGFloat {
        guard hasBottomTabs else { return 0 }
        return max(0, PanelRail.bottomHeight + PanelRail.bottomGap + PanelMetrics.cornerInset - bottomInset)
    }

    /// Measured on the risk page: its header alone is the peek height, and the
    /// header plus its summary is the summary height.
    var headerHeight: CGFloat = 96 { didSet { syncDetentHeights() } }
    /// The height of the risk page's summary. Other pages give their summary the
    /// same height, so their last row lands on the same line.
    var summaryContentHeight: CGFloat = 222 { didSet { syncDetentHeights() } }
    /// The sheet's bottom margin at medium and full height. A panel along the
    /// bottom of the screen keeps one for the home indicator.
    /// Set it through `noteBottomInset(_:atHeight:)`.
    private(set) var bottomInset: CGFloat = 0 { didSet { syncDetentHeights() } }
    /// The tallest the summary may be: on narrow screens it stops below the map
    /// buttons, so they stay in reach.
    var maxSummaryHeight: CGFloat = 520 { didSet { syncDetentHeights() } }
    /// How much of the header's bottom padding the collapsed panel may tuck into
    /// its own bottom margin. A panel floating along the bottom of a narrow screen
    /// keeps a margin for the home indicator below its content, so the collapsed
    /// panel can be this much shorter without looking cramped.
    var peekTuck: CGFloat = 0 { didSet { syncDetentHeights() } }
    /// The panel's width and trailing edge in window coordinates. Neither changes
    /// while the panel is dragged up or down, so the map never redraws mid-drag.
    var placement = PanelPlacement()
    /// Only the app's root view can see the Duo's camera and status column.
    var mapButtons = MapButtonFrames()
    /// The panel's top edge in window coordinates, live while it's dragged. Only the
    /// overlay reads it to position the bar and hide covered map controls.
    var liveTop: CGFloat = 0

    /// Bumped whenever the measured heights change; see `PanelDetents`.
    private(set) var detentGeneration = 0

    var peekHeight: CGFloat { min(max(headerHeight - peekTuck, 64), 160).rounded() }

    var minimumBodyHeight: CGFloat {
        let reports = PanelMetrics.reportHeight + PanelMetrics.reportGap + PanelMetrics.communityButtonHeight
        guard hasRail else { return reports }
        return max(reports, PanelMetrics.cornerInset + PanelRail.height - headerHeight - PanelMetrics.contentTop)
    }

    /// The summary's last row lines up with the rail's foot. The header reserves
    /// the same trailing column as the body, so a longer rail can extend beside
    /// the header without taking any more of the map away.
    var summaryHeight: CGFloat {
        let corner = PanelMetrics.cornerInset - bottomInset
        let footer = hasBottomTabs ? bottomTabInset : (hasRail ? corner : 12)
        let wanted = headerHeight + PanelMetrics.contentTop + summaryContentHeight + footer
        var floor = peekHeight + 120
        if hasRail {
            floor = max(floor, PanelMetrics.cornerInset + PanelRail.height + corner)
        }
        return min(max(wanted.rounded(), floor), max(maxSummaryHeight.rounded(), floor))
    }

    var detents: Set<PresentationDetent> {
        tour.isSpotlit ? [detent] : PanelDetents.all(detentGeneration)
    }

    var detent: PresentationDetent {
        get {
            switch size {
            case .peek: PanelDetents.peek
            case .summary: PanelDetents.summary
            case .full: .large
            }
        }
        set {
            let next: Size = switch newValue {
            case PanelDetents.peek: .peek
            case PanelDetents.summary, PanelDetents.summaryTwin: .summary
            default: .full
            }
            size = next
            // Closing the Add form follows the same route as the Back arrow.
            if next == .peek, section == .vehicles, case .add = vehiclePage {
                showVehicles(.list)
            }
        }
    }

    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var insetCheck: Task<Void, Never>?

    /// Takes the sheet's margin below its content once the panel has rested at the
    /// summary height for a moment. While the panel moves, the margin shrinks toward
    /// the collapsed bar's, and the summary height must not follow those passing
    /// values: the panel would open to the wrong height, then jump to the right one.
    func noteBottomInset(_ inset: CGFloat, atHeight height: CGFloat) {
        insetCheck?.cancel()
        // The home-indicator margin is already present above medium. Learn it
        // before the first downward drag so medium doesn't move after landing.
        if isBottomPanel, size == .full, height > summaryHeight, bottomInset == 0, inset > 0 {
            bottomInset = inset
            return
        }
        // Fractional safe-area changes during a slow drag must not rebuild
        // the detents (or the sheet chrome) for a sub-point difference.
        guard size == .summary, abs(height - summaryHeight) < 1, abs(inset - bottomInset) >= 1 else { return }
        insetCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, size == .summary else { return }
            bottomInset = inset
        }
    }

    private func syncDetentHeights() {
        guard PanelDetents.store(PanelHeights(peek: peekHeight, summary: summaryHeight)) else { return }
        // Measurements arrive in bursts: at launch, as the phase changes, and while
        // the iPhone Duo folds. Refresh the sheet once they settle, so its detents
        // never flip back and forth during a layout.
        refresh?.cancel()
        refresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            detentGeneration &+= 1
        }
    }

    // MARK: - Navigation
    //
    // Moving between pages never changes the panel's height: it stays where you left
    // it until you drag it, tap More or start typing.

    /// Search results reference block indices in a particular nearby snapshot.
    func resetMapSelection() {
        // Independent search results remain valid across a Nearby refresh.
        guard riskPreview == nil else { return }
        if case .street = page { page = .home }
        if page == .search { return }
        query = ""
        insightSlot = nil
        showsCityFirst = false
    }

    func resetVehicleSelection() {
        showsAllTickets = false
        vehiclePage = .list
    }

    func openSearch(cityFirst: Bool = false) {
        showsCityFirst = cityFirst
        if cityFirst {
            size = .full
            query = ""
            insightSlot = nil
        }
        show(.search)
    }

    /// The street whose blocks the panel is showing, if any.
    var openStreet: StreetEntry? {
        if section == .discover { return rankedStreet?.street }
        guard section == .risk, case .street(let street) = page else { return nil }
        return street
    }

    /// The ticket whose page the panel is showing, if any.
    var openTicket: TicketRef? {
        guard section == .vehicles, case .ticket(let ref) = vehiclePage else { return nil }
        return ref
    }

    /// Switches sections from the rail, at once. Choosing the section you're in takes
    /// it back to its first page.
    func showSection(_ next: Section) {
        // The floating rail works while the panel is collapsed: open it to show the page.
        if size == .peek { size = .summary }
        guard next != section else {
            switch next {
            case .risk: returnHome()
            case .vehicles: showVehicles(.list)
            case .discover: showDiscoverPage(nil)
            case .parked: break
            }
            return
        }
        if next == .vehicles { Analytics.shared.record("vehicles_opened", ["entry": "navigation"]) }
        move = next.rawValue > section.rawValue ? .down : .up
        section = next
    }

    func showDiscoverPage(_ destination: DiscoverDestination?) {
        guard section == .discover, discoverPage != destination else { return }
        move = destination == nil ? .back : .forward
        withAnimation(.smooth(duration: 0.32)) {
            rankedStreet = nil
            selectedFact = nil
            discoverReport = destination
        }
    }

    func openSpotlight(_ spotlight: DiscoverSpotlight) {
        guard section == .discover, discoverPage == nil, size == .full else { return }
        switch spotlight {
        case .fact(let item):
            move = .forward
            withAnimation(.smooth(duration: 0.32)) { selectedFact = item }
        case .ranking(let row):
            discovery.cityCode = row.city.code
            discovery.order = .most
            showDiscoverPage(.leaderboard)
        }
    }

    func openFact(_ item: WeeklySpotlight) {
        guard section == .discover, discoverPage == .facts,
              selectedFact == nil, rankedStreet == nil else { return }
        move = .forward
        withAnimation(.smooth(duration: 0.32)) { selectedFact = item }
    }

    func showRankedStreet(_ preview: StreetPreview) {
        guard section == .discover, discoverPage != nil else { return }
        move = .forward
        if isBottomPanel { size = .summary }
        withAnimation(.smooth(duration: 0.32)) { rankedStreet = preview }
    }

    func open(_ street: StreetEntry, preview: StreetPreview? = nil) {
        streetParent = page == .home ? .home : .search
        let example = StreetIndex.Example.broadway.match
        practiceBlock = tour.step == .broadway && preview?.code == example.code && street.name == example.name
            ? preview?.busiestTimedBlock : nil
        riskPreview = preview
        show(.street(street))
    }

    func goBack() {
        if section == .discover {
            move = .back
            withAnimation(.smooth(duration: 0.32)) { completeBack() }
        } else if parentPage == .search { show(.search) } else { returnHome() }
    }

    /// Whether Back and the back swipe have a page to go back to in this section.
    var canGoBack: Bool {
        switch section {
        case .risk: parentPage != nil
        case .vehicles: vehiclePage.parent != nil
        case .discover: discoverPage != nil
        case .parked: false
        }
    }

    /// The risk page a back swipe goes back to, if any.
    var parentPage: Page? {
        guard section == .risk else { return nil }
        switch page {
        case .home: return nil
        case .search: return .home
        case .street: return streetParent
        }
    }

    /// Finishes a back swipe. The page has already slid away under the finger, so
    /// this only swaps it for the one beneath, without animating.
    func completeBack() {
        switch section {
        case .risk:
            guard let parent = parentPage else { return }
            if parent == .home { query = ""; insightSlot = nil }
            move = .back
            page = parent
        case .vehicles:
            guard let parent = vehiclePage.parent else { return }
            move = .back
            vehiclePage = parent
        case .discover:
            move = .back
            if rankedStreet != nil {
                rankedStreet = nil
            } else if selectedFact != nil {
                selectedFact = nil
            } else {
                discoverReport = nil
            }
        case .parked:
            break
        }
    }

    /// Back to the risk page, e.g. after picking a block or closing search.
    func returnHome() {
        guard page != .home || section != .risk else { return }
        rankedStreet = nil
        selectedFact = nil
        query = ""
        insightSlot = nil
        show(.home)
    }

    /// Shows a page of the risk section, switching to that section if needed. Pages
    /// within the section slide; coming from another section swaps at once.
    private func show(_ next: Page) {
        guard next != page || section != .risk else { return }
        guard section == .risk else {
            move = .up
            page = next
            section = .risk
            return
        }
        move = next.depth < page.depth ? .back : .forward
        // Let the outgoing page pick up the new direction before it animates away.
        Task { @MainActor in
            withAnimation(.smooth(duration: 0.38)) { page = next }
        }
    }

    /// Expand the sheet without replacing the list. The normal vehicle navigation
    /// then slides the form in from the trailing edge at every starting height.
    func openAddForm() {
        size = .full
        Analytics.shared.record("vehicle_add_started", ["entry": "garage"])
        showVehicles(.add(VehicleDraft()))
    }

    /// Shows a page of the vehicles section, switching to that section if needed. Pages
    /// within the section slide (a page as deep as the current one, like a saved
    /// vehicle after the Add form, slides forward); coming from another section swaps
    /// at once.
    func showVehicles(_ next: VehiclePage, fromAlert: Bool = false) {
        guard next != vehiclePage || section != .vehicles else { return }
        if section != .vehicles { Analytics.shared.record("vehicles_opened", ["entry": fromAlert ? "alert" : "navigation"]) }
        switch next {
        case .vehicle where next.depth > vehiclePage.depth:
            Analytics.shared.record("ticket_history_viewed", ["entry": "garage"])
        case .ticket:
            Analytics.shared.ticket(fromAlert: fromAlert)
        default: break
        }
        guard section == .vehicles else {
            move = .down
            vehiclePage = next
            section = .vehicles
            return
        }
        move = next.depth < vehiclePage.depth ? .back : .forward
        Task { @MainActor in
            withAnimation(.smooth(duration: 0.38)) { vehiclePage = next }
        }
    }
}

struct PanelPlacement: Equatable {
    var width: CGFloat = 0
    var maxX: CGFloat = 0
}

// MARK: - Detents

struct PanelHeights: Equatable {
    var peek: CGFloat = 96
    var summary: CGFloat = 336
}

/// The panel's peek and summary detents, sized from measured content.
///
/// A sheet resolves a custom detent's height once and keeps it until its set of
/// detents changes. So once the measured heights settle on new values, the set
/// gains or loses a twin of the summary detent, which makes the sheet ask every
/// detent again. The twin is always the summary's height, so it adds no new place
/// to rest, and peek and summary keep their identity, so the sheet never loses its
/// place and always reports which one it settled on.
enum PanelDetents {
    private static let heights = Mutex(PanelHeights())

    static let peek = PresentationDetent.custom(Peek.self)
    static let summary = PresentationDetent.custom(Summary.self)
    static let summaryTwin = PresentationDetent.custom(SummaryTwin.self)

    /// Saves new heights; returns whether they changed.
    static func store(_ new: PanelHeights) -> Bool {
        heights.withLock { current in
            guard current != new else { return false }
            current = new
            return true
        }
    }

    static func all(_ generation: Int) -> Set<PresentationDetent> {
        generation.isMultiple(of: 2) ? [peek, summary, .large] : [peek, summary, summaryTwin, .large]
    }

    private struct Peek: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            min(heights.withLock(\.peek), context.maxDetentValue)
        }
    }

    private struct Summary: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            min(heights.withLock(\.summary), context.maxDetentValue)
        }
    }

    private struct SummaryTwin: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            Summary.height(in: context)
        }
    }
}
