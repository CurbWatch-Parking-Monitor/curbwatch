import MapKit
import SwiftUI

/// The main screen: a full-screen map with the panel over it.
///
/// The panel is a system sheet that never goes away. On a narrow screen (iPhone,
/// folded iPhone Duo) it floats at the bottom with the rail (Risk, Parked, locate,
/// search) on its bottom-trailing corner, hidden while the panel is collapsed so the
/// map is clear. On a wide one (unfolded iPhone Duo) it floats along the leading edge
/// and the rail floats in the map's bottom-trailing corner. The rail has a layer of
/// its own above the sheet, so it never moves while the panel does. Drag the panel down to see more of
/// the map, up for every detail, exactly like Apple Maps. Folding keeps all state.
struct RiskHomeView: View {
    @State private var model = RiskModel()
    @State private var panel = PanelModel()
    @State private var camera: MapCameraPosition = .region(.syracuse)
    /// The map was moved to show a street or your car, so it goes back to your
    /// block after.
    @State private var isMapAway = false
    /// Where the map last came to rest. Not observed: the screen doesn't need to
    /// redraw every time the map stops moving.
    @State private var restingCamera = CameraHolder()
    @State private var railOverlay = RailOverlay()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let screen = ScreenLayout(proxy)
            ZStack(alignment: .bottomTrailing) {
                RiskMapView(
                    model: model, camera: $camera, street: panel.openStreet, ticket: openTicketPlace,
                    car: model.parking.session?.coordinate, onCarTap: { panel.showSection(.parked) },
                    onCameraChange: { restingCamera.camera = $0 }
                ) { coordinate in
                    model.selectBlock(near: coordinate)
                    panel.returnHome()
                }
                .safeAreaPadding(mapInsets(on: screen))
            }
            // While the panel is collapsed, your stay's countdown floats in the top
            // corner; opening the panel shows it there instead.
            .overlay(alignment: .topLeading) { timerChip(on: screen) }
            // Lay out in window coordinates: the map runs edge to edge, and the
            // buttons are placed against the real screen corners.
            .ignoresSafeArea()
            .onChange(of: summaryLimit(on: screen), initial: true) { _, limit in
                panel.maxSummaryHeight = limit
            }
            .onChange(of: isPanelAtBottom(on: screen), initial: true) { _, atBottom in
                panel.peekTuck = atBottom ? Self.bottomPanelTuck : 0
                panel.hasRail = atBottom
            }
            // A narrow screen has no map beside the list, so opening a street shows it
            // on the map above the panel (the panel keeps its height).
            .onChange(of: panel.openStreet) { _, street in
                if let street, isPanelAtBottom(on: screen) {
                    show(street)
                } else if street == nil, isMapAway, panel.openTicket == nil {
                    recenter()
                }
            }
        }
        // The keyboard belongs to the panel; the map must not move for it.
        .ignoresSafeArea(.keyboard)
        // The rail gets a layer of its own above the panel's sheet.
        .background {
            WindowReader { window in
                railOverlay.attach(to: window, content: RailLayer(model: model, panel: panel, overlay: railOverlay, onLocate: locate))
            }
        }
        .sheet(isPresented: .constant(true)) {
            RiskPanel(model: model, panel: panel, onLocate: locate, onShowCar: showCar) { place in
                showPlace(place, lowersPanel: true)
            }
                .presentationDetents(panel.detents, selection: $panel.detent)
                // The map stays live and undimmed at every height, as in Maps.
                .presentationBackgroundInteraction(.enabled(upThrough: .large))
                // Lists scroll in place at the middle height; drag the header to resize.
                // The risk and parked pages keep the usual sheet behaviour, where
                // pulling up reveals the details first.
                .presentationContentInteraction(panelResizes ? .resizes : .scrolls)
                .presentationDragIndicator(.visible)
                .presentationBackground { PanelBackdrop() }
                .background {
                    PanelSheetGlass(generation: panel.detentGeneration, size: panel.size, resizes: panelResizes, colorScheme: colorScheme)
                }
                .interactiveDismissDisabled()
                .modifier(LeadingPanelPlacement())
        }
        .task {
            await model.load()
            #if DEBUG
            VehiclesDemo.open(in: panel)
            #endif
        }
        .task { await keepTime() }
        .onChange(of: model.focusedBlock?.id) { recenter() }
        // The Parked section shows your car, moving the map only if the car is out
        // of view; leaving it, or the spot, comes back to you.
        .onChange(of: panel.section) { _, section in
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
        .onChange(of: model.location.location == nil) { recenter() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            model.now = .now
            model.location.refreshAuthorization()
            if panel.section == .vehicles { checkVehiclesIfStale() }
        }
    }

    /// Your stay's countdown, shown only while the panel is collapsed.
    private func timerChip(on screen: ScreenLayout) -> some View {
        let session = panel.size == .peek ? model.parking.session : nil
        return ZStack {
            if let session {
                ParkingTimerChip(session: session, timeZone: model.clock?.calendar.timeZone) {
                    panel.showSection(.parked)
                }
                .transition(.blurReplace.combined(with: .scale(0.85, anchor: .topLeading)))
            }
        }
        .padding(.top, max(screen.safe.top, 12) + 6)
        .padding(.leading, screen.safe.leading + 16)
        // Never under the status column or past the trailing edge.
        .padding(.trailing, max(screen.safe.trailing, screen.column.width) + 16)
        .animation(.smooth(duration: 0.3), value: session == nil)
    }

    /// Whether dragging the panel's content resizes it (risk and parked pages) or scrolls
    /// it (lists).
    private var panelResizes: Bool {
        switch panel.section {
        case .risk: panel.page == .home
        case .parked: true
        case .vehicles: panel.vehiclePage == .list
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
    /// These depend only on the screen and the panel's width, never on how far the
    /// panel is pulled up: the map stays perfectly still while the panel moves, as in
    /// Apple Maps. Along the bottom they leave room for the summary, the height the
    /// panel usually rests at.
    private func mapInsets(on screen: ScreenLayout) -> EdgeInsets {
        if isPanelAtBottom(on: screen) {
            let summaryCover = summaryLimit(on: screen) + screen.safe.bottom + 8
            return EdgeInsets(top: screen.safe.top, leading: 0, bottom: summaryCover, trailing: 0)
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

    private func locate() {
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
        guard let resting = restingCamera.camera else { return false }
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
            show(street)
        case .unplaced:
            break
        }
    }

    /// Fits every block of `street` in the part of the map you can see.
    private func show(_ street: StreetEntry) {
        guard let city = model.city else { return }
        fit(street.blockIDs.map { city.blocks[$0] })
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
        guard let target = model.focusedBlock?.center ?? model.location.location?.coordinate else { return }
        withAnimation(.smooth(duration: 1.1)) {
            camera = .camera(MapCamera(centerCoordinate: target, distance: 1100, heading: 0, pitch: 35))
        }
    }

    /// Risk depends on the hour, so keep "now" fresh while the screen is open.
    private func keepTime() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            model.now = .now
        }
    }
}

/// Holds the map's resting camera without making the screen redraw when it changes.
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

    var railBottom: CGFloat { max(safe.bottom, 12) + 8 }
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
    RiskHomeView()
}
