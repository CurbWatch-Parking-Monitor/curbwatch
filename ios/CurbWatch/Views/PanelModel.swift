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

    /// The panel's top-level pages, switched from the rail.
    enum Section: Hashable { case risk, parked }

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
    private(set) var page: Page = .home
    private(set) var move: Move = .forward
    var query = ""
    /// True when the rail sits on the panel, in its bottom-trailing corner (a narrow
    /// screen); on a wide one it floats on the map instead.
    var hasRail = true { didSet { syncDetentHeights() } }

    /// Measured on the risk page: its header alone is the peek height, and the
    /// header plus its summary is the summary height.
    var headerHeight: CGFloat = 96 { didSet { syncDetentHeights() } }
    /// The height of the risk page's summary. Other pages give their summary the
    /// same height, so their last row lands on the same line.
    var summaryContentHeight: CGFloat = 222 { didSet { syncDetentHeights() } }
    /// The sheet's own margin below its content, measured at the summary height. A
    /// panel along the bottom of the screen keeps one for the home indicator.
    var bottomInset: CGFloat = 0 { didSet { syncDetentHeights() } }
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
    /// The panel's top edge in window coordinates, live while it's dragged. Only the
    /// rail reads it, to fade as the panel's header closes in.
    private(set) var liveTop: CGFloat = 0
    /// The panel's bottom and trailing edges in window coordinates, at rest at the
    /// middle height. The rail sits in that corner and stays there at every height.
    private(set) var restingBottom: CGFloat = 0
    private(set) var trailingEdge: CGFloat = 0

    /// Bumped whenever the measured heights change; see `PanelDetents`.
    private(set) var detentGeneration = 0

    var peekHeight: CGFloat { min(max(headerHeight - peekTuck, 64), 160).rounded() }

    /// With the rail in the panel, the summary's last row lines up with the rail's
    /// foot, which sits in the panel's bottom-trailing corner; there must be room
    /// for the whole rail below the header.
    var summaryHeight: CGFloat {
        let corner = PanelMetrics.cornerInset - bottomInset
        let wanted = headerHeight + PanelMetrics.contentTop + summaryContentHeight + (hasRail ? corner : 12)
        var floor = peekHeight + 120
        if hasRail {
            floor = max(floor, headerHeight + PanelMetrics.contentTop + PanelRail.height + corner)
        }
        return min(max(wanted.rounded(), floor), max(maxSummaryHeight.rounded(), floor))
    }

    var detents: Set<PresentationDetent> { PanelDetents.all(detentGeneration) }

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
        }
    }

    @ObservationIgnored private var refresh: Task<Void, Never>?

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

    /// Records where the panel is, from its frame in window coordinates and the sheet's
    /// margin below its content.
    func track(_ frame: CGRect, bottomMargin: CGFloat) {
        if liveTop != frame.minY { liveTop = frame.minY }
        // Only at rest at the middle height: the sheet is exactly the summary's height.
        guard size == .summary, abs(frame.height - summaryHeight) < 1 else { return }
        let bottom = (frame.maxY + bottomMargin).rounded()
        if restingBottom != bottom { restingBottom = bottom }
        let trailing = frame.maxX.rounded()
        if trailingEdge != trailing { trailingEdge = trailing }
    }

    // MARK: - Navigation
    //
    // Moving between pages never changes the panel's height: it stays where you left
    // it until you drag it, tap More or start typing.

    func openSearch() {
        show(.search)
    }

    /// The street whose blocks the panel is showing, if any.
    var openStreet: StreetEntry? {
        guard section == .risk, case .street(let street) = page else { return nil }
        return street
    }

    /// Switches sections from the rail, at once. Choosing the section you're in takes
    /// it back to its first page.
    func showSection(_ next: Section) {
        // The floating rail works while the panel is collapsed: open it to show the page.
        if size == .peek { size = .summary }
        guard next != section else {
            if next == .risk { returnHome() }
            return
        }
        move = next == .parked ? .down : .up
        section = next
    }

    func open(_ street: StreetEntry) {
        show(.street(street))
    }

    func goBack() {
        if case .street = page { show(.search) } else { returnHome() }
    }

    /// The page a back swipe goes back to, if any.
    var parentPage: Page? {
        guard section == .risk else { return nil }
        switch page {
        case .home: return nil
        case .search: return .home
        case .street: return .search
        }
    }

    /// Finishes a back swipe. The page has already slid away under the finger, so
    /// this only swaps it for the one beneath, without animating.
    func completeBack() {
        guard let parent = parentPage else { return }
        if parent == .home { query = "" }
        move = .back
        page = parent
    }

    /// Back to the risk page, e.g. after picking a block or closing search.
    func returnHome() {
        guard page != .home || section != .risk else { return }
        query = ""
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
