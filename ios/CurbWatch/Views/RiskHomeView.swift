import MapKit
import SentrySwift
import SwiftUI

/// A full-screen map with a persistent sheet and five native tabs.
/// Standard iPhones keep the tabs along the bottom. On a Duo the tabs
/// stay vertical on the right, even as the sheet moves to the leading
/// edge when unfolded. Collapsing a bottom sheet clears the map.
struct RiskHomeView: View {
    let model: RiskModel
    let reveal: AccountReveal
    let onSignOut: () -> Void
    private var mapAppearance: MapAppearance { model.mapAppearance }
    @State private var panel = PanelModel()
    @State private var keepFullScrollBehavior = false
    @State private var cameraRequest = RiskMapView.CameraRequest(position: .region(.syracuse))
    @State private var browsing = false
    @State private var mapUnavailable = false
    private var camera: MapCameraPosition {
        get { cameraRequest.position }
        nonmutating set { cameraRequest = .init(position: newValue) }
    }
    /// The map was moved to show a street or your car, so it goes back to your
    /// block after.
    @State private var isMapAway = false
    @State private var liveCamera = CameraHolder()
    @State private var cameraReady = false
    @State private var streetFocus: StreetFocus?
    @State private var railOverlay = RailOverlay()
    @State private var showsSettings = false
    @State private var replayTour = false
    @State private var settingsVisible = false
    private var profile: ProfileStore { model.profile }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let screen = ScreenLayout(proxy)
            let insets = mapInsets(on: screen)
            ZStack(alignment: .bottomTrailing) {
                RiskMapView(
                    model: model, camera: cameraRequest, insets: insets,
                    appearance: mapAppearance,
                    keepSelectionVisible: panel.section == .risk && panel.page == .home,
                    street: panel.openStreet, preview: panel.openStreet == nil ? nil : panel.streetPreview, ticket: openTicketPlace,
                    car: model.parking.session?.coordinate, onCarTap: { panel.showSection(.parked) },
                    onMapUnavailable: { mapUnavailable = $0 },
                    onCameraChange: {
                        liveCamera.camera = $0
                        if !cameraReady { cameraReady = true }
                    }
                ) { coordinate in
                    if let id = model.selectBlock(near: coordinate) {
                        panel.tour.pickedBlock()
                        isMapAway = false
                        streetFocus = StreetFocus(blockID: id)
                    }
                    panel.returnHome()
                }
                .gesture(ObserveTouch {
                    browsing = true
                    cancelStreetFocus()
                })
                .sentryReplayMask()
                // During a fold, the window, status area and sheet update in
                // separate passes. Don't cross-fade the map through those
                // intermediate layouts. Camera moves keep their own animation.
                .transaction(value: screen.window) { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
                .transaction(value: insets) { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .overlay(alignment: .top) {
                if mapUnavailable {
                    Text("Some streets couldn’t update. Pan to retry.")
                        .font(.caption.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .glassEffect(in: .capsule)
                        .padding(.horizontal, 92)
                        .padding(.top, screen.safe.top + 8)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                ZStack {
                    if let risk = collapsedRisk {
                        RiskDial(chance: risk.chance, level: risk.level, diameter: 58, showsCaption: false)
                            .padding(8)
                            .glassEffect(.regular, in: .circle)
                            .transition(.opacity)
                    }
                }
                .padding(.leading, screen.safe.leading + 16)
                .padding(.top, max(screen.safe.top, 12) + 6)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.22), value: collapsedRisk != nil)
            }
            // While the panel is collapsed, your stay's countdown floats in the top
            // corner; opening the panel shows it there instead.
            .overlay(alignment: isPanelAtBottom(on: screen) ? .topLeading : .topTrailing) {
                parkingCountdown(on: screen)
            }
            // Lay out in window coordinates: the map runs edge to edge, and the
            // buttons are placed against the real screen corners.
            .ignoresSafeArea()
            .onChange(of: screen.mapButtons(inPanel: isPanelAtBottom(on: screen), vertical: panel.verticalTabs), initial: true) { _, buttons in
                panel.mapButtons = buttons
            }
            .onChange(of: screen.column != .zero, initial: true) { _, hasColumn in
                if hasColumn { panel.verticalTabs = true }
            }
            .onChange(of: summaryLimit(on: screen), initial: true) { _, limit in
                panel.maxSummaryHeight = limit
            }
            .onChange(of: isPanelAtBottom(on: screen), initial: true) { _, atBottom in
                panel.peekTuck = atBottom ? Self.bottomPanelTuck : 0
                panel.isBottomPanel = atBottom
            }
            // A narrow screen has no map beside the list, so opening a street shows it
            // on the map above the panel (the panel keeps its height).
            .onChange(of: panel.openStreet) { _, street in
                if let street, isPanelAtBottom(on: screen) || panel.streetPreview != nil {
                    show(street, source: panel.streetPreview?.map)
                } else if street == nil, isMapAway, panel.openTicket == nil {
                    recenter()
                }
            }
        }
        // The keyboard belongs to the panel; the map must not move for it.
        .ignoresSafeArea(.keyboard)
        .modifier(HingeDetection(panel: panel))
        // The rail gets a layer of its own above the panel's sheet.
        .background {
            WindowReader(onDetach: railOverlay.detach) { window in
                railOverlay.attach(to: window, content: RailLayer(
                    model: model, panel: panel, overlay: railOverlay, profile: profile,
                    settingsVisible: $settingsVisible, onLocate: locate
                ) {
                    guard !showsSettings else { return }
                    cancelStreetFocus()
                    panel.tour.finish()
                    railOverlay.setCovered(true)
                    setSettingsPresented(true)
                })
            }
        }
        .sheet(isPresented: .constant(true)) {
            RiskPanel(model: model, panel: panel, onLocate: locate, onShowCar: showCar) { place in
                showPlace(place, lowersPanel: true)
            }
                .gesture(ObserveTouch(action: cancelStreetFocus))
                .presentationDetents(panel.detents, selection: $panel.detent)
                // The map stays live and undimmed at every height, as in Maps.
                .presentationBackgroundInteraction(.enabled(upThrough: .large))
                // Once expanded, let the scroll view handle both edges. The
                // header and grabber remain available for changing sheet height.
                .presentationContentInteraction(panelResizes ? .resizes : .scrolls)
                .presentationDragIndicator(.visible)
                .background {
                    PanelSheetGlass(generation: panel.detentGeneration, size: panel.size, peekHeight: panel.peekHeight,
                                    resizes: panelResizes, colorScheme: colorScheme)
                }
                .interactiveDismissDisabled()
                .modifier(LeadingPanelPlacement())
                .onChange(of: cameraReady && panel.placement.width > 0
                          && model.phase != .loading && model.phase != .locating, initial: true) { _, ready in
                    if ready { reveal.ready(.home) }
                }
                .onChange(of: panel.community) { _, page in
                    if page != nil { railOverlay.setCovered(true) }
                }
                .sheet(item: $panel.community, onDismiss: { railOverlay.setCovered(false) }) { page in
                    if let user = AccountSession.shared.user {
                        CommunitySheet(page: page,
                                       api: SocialAPI(owner: user.id, expiry: AccountSession.shared.expiresAt),
                                       parking: model.parking)
                            .id(user.id)
                            .sentryReplayMask()
                    }
                }
                .fullScreenCover(isPresented: $showsSettings, onDismiss: {
                    settingsVisible = false
                    railOverlay.setCovered(false)
                    if replayTour {
                        replayTour = false
                        panel.size = .summary
                        panel.returnHome()
                        panel.tour.start(replay: true)
                    }
                }) {
                    SettingsView(model: model, profile: profile, appearance: Binding(get: { mapAppearance }, set: { model.changeAppearance($0) }),
                                 visible: $settingsVisible, onSignOut: onSignOut, onReplayTour: { replayTour = true }) {
                        setSettingsPresented(false)
                    }
                    .sentryReplayMask()
                    .presentationBackground(.clear)
                }
        }
        .task {
            await model.load()
            #if DEBUG
            VehiclesDemo.open(in: panel)
            #endif
        }
        .task { await keepTime() }
        .onChange(of: panel.tourPage) { _, page in panel.tour.enter(page) }
        .onChange(of: panel.size) { _, size in
            if size != .full, panel.tour.step?.needsFullPanel == true { panel.tour.finish() }
        }
        .onChange(of: model.parking.session != nil) { _, _ in
            if panel.tour.step == .parked { panel.tour.finish() }
        }
        .task(id: panel.placement.width > 0 && !panel.mapButtons.profile.isEmpty) {
            let account = AccountSession.shared
            guard account.tourPending, panel.placement.width > 0,
                  !panel.mapButtons.profile.isEmpty else { return }
            // Let the sign-in reveal and the initial sheet presentation finish.
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard !Task.isCancelled, account.takeTour(), !showsSettings, panel.tourPage == .home,
                  panel.tour.step == nil else { return }
            panel.size = .summary
            panel.tour.start(seen: model.seenTips)
        }
        .onChange(of: model.maps.index?.releases[OfflineMaps.syracuse]?.revision) { previous, _ in
            if previous != nil { Task { await model.prepareCity() } }
        }
        .onChange(of: model.maps.connected) { _, connected in
            if connected { Task { await model.reloadAccount(); await model.load() } }
        }
        .onChange(of: model.garage.monitorsTickets, initial: true) { _, enabled in
            TicketRefresh.schedule(enabled: enabled)
            if enabled, scenePhase == .active { checkVehiclesIfStale() }
        }
        .onChange(of: NotificationPresenter.shared.destination, initial: true) { _, target in
            guard let target else { return }
            panel.tour.finish()
            replayTour = false
            NotificationPresenter.shared.destination = nil
            Analytics.shared.alert()
            if showsSettings { setSettingsPresented(false) }
            panel.size = .full
            if case .ticket(let ref) = target, model.garage.ticket(ref) != nil {
                panel.showVehicles(.ticket(ref), fromAlert: true)
            } else {
                panel.showVehicles(.list, fromAlert: true)
                checkVehiclesIfStale()
            }
        }
        .task(id: panel.size) {
            // Changing content interaction tears down the sheet's temporary
            // wrapper. Keep it through the downward spring or the top edge
            // jumps to its destination while the bottom is still moving.
            if panel.size == .full {
                keepFullScrollBehavior = true
            } else if keepFullScrollBehavior {
                try? await Task.sleep(for: .milliseconds(520))
                guard !Task.isCancelled else { return }
                keepFullScrollBehavior = false
            }
        }
        .task(id: streetFocus?.id) {
            if let streetFocus { await focusStreet(streetFocus) }
        }
        .onChange(of: model.mapRevision) {
            guard !model.inspectingMap else { return }
            cancelStreetFocus()
            panel.resetMapSelection()
            if panel.section == .risk && !browsing { recenter() }
        }
        .onChange(of: model.ticketCity) {
            if model.isMontgomery || model.isBuffalo || model.isWashingtonDC || model.isNewYorkCity {
                panel.resetVehicleSelection()
            }
        }
        .onChange(of: model.searchedAddress) { _, place in
            guard place != nil else { return }
            cancelStreetFocus()
            recenter()
        }
        .onChange(of: model.focusedBlock, initial: true) { old, block in
            let id = block?.id
            if old == block && (id == nil || !reveal.enteringHome) { return }
            if browsing && model.isFollowingLocation && panel.page == .home { return }
            // A direct map tap updates the panel and highlight immediately.
            if let streetFocus, streetFocus.blockID == id { return }
            streetFocus = nil
            recenter()
        }
        .onChange(of: panel.page) { _, page in
            if page != .home { cancelStreetFocus() }
        }
        // The Parked section shows your car, moving the map only if the car is out
        // of view; leaving it, or the spot, comes back to you.
        .onChange(of: panel.section) { _, section in
            if section != .risk { cancelStreetFocus() }
            if section == .parked, let car = model.parking.session?.coordinate, !isInView(car) {
                showCar()
            } else if section == .risk, isMapAway {
                recenter()
            } else if section == .vehicles {
                checkVehiclesIfStale()
            }
        }
        // Opening a ticket shows where it was written. Going back leaves the map where
        // it is, ready for the next ticket; leaving Vehicles for Risk comes back to you.
        .onChange(of: panel.openTicket) { _, ref in
            if ref != nil, let place = openTicketPlace { showPlace(place) }
        }
        .onChange(of: model.parking.session == nil) { _, isGone in
            if isGone, isMapAway { recenter() }
        }
        .onChange(of: model.location.location == nil) {
            if model.isFollowingLocation && !browsing { recenter() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { cancelStreetFocus(); return }
            model.now = .now
            Task { await model.resumeParking(); await model.maps.sync() }
            if panel.section == .vehicles || model.garage.monitorsTickets { checkVehiclesIfStale() }
        }
    }

    /// The cover itself must not slide the close control away from the avatar.
    /// Settings animates its contents over the live map in both directions.
    private func setSettingsPresented(_ presented: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { showsSettings = presented }
    }

    private var collapsedRisk: RiskResult? {
        guard panel.size == .peek, panel.section == .risk, panel.page == .home,
              let block = model.focusedBlock else { return nil }
        return model.risk(for: block)
    }

    private func parkingCountdown(on screen: ScreenLayout) -> some View {
        let session = panel.size == .peek ? model.parking.session : nil
        let narrow = isPanelAtBottom(on: screen)
        return ZStack {
            if let session {
                ParkingTimerChip(session: session, timeZone: model.parkingClock?.calendar.timeZone) {
                    panel.showSection(.parked)
                }
                .padding(.top, narrow && collapsedRisk != nil ? 84 : 0)
                .padding(.top, narrow ? max(screen.safe.top, 12) + 6 : screen.mapButtons(inPanel: narrow, vertical: panel.verticalTabs).profile.minY)
                .padding(.leading, max(screen.safe.leading, mapInsets(on: screen).leading) + 16)
                .padding(.trailing, narrow ? max(screen.safe.trailing, screen.column.width) + 16
                                           : screen.window.width - screen.mapButtons(inPanel: narrow, vertical: panel.verticalTabs).profile.minX + 10)
                .transition(.blurReplace.combined(with: .scale(0.85, anchor: .topLeading)))
            }
        }
        .animation(.smooth(duration: 0.3), value: session == nil)
    }

    /// Whether dragging the panel's content resizes it (risk and parked pages) or scrolls
    /// it (lists).
    private var panelResizes: Bool {
        guard panel.size != .full, !keepFullScrollBehavior else { return false }
        return switch panel.section {
        case .risk: panel.page == .home
        case .parked: true
        case .vehicles: panel.vehiclePage == .list
        case .discover: panel.discoverPage == nil
        }
    }

    /// Where the ticket open in the panel was written.
    private var openTicketPlace: TicketPlace? {
        guard let ref = panel.openTicket, let ticket = model.garage.ticket(ref) else { return nil }
        return model.place(for: ticket)
    }

    /// Checks saved vehicles that haven't been checked for a while, when Vehicles opens or
    /// the app comes back to it. Not tied to a view, so leaving the page doesn't stop it.
    private func checkVehiclesIfStale() {
        guard model.shouldRefreshSyracuseVehicles else { return }
        let garage = model.garage
        Task { await garage.refreshIfStale() }
    }

    /// How much shorter the collapsed panel is along the bottom of a narrow screen;
    /// see `PanelModel.peekTuck`. Just short enough that iOS shows it as the compact
    /// floating bar, as it does on the wide screen, with no empty band under the header.
    private static let bottomPanelTuck: CGFloat = 8

    /// True when the panel spans the bottom of the screen rather than its leading side.
    private func isPanelAtBottom(on screen: ScreenLayout) -> Bool {
        let width = panel.placement.width
        guard width > 0 else { return screen.window.width < screen.window.height }
        return width > screen.window.width * 0.7
    }

    /// Keeps the map's centre, logo and legal link in the part you can see.
    ///
    /// Use resting dimensions, never the moving edge of the sheet. A collapsed
    /// side panel only covers the bottom corner, leaving the left map interactive.
    private func mapInsets(on screen: ScreenLayout) -> EdgeInsets {
        // Both placements expose the lower-left map corner above the collapsed capsule.
        if panel.size == .peek {
            return EdgeInsets(top: screen.safe.top, leading: 0,
                              bottom: panel.peekHeight + screen.safe.bottom + 8, trailing: 0)
        }
        if isPanelAtBottom(on: screen) {
            let cover = min(summaryLimit(on: screen), panel.summaryHeight + 16)
            return EdgeInsets(top: screen.safe.top, leading: 0,
                              bottom: cover + screen.safe.bottom + 8, trailing: 0)
        }
        let leading = panel.placement.maxX > 0 ? panel.placement.maxX + 8 : 0
        return EdgeInsets(top: screen.safe.top, leading: leading, bottom: screen.safe.bottom, trailing: 0)
    }

    /// On a narrow screen the summary leaves a band of map at the top.
    private func summaryLimit(on screen: ScreenLayout) -> CGFloat {
        let window = screen.window
        guard isPanelAtBottom(on: screen) else { return (window.height * 0.7).rounded() }
        let panelBottomInset = screen.safe.bottom + 8
        return (window.height - screen.summaryCeiling - 12 - panelBottomInset).rounded()
    }

    private struct StreetFocus: Identifiable {
        // Each tap gets its own delay, even on the same block.
        let id = UUID()
        let blockID: Int
    }

    /// Drive just this move in small steps so a touch can hand control straight
    /// back to MapKit, with no outstanding camera animation to finish.
    private func focusStreet(_ request: StreetFocus) async {
        try? await Task.sleep(for: .seconds(10), tolerance: .milliseconds(30))
        guard !Task.isCancelled, streetFocus?.id == request.id,
              let block = model.focusedBlock, block.id == request.blockID,
              let start = liveCamera.camera else { return }

        let clock = ContinuousClock()
        let began = clock.now
        let origin = start.centerCoordinate
        let target = block.center
        let heading = start.heading > 180 ? start.heading - 360 : start.heading
        while !Task.isCancelled, streetFocus?.id == request.id {
            let t = min(1, (clock.now - began) / .milliseconds(1100))
            let progress = t * t * (3 - 2 * t)
            let center = CLLocationCoordinate2D(
                latitude: origin.latitude + (target.latitude - origin.latitude) * progress,
                longitude: origin.longitude + (target.longitude - origin.longitude) * progress
            )
            camera = .camera(MapCamera(
                centerCoordinate: center, distance: start.distance + (1100 - start.distance) * progress,
                heading: heading * (1 - progress), pitch: start.pitch + (35 - start.pitch) * progress
            ))
            if t == 1 {
                streetFocus = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(16), tolerance: .milliseconds(1))
        }
    }

    private func cancelStreetFocus() {
        streetFocus = nil
    }

    private func locate() {
        panel.tour.pickedBlock()
        browsing = false
        streetFocus = nil
        model.followLocation()
        if panel.section == .risk { panel.returnHome() }
        recenter()
    }

    /// Pans to your car at the usual zoom and tilt, so the map only slides.
    private func showCar() {
        guard let car = model.parking.session?.coordinate else { return }
        isMapAway = true
        withAnimation(.smooth(duration: 1.1)) {
            camera = .camera(MapCamera(centerCoordinate: car, distance: 1100, heading: 0, pitch: 35))
        }
    }

    /// True when `coordinate` is near the middle of the map as it rests now.
    private func isInView(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard let resting = liveCamera.camera else { return false }
        let center = resting.centerCoordinate
        let distance = CLLocation(latitude: center.latitude, longitude: center.longitude)
            .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        return distance < resting.distance * 0.35
    }

    /// Shows where a ticket was written: its corner, its block or its whole street. From
    /// Show on Map, a panel pulled all the way up comes down to its middle height first.
    private func showPlace(_ place: TicketPlace, lowersPanel: Bool = false) {
        if lowersPanel, place.isMappable, panel.size == .full { panel.size = .summary }
        switch place {
        case .corner(_, _, let point):
            isMapAway = true
            withAnimation(.smooth(duration: 1.1)) {
                camera = .camera(MapCamera(centerCoordinate: point, distance: 900, heading: 0, pitch: 35))
            }
        case .block(let block):
            fit([block])
        case .street(let street):
            show(street, source: model.locationMap)
        case .unplaced:
            break
        }
    }

    /// Fits every block of `street` in the part of the map you can see.
    private func show(_ street: StreetEntry, source: CityRiskMap? = nil) {
        guard let city = source ?? model.city else { return }
        fit(street.blockIDs.compactMap { city.blocks.indices.contains($0) ? city.blocks[$0] : nil })
    }

    /// Fits `blocks` in the part of the map you can see.
    private func fit(_ blocks: [StreetBlock]) {
        let points = blocks.flatMap { $0.lines.joined() }.map(MKMapPoint.init)
        guard let first = points.first else { return }
        var rect = MKMapRect(origin: first, size: MKMapSize())
        for point in points.dropFirst() {
            rect = rect.union(MKMapRect(origin: point, size: MKMapSize()))
        }
        // A margin around it, and never closer in than a couple of blocks.
        let margin = max(rect.width, rect.height) * 0.12 + 150 * MKMapPointsPerMeterAtLatitude(first.coordinate.latitude)
        isMapAway = true
        withAnimation(.smooth(duration: 1.1)) {
            camera = .rect(rect.insetBy(dx: -margin, dy: -margin))
        }
    }

    private func recenter() {
        isMapAway = false
        guard let target = model.searchedAddress?.coordinate ?? model.focusedBlock?.center ?? model.location.location?.coordinate else { return }
        withAnimation(reveal.enteringHome ? nil : .smooth(duration: 1.1)) {
            camera = .camera(MapCamera(centerCoordinate: target, distance: 1100, heading: 0, pitch: 35))
        }
    }

    /// Risk depends on the hour, so keep "now" fresh while the screen is open.
    private func keepTime() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            model.now = .now
            if scenePhase == .active, model.garage.monitorsTickets {
                await model.garage.refreshIfStale()
            }
        }
    }
}

