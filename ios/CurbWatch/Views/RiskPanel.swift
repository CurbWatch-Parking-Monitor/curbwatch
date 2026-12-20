import SentrySwift
import SwiftUI

/// The panel's content: the Risk section (the risk page, street search and one street's
/// blocks) and the Parked section. It lives in a system sheet, so it floats at the
/// bottom of a narrow screen and along the leading side of a wide one. On a narrow
/// screen the rail sits on its bottom-trailing corner, in a layer of its own above the
/// sheet (see `RailLayer`), and the pages leave a column clear for it.
struct RiskPanel: View {
    let model: RiskModel
    let panel: PanelModel
    let onLocate: () -> Void
    let onShowCar: () -> Void
    /// Moves the map to where a ticket was written (Show on Map).
    let onShowPlace: (TicketPlace) -> Void

    /// How far a back swipe has carried the page to the right, and whether one is under way.
    @State private var backOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSwipingBack = false
    /// A released swipe is still sliding to rest; the next one waits for it.
    @State private var isSettling = false

    var body: some View {
        GeometryReader { proxy in
            let obstruction = PanelObstruction(proxy)
            let isCollapsed = panel.size == .peek
            let usesStreetHeader = panel.section == .parked || (panel.section == .risk && panel.page == .home)
            let width = max(proxy.size.width, 1)
            let progress = min(1, backOffset / width)
            // Resolve the destination before creating the sheet's background.
            // Its separate host can retain the old page during a detent change.
            let report = panel.section == .discover ? panel.discoverPage : nil
            // The list and its punchline detail share one continuous background.
            let sharesBackdrop = panel.selectedFact != nil && panel.discoverReport == .facts
            let reportOpacity = panel.rankedStreet != nil ? progress : (sharesBackdrop ? 1 : 1 - progress)
            ZStack(alignment: .top) {
                // During a back swipe, the page it goes back to comes in from the
                // leading edge as the page above slides away, as the Back button does.
                if isSwipingBack, panel.canGoBack {
                    parentPage(obstruction: obstruction)
                        .offset(x: backOffset - width)
                        .opacity(progress)
                        .allowsHitTesting(false)
                }
                currentPage(obstruction: obstruction)
                    .offset(x: backOffset)
                    .opacity(isSwipingBack ? 1 - progress : 1)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            // The whole page starts a swipe, not just its text and controls.
            .contentShape(.rect)
            .gesture(BackSwipe(isEnabled: panel.canGoBack && !isSettling && !panel.tour.isSpotlit) { offset in
                isSwipingBack = true
                backOffset = min(offset, width)
            } onEnd: { offset, velocity in
                finishBackSwipe(offset: min(offset, width), velocity: velocity, width: width)
            })
            // A page picked some other way mid-swipe (the rail, say) shows as it is.
            .onChange(of: panel.page) { resetBackSwipe() }
            .onChange(of: panel.vehiclePage) { resetBackSwipe() }
            .onChange(of: panel.rankedStreet?.street) { resetBackSwipe() }
            .onChange(of: panel.selectedFact?.id) { resetBackSwipe() }
            .onChange(of: panel.discoverPage) { resetBackSwipe() }
            .onChange(of: panel.section) { resetBackSwipe() }
            // Clip the sides, for the sliding pages, and the rail's column below the
            // header, so a page sliding in or out never passes under the rail. The sheet
            // clips everything else, and iOS 27's compact collapsed bar keeps a bottom
            // inset inside its shorter shape, so the header must be free to reach into it.
            .mask(alignment: .top) {
                PageMask(
                    railColumn: panel.hasRail ? PanelMetrics.cornerInset + PanelRail.width + PanelMetrics.railGap / 2 : 0,
                    headerHeight: panel.headerHeight
                )
                .frame(height: proxy.size.height + proxy.safeAreaInsets.bottom + 200)
            }
            // The backdrop fills the entire sheet outside the mask, including
            // the system insets and the clear column underneath the Duo rail.
            .presentationBackground {
                DiscoverSheetBackdrop(destination: report, opacity: reportOpacity)
            }
            .environment(panel.tour)
            .environment(model.maps)
            .scrollDisabled(panel.tour.isSpotlit)
            .environment(\.panelRailWidth, panel.hasRail ? PanelRail.width : 0)
            .environment(\.bottomTabInset, panel.bottomTabInset)
            .environment(\.isPanelCollapsed, isCollapsed)
            .environment(\.collapsedHeaderHeight, isCollapsed && !usesStreetHeader ? panel.peekHeight : nil)
            .environment(\.isPanelFull, panel.size == .full)
            .environment(\.collapsedLift, isCollapsed ? panel.peekTuck / 2 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                panel.liveTop = $0
            }
            .onChange(of: proxy.safeAreaInsets.bottom, initial: true) { _, inset in
                panel.noteBottomInset(inset, atHeight: proxy.size.height)
            }
            .onChange(of: proxy.size.height) { _, height in
                panel.noteBottomInset(proxy.safeAreaInsets.bottom, atHeight: height)
            }
        }
        // The iPhone Duo reports its status column as a trailing inset down the whole
        // screen. Use the full width and step around the column only where it is.
        .ignoresSafeArea(.container, edges: .horizontal)
        .onGeometryChange(for: PanelPlacement.self) { proxy in
            let frame = proxy.frame(in: .global)
            return PanelPlacement(width: frame.width.rounded(), maxX: frame.maxX.rounded())
        } action: { panel.placement = $0 }
    }

    @ViewBuilder
    private func currentPage(obstruction: PanelObstruction) -> some View {
        // Every page is its own case, so each one slides in and out on its own.
        ZStack(alignment: .top) {
            switch panel.section {
            case .discover:
                if let preview = panel.rankedStreet {
                    StreetBlocksPage(model: model, panel: panel, street: preview.street, obstruction: obstruction,
                                     preview: preview)
                        .transition(pageTransition)
                } else if let item = panel.selectedFact {
                    FactDetailPage(panel: panel, item: item, obstruction: obstruction)
                        .transition(pageTransition)
                } else if let destination = panel.discoverPage {
                    DiscoverReportPage(panel: panel, destination: destination, obstruction: obstruction)
                        .transition(pageTransition)
                } else {
                    discoverRoot(obstruction: obstruction)
                        .transition(pageTransition)
                }
            case .parked:
                ParkedPage(model: model, panel: panel, obstruction: obstruction, onShowCar: onShowCar)
                    .transition(pageTransition)
            case .risk:
                switch panel.page {
                case .home:
                    ScrollViewReader { scroll in
                        HomePage(model: model, panel: panel, obstruction: obstruction)
                            .onChange(of: panel.tour.step) { _, step in
                                guard step == .history else { return }
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                                    scroll.scrollTo(FirstRunTour.Step.history, anchor: .center)
                                }
                            }
                    }
                    .transition(pageTransition)
                case .search:
                    StreetSearchPage(model: model, panel: panel, obstruction: obstruction,
                                     offersBroadway: panel.tour.step == .broadway)
                        .transition(pageTransition)
                case .street(let street):
                    StreetBlocksPage(model: model, panel: panel, street: street, obstruction: obstruction,
                                     preview: panel.streetPreview, featured: panel.practiceBlock)
                        .transition(pageTransition)
                }
            case .vehicles:
                switch panel.vehiclePage {
                case .list:
                    VehiclesPage(model: model, panel: panel, obstruction: obstruction)
                        .id(model.ticketCity)
                        .sentryReplayMask()
                        // The list is the root. Its exit always goes left, even if
                        // SwiftUI retains the transition from the previous Back.
                        .transition(.asymmetric(insertion: pageTransition, removal: .move(edge: .leading)))
                case .vehicle(let id):
                    VehicleDetailPage(model: model, panel: panel, vehicleID: id, obstruction: obstruction)
                        .sentryReplayMask()
                        .transition(pageTransition)
                case .ticket(let ref):
                    TicketPage(model: model, panel: panel, ref: ref, obstruction: obstruction, onShowPlace: onShowPlace)
                        .sentryReplayMask()
                        .transition(pageTransition)
                case .add(let draft):
                    AddVehiclePage(model: model, panel: panel, draft: draft, obstruction: obstruction)
                        .sentryReplayMask()
                        // Keep the fields at their resting contrast as the sheet expands.
                        .background { PanelBackdrop() }
                        .transition(panel.move == .forward ? .move(edge: .trailing) : pageTransition)
                case .scan(let draft):
                    PlateScanPage(model: model, panel: panel, draft: draft, obstruction: obstruction)
                        .sentryReplayMask()
                        .transition(pageTransition)
                }
            }
        }
    }

