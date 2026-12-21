import MapKit
import SwiftUI

enum MapAppearance: String { case curbWatch, classic }

/// Only explicit camera requests drive the map. Updating the street layer must never
/// undo a gesture, even if a GPS response or a change of hour arrives during a pan.
struct RiskMapView: UIViewRepresentable {
    let model: RiskModel
    struct CameraRequest {
        let id = UUID()
        let position: MapCameraPosition
    }
    let camera: CameraRequest
    var insets = EdgeInsets()
    let appearance: MapAppearance
    var keepSelectionVisible = true
    var street: StreetEntry?
    var preview: StreetPreview?
    var ticket: TicketPlace?
    var car: CLLocationCoordinate2D?
    var onCarTap: () -> Void = {}
    var onMapUnavailable: (Bool) -> Void = { _ in }
    var onCameraChange: (MapCamera) -> Void = { _ in }
    let onTap: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.insetsLayoutMarginsFromSafeArea = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        for other in map.gestureRecognizers ?? [] {
            if let double = other as? UITapGestureRecognizer, double.numberOfTapsRequired == 2 {
                tap.require(toFail: double)
            }
        }
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.view = self
        let margins = UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        coordinator.updateMargins(margins, on: map, reduceMotion: context.environment.accessibilityReduceMotion,
                                  newCamera: coordinator.request != camera.id)
        map.showsUserLocation = model.location.authorization == .allowed
        coordinator.updateStreets(map)
        coordinator.updateSelection(map)
        if coordinator.request != camera.id {
            let animated = coordinator.request != nil && context.transaction.animation != nil
            coordinator.request = camera.id
            let camera = camera.position
            if let target = camera.camera {
                map.setCamera(MKMapCamera(lookingAtCenter: target.centerCoordinate,
                                          fromDistance: target.distance, pitch: target.pitch,
                                          heading: target.heading), animated: animated)
            } else if let region = camera.region {
                map.setRegion(region, animated: animated)
            } else if let rect = camera.rect {
                map.setVisibleMapRect(rect, animated: animated)
            }
        }
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.marginTask?.cancel()
        coordinator.tileTask?.cancel()
        coordinator.tapTask?.cancel()
        map.delegate = nil
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var view: RiskMapView
        var request: UUID?
        private var streets: StreetLayer?
        private var revision: Int?
        private var configuredStyle: Bool?
        private var highlights: [Highlight] = []
        private var pins: [Pin] = []
        private var selection: Selection?

        init(_ view: RiskMapView) { self.view = view }

        private var targetMargins: UIEdgeInsets?
        var tileTask: Task<Void, Never>?
        var tapTask: Task<Void, Never>?
        var marginTask: Task<Void, Never>?

        // Moving the logo margins alone doesn't move the camera. Ease the current
        // framing into the space above the bottom sheet, preserving zoom and bearing.
        func updateMargins(_ target: UIEdgeInsets, on map: MKMapView, reduceMotion: Bool, newCamera: Bool = false) {
            if newCamera { tapTask?.cancel(); finishMargins(on: map) }
            guard targetMargins != target else { return }
            marginTask?.cancel()
            let start = map.layoutMargins
            defer { targetMargins = target }
            guard !newCamera, targetMargins != nil, start.top == target.top,
                  start.left == 0, target.left == 0, start.right == target.right,
                  abs(target.bottom - start.bottom) > 60 else {
                map.layoutMargins = target
                return
            }
            let camera = map.camera
            let origin = MKMapPoint(camera.centerCoordinate)
            var destination = origin
            if target.bottom > start.bottom, view.keepSelectionVisible,
               let focus = view.model.searchedAddress?.coordinate ?? view.model.focusedBlock?.center,
               map.bounds.inset(by: start).contains(map.convert(focus, toPointTo: map)) {
                destination = MKMapPoint(focus)
            }
            marginTask = Task { @MainActor [weak map] in
                let began = CACurrentMediaTime()
                while !Task.isCancelled, let map {
                    let fraction = reduceMotion ? 1 : min(1, (CACurrentMediaTime() - began) / 0.23)
                    let progress = 1 - pow(1 - fraction, 3)
                    var frame = target
                    frame.bottom = start.bottom + (target.bottom - start.bottom) * progress
                    map.layoutMargins = fraction == 1 ? target : frame
                    map.layoutIfNeeded()
                    let point = MKMapPoint(x: origin.x + (destination.x - origin.x) * progress,
                                           y: origin.y + (destination.y - origin.y) * progress)
                    let next = MKMapCamera(lookingAtCenter: point.coordinate,
                                           fromDistance: camera.centerCoordinateDistance,
                                           pitch: camera.pitch, heading: camera.heading)
                    map.setCamera(next, animated: false)
                    if fraction == 1 { break }
                    try? await Task.sleep(for: .milliseconds(12))
                }
            }
        }