/// Observe touch-down without claiming the touch from MapKit or the panel.
private struct ObserveTouch: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.delegate = context.coordinator
        return tap
    }

    func updateUIGestureRecognizer(_ recognizer: UITapGestureRecognizer, context: Context) {
        context.coordinator.action = action
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var action: (() -> Void)?

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            action?()
            return false
        }
    }
}

/// Holds the live camera without making the screen redraw on every frame.
private final class CameraHolder {
    var camera: MapCamera?
}

/// The window's real shape, including hardware in its corners.
struct ScreenLayout {
    let window: CGSize
    let safe: EdgeInsets
    /// A camera-and-status column in the top-trailing corner, like the iPhone Duo's;
    /// zero when there isn't one.
    let column: CGSize

    init(_ proxy: GeometryProxy) {
        let safe = proxy.safeAreaInsets
        self.safe = safe
        window = CGSize(
            width: proxy.size.width + safe.leading + safe.trailing,
            height: proxy.size.height + safe.top + safe.bottom
        )
        // A rounded screen corner reports a square inset; the column is taller than wide.
        let corner = proxy.containerCornerInsets.topTrailing
        column = corner.height > corner.width + 8 ? corner : .zero
    }

    /// On a narrow screen the summary stops this far below the top, leaving a band
    /// of map under the status bar or the camera column.
    var summaryCeiling: CGFloat {
        (column == .zero ? safe.top + 8 : column.height + 10) + 97
    }