    private func discoverRoot(obstruction: PanelObstruction) -> some View {
        DiscoverPage(panel: panel, obstruction: obstruction,
                     cityCode: panel.size == .full ? model.spotlightCityCode : nil)
    }

    /// The page a back swipe reveals beneath the current one.
    @ViewBuilder
    private func parentPage(obstruction: PanelObstruction) -> some View {
        switch panel.section {
        case .risk:
            if let parent = panel.parentPage { riskPage(parent, obstruction: obstruction) }
        case .vehicles:
            if let parent = panel.vehiclePage.parent { vehiclesPage(parent, obstruction: obstruction) }
        case .discover:
            if panel.rankedStreet != nil, let item = panel.selectedFact {
                FactDetailPage(panel: panel, item: item, obstruction: obstruction)
            } else if panel.rankedStreet != nil || panel.selectedFact != nil, let destination = panel.discoverReport {
                DiscoverReportPage(panel: panel, destination: destination, obstruction: obstruction)
            } else {
                discoverRoot(obstruction: obstruction)
            }
        case .parked:
            EmptyView()
        }
    }

    /// A page of the vehicles section, for the one a back swipe reveals.
    @ViewBuilder
    private func vehiclesPage(_ page: VehiclePage, obstruction: PanelObstruction) -> some View {
        switch page {
        case .list: VehiclesPage(model: model, panel: panel, obstruction: obstruction).id(model.ticketCity).sentryReplayMask()
        case .vehicle(let id): VehicleDetailPage(model: model, panel: panel, vehicleID: id, obstruction: obstruction).sentryReplayMask()
        case .ticket(let ref): TicketPage(model: model, panel: panel, ref: ref, obstruction: obstruction, onShowPlace: onShowPlace).sentryReplayMask()
        case .add(let draft): AddVehiclePage(model: model, panel: panel, draft: draft, obstruction: obstruction).sentryReplayMask()
        case .scan(let draft): PlateScanPage(model: model, panel: panel, draft: draft, obstruction: obstruction).sentryReplayMask()
        }
    }