        private func finishMargins(on map: MKMapView) {
            marginTask?.cancel()
            marginTask = nil
            if let targetMargins, map.layoutMargins != targetMargins { map.layoutMargins = targetMargins }
        }

        private func visibleArea(on map: MKMapView, index: StreetIndex?) -> StreetIndex.Coverage? {
            let frame = map.bounds.inset(by: map.layoutMargins)
            let point = map.convert(CGPoint(x: frame.midX, y: frame.midY), toCoordinateFrom: map)
            let focus = !frame.isEmpty && CLLocationCoordinate2DIsValid(point) ? MKMapPoint(point) : nil
            return index?.visible(in: map.visibleMapRect, focus: focus)
        }

        func updateStreets(_ map: MKMapView) {
            let custom = view.appearance == .curbWatch
            if configuredStyle != custom {
                configuredStyle = custom
                let configuration = MKStandardMapConfiguration(
                    elevationStyle: .flat, emphasisStyle: custom ? .default : .muted)
                configuration.pointOfInterestFilter = custom
                    ? MKPointOfInterestFilter(including: [.park, .library, .museum, .stadium])
                    : .excludingAll
                map.preferredConfiguration = configuration
            }
            guard let index = view.model.maps.index, let area = visibleArea(on: map, index: index),
                  let zone = index.releases[area.code].flatMap({ TimeZone(identifier: $0.header.timeZone) }) else {
                if let streets {
                    map.removeOverlay(streets)
                    self.streets = nil
                    requestVisibleTiles(map)
                }
                return
            }
            let model = view.model
            let window = CityClock(timeZone: zone)
                .window(startingAt: model.now, hours: model.stayHours)
            let nearby = model.online && model.ticketCity == area.code
            let nearbyRevision = nearby ? model.mapRevision : nil
            let sameBase = streets?.area.code == area.code && streets?.window == window
                && streets?.custom == custom && streets?.index === index
            guard !sameBase || revision != nearbyRevision else { return }
            revision = nearbyRevision
            var overrides: [String: Int] = [:]
            if nearby, let city = model.locationMap {
                for block in city.blocks {
                    if let key = block.key {
                        overrides[key] = city.activity(for: block, in: window)?.level.rawValue ?? -1
                    }
                }
            }
            // GPS can refresh without a single color changing. Keep MapKit's
            // painted tiles (and outstanding downloads) in that case.
            if sameBase, streets?.overrides == overrides { return }
            let previous = streets
            let layer = StreetLayer(index: index, area: area, window: window, custom: custom, overrides: overrides)
            streets = layer
            map.insertOverlay(layer, at: 0, level: .aboveRoads)
            if let previous { map.removeOverlay(previous) }
            requestVisibleTiles(map)
        }

        // A brief debounce avoids downloading the cities passed during a flyover.
        // Refresh only the current renderer, including when a previous pan filled
        // the cache after MapKit had already painted a blank rectangle.
        private func requestVisibleTiles(_ map: MKMapView) {
            tileTask?.cancel()
            tileTask = Task { @MainActor [weak self, weak map, weak layer = streets] in
                guard !Task.isCancelled else { return }
                self?.view.onMapUnavailable(false)
                guard let self, let layer else { return }
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let rect = map?.visibleMapRect else { return }
                var lastPaint = CACurrentMediaTime()
                for attempt in 0...1 {
                    guard !Task.isCancelled, self.streets === layer else { return }
                    do {
                        try await self.view.model.maps.prepare(code: layer.area.code, rect: rect) { [weak self, weak map] in
                            guard !Task.isCancelled, self?.streets === layer,
                                  CACurrentMediaTime() - lastPaint > 0.35 else { return }
                            map?.renderer(for: layer)?.setNeedsDisplay(rect)
                            lastPaint = CACurrentMediaTime()
                        }
                        break
                    } catch {
                        guard !Task.isCancelled, self.streets === layer else { return }
                        if attempt == 0, OfflineMaps.canRetry(error) {
                            try? await Task.sleep(for: .seconds(1))
                            continue
                        }
                        self.view.onMapUnavailable(true)
                        break
                    }
                }
                guard !Task.isCancelled, self.streets === layer else { return }
                map?.renderer(for: layer)?.setNeedsDisplay(rect)
            }
        }