    /// The floating rail lines up under the camera column when there is one.
    var railTrailing: CGFloat {
        column == .zero ? safe.trailing + 16 : max(12, (column.width - PanelRail.width) / 2)
    }

    func mapButtons(inPanel: Bool, vertical: Bool) -> MapButtonFrames {
        // Match the Duo's 48-point navigation controls below its status column.
        let diameter: CGFloat = column == .zero ? 44 : 48
        let trailing = column == .zero ? railTrailing + (PanelRail.width - diameter) / 2 : 24
        let top = column == .zero ? safe.top + 16 : column.height
        let profile = CGRect(x: window.width - trailing - diameter, y: top, width: diameter, height: diameter)
        let rail = RailLayer.railFrame(window: window, inPanel: inPanel, vertical: vertical, trailing: railTrailing, bottom: railBottom)
        return MapButtonFrames(profile: profile, railTop: vertical ? rail.minY : .infinity, statusColumn: column)
    }

    var railBottom: CGFloat { max(safe.bottom, 12) + 8 }
}

/// Hinge availability persists through changes between the two displays.
/// Listen only until the first hinge is reported, ignoring angle changes.
private struct HingeDetection: ViewModifier {
    let panel: PanelModel

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange(isEnabled: !panel.verticalTabs) { _, context in
                if context.hinge != nil { panel.verticalTabs = true }
            }
        } else {
            content
        }
    }
}

/// On a wide screen, float the panel along the leading edge at a comfortable
/// reading width instead of stretching it across the map.
private struct LeadingPanelPlacement: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content
                .presentationPlacement(.leading)
                .presentationSizing(PanelSizing())
        } else {
            content
        }
    }
}

private struct PanelSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 390, height: nil)
    }
}

#Preview {
    RiskHomeView(model: RiskModel(), reveal: AccountReveal(), onSignOut: {})
        .environment(AccountSession())
}