    /// A page of the risk section, for the one a back swipe reveals.
    @ViewBuilder
    private func riskPage(_ page: PanelModel.Page, obstruction: PanelObstruction) -> some View {
        switch page {
        case .home: HomePage(model: model, panel: panel, obstruction: obstruction)
        case .search: StreetSearchPage(model: model, panel: panel, obstruction: obstruction)
        case .street(let street):
            StreetBlocksPage(model: model, panel: panel, street: street, obstruction: obstruction,
                             preview: panel.streetPreview, featured: panel.practiceBlock)
        }
    }

    /// Lets go of a back swipe: past a third of the way, or flicked, it goes back;
    /// otherwise the page settles where it was.
    private func finishBackSwipe(offset: CGFloat, velocity: CGFloat, width: CGFloat) {
        guard isSwipingBack else { return }
        let goesBack = velocity > -200 && (offset > width / 3 || (velocity > 600 && offset > 24))
        let remaining = max(0, goesBack ? width - offset : offset)
        let duration = min(0.32, max(0.16, Double(remaining / max(abs(velocity), 900))))
        let leaving = (panel.section, panel.page, panel.vehiclePage)
        isSettling = true
        withAnimation(.smooth(duration: duration)) {
            backOffset = goesBack ? width : 0
        } completion: {
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                // Only if it's still the page the swipe set out to leave.
                if goesBack, isSwipingBack, panel.section == leaving.0, panel.page == leaving.1,
                   panel.vehiclePage == leaving.2 {
                    panel.completeBack()
                }
                backOffset = 0
                isSwipingBack = false
                isSettling = false
            }
        }
    }

    private func resetBackSwipe() {
        guard isSwipingBack || backOffset != 0 else { return }
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            backOffset = 0
            isSwipingBack = false
        }
    }

    /// Pages within a section slide sideways; switching sections from the rail swaps
    /// pages at once.
    private var pageTransition: AnyTransition {
        switch panel.move {
        case .forward, .back:
            if reduceMotion && panel.section == .discover { return .opacity }
            let back = panel.move == .back
            return .asymmetric(
                insertion: .move(edge: back ? .leading : .trailing).combined(with: .opacity),
                removal: .move(edge: back ? .trailing : .leading).combined(with: .opacity)
            )
        case .down, .up:
            return .identity
        }
    }
}