        private struct Selection: Equatable {
            let revision: Int
            let focused: StreetBlock?
            let level: RiskLevel?
            let street: StreetEntry?
            let address: SearchAddress?
            let ticket: TicketPlace?
            let car: CGPoint?
            let parked: StreetBlock?
            let window: HourWindow?
            let custom: Bool
            let close: Bool
        }

        func updateSelection(_ map: MKMapView) {
            let model = view.model
            let block = model.focusedBlock
            let custom = view.appearance == .curbWatch
            let close = map.region.span.longitudeDelta < 0.024
            let next = Selection(revision: model.mapRevision, focused: block, level: block.flatMap { model.risk(for: $0)?.level },
                                 street: view.street, address: model.searchedAddress, ticket: view.ticket, car: view.car.map { CGPoint(x: $0.longitude, y: $0.latitude) },
                                 parked: model.parkedBlock, window: model.stayWindow, custom: custom, close: close)
            guard selection != next else { return }
            selection = next
            map.removeAnnotations(pins)
            map.removeOverlays(highlights.map(\.shape))
            pins = []
            highlights = []
            if let car = view.car { pins.append(Pin(car, .car)) }
            if let pin = view.ticket?.pin { pins.append(Pin(pin, .ticket)) }
            if view.street == nil, view.ticket == nil, let address = next.address {
                pins.append(Pin(address.coordinate, .address(address.title)))
            } else if custom, close, view.street == nil, view.ticket == nil, let block, block != next.parked {
                // Keep the borough in the panel and the street name on the small sign.
                let label = block.streetName.components(separatedBy: " · ")[0]
                pins.append(Pin(block.center, .sign(label, block.number)))
            }
            map.addAnnotations(pins)
            guard let city = model.city ?? view.preview?.map else { return }
            func draw(_ ids: [Int], width: CGFloat, color: UIColor? = nil, dashed: Bool = false, source: CityRiskMap? = nil) {
                let city = source ?? city
                let blocks = ids.compactMap { city.blocks.indices.contains($0) ? city.blocks[$0] : nil }
                let window = CityClock(timeZone: city.timeZone).window(startingAt: model.now, hours: model.stayHours)
                let groups = Dictionary(grouping: blocks) { color ?? UIColor(city.activity(for: $0, in: window)?.level.color ?? .gray) }
                for (tint, group) in groups {
                    let lines = group.flatMap(\.lines).map { MKPolyline(coordinates: $0, count: $0.count) }
                    highlights.append(Highlight(lines, color: tint, width: width, dashed: dashed))
                }
            }
            // Draw the nearby fallback only when the catalog overlay covers a different city.
            if close && city.streetsOnly && streets?.area.code != model.displayedCityCode {
                draw(Array(city.blocks.indices), width: 3, color: UIColor.systemGray.withAlphaComponent(0.7))
            }
            if let street = view.street { draw(street.blockIDs, width: 7, source: view.preview?.map) }
            if let block {
                draw([block.id], width: 15, color: .white)
                if custom { draw([block.id], width: 12, color: UIColor(red: 0.04, green: 0.16, blue: 0.21, alpha: 1)) }
                draw([block.id], width: 9)
                if custom && close { draw([block.id], width: 1.4, color: .white, dashed: true) }
            }
            if let ticket = view.ticket, let source = model.locationMap {
                draw(ticket.highlightedBlockIDs, width: 13, color: .white, source: source)
                draw(ticket.highlightedBlockIDs, width: 7, color: source.streetsOnly ? .systemGray : UIColor(Color.accentColor), source: source)
            }
            map.addOverlays(highlights.map(\.shape), level: .aboveLabels)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let streets = overlay as? StreetLayer { return StreetRenderer(streets) }
            guard let line = highlights.first(where: { $0.shape === overlay }) else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKMultiPolylineRenderer(multiPolyline: line.shape)
            renderer.strokeColor = line.color
            renderer.lineWidth = line.width
            renderer.lineCap = line.dashed ? .butt : .round
            renderer.lineJoin = .round
            if line.dashed { renderer.lineDashPattern = [4, 6] }
            return renderer
        }

        func mapViewDidChangeVisibleRegion(_ map: MKMapView) {
            if streets?.area.code != visibleArea(on: map, index: view.model.maps.index)?.code {
                updateStreets(map)
            }
            let current = map.camera
            let camera = MapCamera(centerCoordinate: current.centerCoordinate, distance: current.centerCoordinateDistance,
                                   heading: current.heading, pitch: current.pitch)
            Task { @MainActor [weak self] in self?.view.onCameraChange(camera) }
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            updateSelection(map)
            mapViewDidChangeVisibleRegion(map)
            if streets != nil { requestVisibleTiles(map) }
        }