/// A drag to the right that takes the panel back a page, following the finger. It
/// only starts when it heads right, so scrolling and resizing the panel still work.
private struct BackSwipe: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (_ offset: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let offset = max(0, recognizer.translation(in: recognizer.view).x)
        switch recognizer.state {
        case .began, .changed:
            onChange(offset)
        case .ended:
            onEnd(offset, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed:
            onEnd(0, 0)
        default:
            break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > 0 && velocity.x > abs(velocity.y) * 1.2
        }
    }
}

/// The panel's whole width, less the rail's column below the header.
private struct PageMask: Shape {
    var railColumn: CGFloat
    var headerHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        let split = rect.maxX - railColumn
        var path = Path(CGRect(x: rect.minX, y: rect.minY, width: split - rect.minX, height: rect.height))
        if railColumn > 0 {
            path.addRect(CGRect(x: split, y: rect.minY, width: railColumn, height: min(headerHeight, rect.height)))
        }
        return path
    }
}

// MARK: - Home

private struct HomePage: View {
    let model: RiskModel
    let panel: PanelModel
    let obstruction: PanelObstruction
    @State private var showsWeek = false

    var body: some View {
        PanelPage(obstruction: obstruction, onHeaderHeight: { panel.headerHeight = $0 }) {
            header
        } content: {
            VStack(alignment: .leading, spacing: 22) {
                // The tabs also sit beside the header. Only fill the remaining
                // column, otherwise adding a tab pushes the map off the screen.
                FillHeight(minHeight: panel.minimumBodyHeight) { summary }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        panel.summaryContentHeight = height
                    }
                details
                    // At the summary height the details' first few points sit in the
                    // panel's bottom margin. Keep them hidden until the panel or the
                    // scroll really reveals them, then fade them in.
                    .visualEffect { content, proxy in
                        let revealed = proxy.bounds(of: .scrollView)?.maxY ?? .infinity
                        return content.opacity(min(1, max(0, (revealed - 36) / 48)))
                    }
            }
        }
        .animation(.smooth(duration: 0.4), value: model.phase)
        .onChange(of: panel.size) { _, size in
            if size != .full { showsWeek = false }
        }
        .onChange(of: panel.tour.step) { _, step in
            if step == .hourly { showsWeek = false }
        }
    }

    private var searchButton: some View {
        CircleIconButton(symbol: "magnifyingglass", label: "Choose a street") { panel.openSearch() }
    }

    @ViewBuilder
    private var header: some View {
        switch model.phase {
        case .loading:
            PanelTitle(symbol: "map", title: "Loading streets") { ProgressView() }
        case .failed:
            PanelTitle(symbol: "exclamationmark.triangle", title: "Couldn't load ticket history") { EmptyView() }
        case .needsPermission:
            PanelTitle(symbol: "location.fill", title: "Know before you park", pulses: true) { searchButton }
        case .denied:
            PanelTitle(symbol: "location.slash.fill", title: "Location is off") { searchButton }
        case .locating:
            PanelTitle(symbol: "location.magnifyingglass", title: "Finding your block", pulses: true) { ProgressView() }
        case .address(let place):
            PanelTitle(symbol: "mappin.circle.fill", caption: "Selected address", title: "\(place.title)") { searchButton }
        case .outside:
            if model.locationGap == .noLocalHistory {
                PanelTitle(symbol: "map.fill", title: "Explore parking") { searchButton }
            } else {
                PanelTitle(symbol: "location.magnifyingglass", title: "Find your block") { searchButton }
            }
        case .choosing:
            PanelTitle(symbol: "location.fill", caption: "Near you", title: "Which block are you on?") { searchButton }
        case .result(let block):
            ResultHeader(model: model, panel: panel, block: block)
        }
    }

    @ViewBuilder
    private var summary: some View {
        switch model.phase {
        case .loading:
            Message("Getting a year of ticket history ready.")
        case .failed:
            Message("Couldn’t open this map. Check your connection or update your downloads in Settings.")
            SecondaryButton(title: "Try Again") { model.retryNearby() }
        case .needsPermission:
            VStack(alignment: .leading, spacing: 18) {
                Message(model.online ? "CurbWatch sends your approximate location to load nearby streets." : "CurbWatch checks your location against streets stored on this iPhone.")
                VStack(spacing: 10) {
                    PrimaryButton(title: "Use My Location", symbol: "location.fill") {
                        panel.tour.pickedBlock()
                        model.requestLocation()
                    }
                    if model.city != nil { SecondaryButton(title: "Choose a Street") { panel.openSearch() } }
                }
            }
        case .denied:
            VStack(alignment: .leading, spacing: 18) {
                Message("Turn on location for CurbWatch in Settings to find your block.")
                if model.city != nil { SecondaryButton(title: "Choose a Street") { panel.openSearch() } }
            }
        case .locating:
            Message("This is quickest outdoors with a clear view of the sky.")
        case .address(let place):
            VStack(alignment: .leading, spacing: 14) {
                Text(verbatim: place.detail).font(.subheadline)
                Message("There’s no matching parking data for this address.")
                SecondaryButton(title: "Search Again") { panel.openSearch() }
            }
        case .outside:
            CoverageSummary(model: model, panel: panel)
        case .choosing(let candidates):
            VStack(alignment: .leading, spacing: 14) {
                Message("A few streets are close by. Pick yours for parking information.")
                RowGroup(items: candidates) { candidate in
                    Button {
                        model.select(candidate.block)
                        panel.tour.pickedBlock()
                    } label: {
                        BlockRow(block: candidate.block, result: model.risk(for: candidate.block), distance: candidate.distance)
                    }
                    .buttonStyle(RowButtonStyle())
                }
            }
        case .result(let block):
            ResultSummary(model: model, panel: panel, block: block, showsWeek: $showsWeek)
                .onChange(of: block.key ?? String(block.id), initial: true) { _, _ in model.viewed(block) }
        }
    }

    @ViewBuilder
    private var details: some View {
        if case .result(let block) = model.phase {
            ResultDetails(model: model, block: block, showsWeek: $showsWeek) {
                panel.openSearch(cityFirst: true)
            }
        }
    }
}

/// Keep the map at the current location until someone chooses a destination.
private struct CoverageSummary: View {
    let model: RiskModel
    let panel: PanelModel
    @State private var opening: StreetIndex.Match?
    @State private var failed = false

    var body: some View {
        let gap = model.locationGap
        VStack(alignment: .leading, spacing: 14) {
            switch gap {
            case .uncertain:
                Message("Your location is approximate. Search for a street or tap a block on the map.")
            case .betweenBlocks:
                Message("There’s ticket history nearby. Choose your block to see it.")
            case .noLocalHistory:
                Message("We don’t have ticket history for this spot yet. Search for a street or address to plan ahead.")
            }
            let examples = StreetIndex.Example.suggestions(near: model.location.location?.coordinate, index: model.maps.index)
            if gap == .noLocalHistory, !examples.isEmpty {
                ExampleStreetRows(title: "Try a covered street", examples: Array(examples.prefix(2)),
                                  opening: opening?.id) { opening = $0 }
                if failed { Message("Couldn’t load the street. Try again.") }
            } else {
                PrimaryButton(title: "Choose a Street", symbol: "magnifyingglass") { panel.openSearch() }
            }
        }
        .task(id: opening?.id) {
            guard let match = opening else { return }
            failed = false
            do {
                let preview = try await StreetPreview.load(match, maps: model.maps)
                guard !Task.isCancelled, panel.section == .risk, panel.page == .home,
                      model.phase == .outside, model.locationGap == .noLocalHistory else { return }
                panel.open(preview.street, preview: preview)
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            opening = nil
        }
    }
}

// MARK: - Result

private struct ResultHeader: View {
    let model: RiskModel
    let panel: PanelModel
    let block: StreetBlock
    @Environment(\.collapsedLift) private var collapsedLift

    var body: some View {
        let here = model.isShowingYourBlock
        let caption: LocalizedStringKey = if model.displayedCityCode == NYCTicketServices.code {
            here ? "New York City · You're on" : "New York City · Checking"
        } else if model.displayedCityCode?.hasPrefix("us-co-") == true, let city = model.city {
            here ? "\(city.city) · You're on" : "\(city.city) · Checking"
        } else if model.displayedCityCode == MontgomeryTicketServices.code {
            here ? "Bethesda, MD · You're on" : "Bethesda, MD · Checking"
        } else if model.displayedCityCode == BuffaloTicketServices.code {
            here ? "Buffalo · You're on" : "Buffalo · Checking"
        } else if model.displayedCityCode == DCTicketServices.code {
            here ? "Washington, DC · You're on" : "Washington, DC · Checking"
        } else if model.isColorado, let city = model.city {
            here ? "\(city.city) · You're on" : "\(city.city) · Checking"
        } else {
            here ? "You're on" : "Checking"
        }
        let isCollapsed = panel.size == .peek
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PanelCaption(text: caption, symbol: here ? "location.fill" : "mappin.and.ellipse", tinted: here)
                Text(block.streetName)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !block.detail.isEmpty {
                    Text(block.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Button("Change") { panel.openSearch() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.soft(.small))
                .fixedSize()
                .offset(y: -collapsedLift)
        }
        .animation(.spring(duration: 0.4, bounce: 0.25), value: isCollapsed)
    }
}

private struct ResultSummary: View {
    @Bindable var model: RiskModel
    let panel: PanelModel
    let block: StreetBlock
    @Binding var showsWeek: Bool