        func mapView(_ map: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? Pin else { return nil }
            let marker = MKAnnotationView(annotation: pin, reuseIdentifier: nil)
            let content = UIHostingConfiguration {
                switch pin.kind {
                case .car: CarMarker().accessibilityLabel("Your car")
                case .ticket: TicketMarker()
                case .address(let title):
                    Image(systemName: "mappin.circle.fill")
                        .font(.system(size: 34))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .shadow(radius: 2)
                        .accessibilityLabel(Text(verbatim: title))
                case let .sign(name, number): BlockSign(name: name, number: number).fixedSize()
                }
            }.margins(.all, 0).makeContentView()
            let size = content.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            marker.frame.size = size
            content.frame = marker.bounds
            content.isUserInteractionEnabled = false
            marker.addSubview(content)
            marker.displayPriority = .required
            if case .sign = pin.kind { marker.centerOffset.y = -size.height / 2 }
            if case .car = pin.kind {
                marker.accessibilityLabel = String(localized: "Your car")
                marker.accessibilityTraits = .button
            } else { marker.isUserInteractionEnabled = false }
            return marker
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            guard let pin = view.annotation as? Pin, case .car = pin.kind else { return }
            map.deselectAnnotation(pin, animated: false)
            self.view.onCarTap()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if let map = gestureRecognizer.view as? MKMapView { finishMargins(on: map) }
            var target = touch.view
            while let current = target {
                if current is MKAnnotationView || current is UIControl { return false }
                target = current.superview
            }
            return true
        }

        @objc func tap(_ sender: UITapGestureRecognizer) {
            guard let map = sender.view as? MKMapView else { return }
            let coordinate = map.convert(sender.location(in: map), toCoordinateFrom: map)
            tapTask?.cancel()
            tapTask = Task { @MainActor [weak self] in
                try? await self?.view.model.maps.prepare(around: coordinate, radius: 40)
                guard !Task.isCancelled else { return }
                self?.view.onTap(coordinate)
            }
        }
    }
}

private final class Pin: NSObject, MKAnnotation {
    enum Kind { case car, ticket, address(String), sign(String, Int) }
    let coordinate: CLLocationCoordinate2D
    let kind: Kind
    init(_ coordinate: CLLocationCoordinate2D, _ kind: Kind) {
        self.coordinate = coordinate
        self.kind = kind
    }
}

private struct Highlight {
    let shape: MKMultiPolyline
    let color: UIColor
    let width: CGFloat
    let dashed: Bool
    init(_ lines: [MKPolyline], color: UIColor, width: CGFloat, dashed: Bool) {
        shape = MKMultiPolyline(lines)
        self.color = color
        self.width = width
        self.dashed = dashed
    }
}

/// A miniature enamel street blade at the centre of the selected block.
/// The short post leaves space for the user location dot below the sign.
private struct BlockSign: View {
    let name: String
    let number: Int

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().frame(width: 3, height: 3)
                Text(name)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                if number > 0 {
                    Text(verbatim: String(number))
                        .font(.system(.caption, design: .rounded, weight: .heavy))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.17), in: .rect(cornerRadius: 4))
                }
                Circle().frame(width: 3, height: 3)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(red: 0.02, green: 0.31, blue: 0.29).gradient, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 1.2).padding(2)
            }
            .frame(maxWidth: 222)
            Rectangle()
                .fill(.linearGradient(colors: [.gray, .white, .gray], startPoint: .leading, endPoint: .trailing))
                .frame(width: 4, height: 12)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .shadow(color: .black.opacity(0.24), radius: 3, y: 2)
        .padding(.bottom, 12)
    }
}

/// The pin where you parked.
private struct CarMarker: View {
    var body: some View {
        Image(systemName: "car.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color.accentColor.gradient, in: .circle)
            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            .contentShape(.circle)
    }
}

/// The pin at the corner a ticket names.
private struct TicketMarker: View {
    var body: some View {
        Image(systemName: "ticket.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Color.accentColor.gradient, in: .circle)
            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Where the ticket was written")
    }
}

extension MKCoordinateRegion {
    /// Downtown Syracuse through University Hill.
    static let syracuse = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 43.0445, longitude: -76.1440),
        span: MKCoordinateSpan(latitudeDelta: 0.035, longitudeDelta: 0.035)
    )
}