    var body: some View {
        if let result = model.risk(for: block), let clock = model.clock {
            // Spare height is shared out between the rows; the last one stays at the
            // foot, level with the rail's foot.
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 18) {
                    RiskDial(chance: result.chance, level: result.level, diameter: 112)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(result.level.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(result.level.color)
                            .contentTransition(.interpolate)
                        explanation(result, clock: clock)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .tourTarget(.risk)
                Spacer(minLength: 18)
                stayPicker
                Spacer(minLength: 18)
                moreRow
            }
            .sensoryFeedback(.selection, trigger: model.stayHours)
            .sensoryFeedback(.impact(weight: .light), trigger: block.id)
        } else if model.city?.streetsOnly == true {
            VStack(alignment: .leading, spacing: 12) {
                Text("Street map").font(.headline)
                Text("Block ticket history is unavailable here. Check posted signs for parking rules.")
                    .foregroundStyle(.secondary)
            }
        } else if model.city?.citywide != nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("Street sweeping").font(.headline)
                if let schedule = block.sweeping {
                    Text("Area schedule · \(schedule)")
                } else {
                    Text("No area schedule published here.")
                }
                Text("Check signs for your side of the street. Ticket totals cover the whole city.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Citywide tickets") { panel.size = panel.size == .full ? .summary : .full }
            }
        } else if let days = block.weekdays, let clock = model.clock, let city = model.city {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(block.ticketCount) matched tickets").font(.headline)
                let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: city.timeZone)
                Text("\(city.coverageStart.formatted(style)) – \(city.coverageEnd.formatted(style))")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 2) {
                    ForEach(days.indices, id: \.self) { index in
                        VStack(spacing: 4) {
                            Text(String(clock.weekdayName(index).prefix(3))).foregroundStyle(.secondary)
                            Text(days[index].formatted()).monospacedDigit().bold()
                        }
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                        .minimumScaleFactor(0.75)
                        .accessibilityElement(children: .combine)
                    }
                }
                Text("Montgomery County records omit AM and PM, so hourly estimates are unavailable.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Block details") { panel.size = panel.size == .full ? .summary : .full }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Label("Insufficient data", systemImage: "chart.bar")
                    .font(.headline)
                Text("There isn’t enough ticket history for this block. You can still save a spot and set a timer.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                stayPicker
            }
        }
    }

    private func explanation(_ result: RiskResult, clock: CityClock) -> Text {
        let days = clock.weekdayName(result.window.weekday) + "s"
        let interval = clock.interval(of: result.window, near: model.now)
        let hours = clock.hourRangeText(interval)
        if result.ticketedDays == 0 {
            return Text("No tickets here on any of the last \(result.comparableDays) \(days), \(hours).")
        }
        return Text("Ticketed on **\(result.ticketedDays) of the last \(result.comparableDays)** \(days), \(hours).")
    }

    private var stayPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Parking for")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            StayDurationPicker(hours: $model.stayHours)
        }
    }

    /// The last line of the summary: the chart's title, which pulls the panel up
    /// when tapped so the rest of the details come into view.
    private var moreRow: some View {
        let isFull = panel.size == .full
        return Button {
            if isFull {
                showsWeek.toggle()
                Analytics.shared.record("history_explored", ["mode": showsWeek ? "weekday" : "hour"])
            } else {
                panel.size = .full
            }
        } label: {
            HStack(spacing: 6) {
                Text(showsWeek ? "This block by weekday" : "Today, hour by hour")
                Spacer()
                if isFull {
                    Label(showsWeek ? "Today" : "Week", systemImage: showsWeek ? "chart.bar.fill" : "calendar")
                        .foregroundStyle(.tint)
                } else {
                    Text("More")
                    Image(systemName: "chevron.up")
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            // Extend the tap target into the spacing on either side of the row.
            .padding(.vertical, PanelMetrics.hourlyTapPadding)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -PanelMetrics.hourlyTapPadding)
        .accessibilityHint(chartHint)
    }

    private var chartHint: LocalizedStringKey {
        if panel.size != .full { return "Shows the hour-by-hour chart and more details" }
        return showsWeek ? "Shows today's hourly chart" : "Shows ticket activity on this block by day and hour"
    }
}

private struct ResultDetails: View {
    @Environment(FirstRunTour.self) private var tour
    let model: RiskModel
    let block: StreetBlock
    @Binding var showsWeek: Bool
    let onExplore: () -> Void

    var body: some View {
        if let clock = model.clock {
            VStack(alignment: .leading, spacing: 16) {
                if let city = model.city, model.risk(for: block) != nil {
                    RiskChartPager(showsWeek: $showsWeek) {
                        HourlyRiskChart(points: model.hourlyRisk(for: block), now: hoursSinceMidnight(clock),
                                        clock: clock, practiceHour: tour.targetHour, onInspect: tour.inspect)
                            .tourContext(.hourly)
                    } week: {
                        BlockWeek(block: block, city: city, clock: clock, now: model.now)
                    }
                    .id(block.id)
                    .onChange(of: showsWeek) { _, week in
                        if week, tour.step == .hourly { tour.finish() }
                    }
                    .onChange(of: block.key) {
                        if tour.step?.needsFullPanel == true { tour.finish() }
                    }
                }
                if let result = model.risk(for: block), result.level > RiskLevel(chance: result.chance) {
                    Text("Repeated ticketing at these hours on similar days raises the risk level. The percentage counts only matching days of the week.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let better = model.betterTime(for: block) {
                    BetterTimeRow(better: better, stayHours: model.stayHours, clock: clock)
                }
                if let city = model.city, let counts = city.citywide {
                    let format = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: city.timeZone)
                    Text("\(counts.total.formatted()) tickets citywide").font(.headline)
                    Text("Most common violations · \(String(counts.year)) as of \(city.coverageEnd.formatted(format))")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(counts.mostCommon, id: \.name) { category in
                        LabeledContent(category.name, value: category.count.formatted())
                    }
                    Text(city.attribution).font(.caption2).foregroundStyle(.secondary)
                } else if let city = model.city, city.streetsOnly {
                    Text(city.attribution).font(.caption2).foregroundStyle(.secondary)
                } else {
                    BlockHistory(count: block.ticketCount, category: block.topCategories.first, fine: block.typicalFine)
                        .tourTarget(.history)
                        .id(FirstRunTour.Step.history)
                }
                if let insights = model.insights {
                    ExploreCityRow(insights: insights, onExplore: onExplore)
                }
                if !model.alternatives.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Not this block?")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(model.alternatives) { candidate in
                                    AlternativeChip(block: candidate.block, level: model.risk(for: candidate.block)?.level) {
                                        model.select(candidate.block)
                                    }
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                }
                if let city = model.city, city.citywide == nil, !city.streetsOnly {
                    let format = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: city.timeZone)
                    if model.displayedCityCode == NYCTicketServices.code {
                        Text("Some NYC tickets can’t be matched to a block. Activity may be higher than shown.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("How often this block was ticketed, from \(city.attribution) records \(city.coverageStart.formatted(format)) to \(city.coverageEnd.formatted(format)). Past tickets don't guarantee future ones.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func hoursSinceMidnight(_ clock: CityClock) -> Double {
        let parts = clock.calendar.dateComponents([.hour, .minute], from: model.now)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}

private struct BetterTimeRow: View {
    let better: RiskModel.BetterTime
    let stayHours: Int
    let clock: CityClock

    var body: some View {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = clock.calendar.timeZone
        return HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title3.weight(.semibold))
                .foregroundStyle(better.result.level.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Park at \(better.start.formatted(style)) instead")
                    .font(.subheadline.weight(.semibold))
                Text("Ticket activity was \(better.result.chance.percentText) for that \(stayHours.hoursText) window.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}

private struct AlternativeChip: View {
    let block: StreetBlock
    let level: RiskLevel?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(level?.color ?? .secondary)
                    .frame(width: 8, height: 8)
                Text(block.streetName)
                    .fontWeight(.semibold)
                if block.number > 0 {
                    Text(verbatim: "\(block.number)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.fill.tertiary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}
