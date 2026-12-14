import MapKit
import SwiftUI

enum MapAppearance: String {
    case curbWatch, classic

    // Keep the underlying map configurations stable through layout changes.
    @MainActor private static let classicStyle = MapStyle.standard(
        elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)
    @MainActor private static let streetStyle = MapStyle.standard(
        elevation: .flat, pointsOfInterest: .including([.park, .library, .museum, .stadium]))

    @MainActor var base: MapStyle { self == .classic ? Self.classicStyle : Self.streetStyle }
}

/// The city map: every block in view coloured by risk, your block outlined. Pan
/// or zoom and the streets you move to fill in. Tap any street to check it.
struct RiskMapView: View {
    let model: RiskModel
    @Binding var camera: MapCameraPosition
    let appearance: MapAppearance
    /// The street open in the panel, drawn bolder.
    var street: StreetEntry?
    /// Where the ticket open in the panel was written: drawn bold, pinned at a corner.
    var ticket: TicketPlace?
    /// Where you parked, if you have.
    var car: CLLocationCoordinate2D?
    var onCarTap: () -> Void = {}
    /// Live camera, so a gesture can stop a move at its current position.
    var onCameraChange: (MapCamera) -> Void = { _ in }
    /// Called with the map coordinate under a tap.
    let onTap: (CLLocationCoordinate2D) -> Void

    /// Buffered street coverage, independent of sheet layout and camera animation frames.
    @State private var area: MapArea?
    @State private var ink = StreetInk()

    var body: some View {
        let custom = appearance == .curbWatch
        let lines = ink.lines(for: model, area: area, street: street, ticket: ticket)
        // Thinner lines as you zoom out over more streets.
        let span = area?.longitudeSpan ?? 0
        let lineWidth: CGFloat = span > 0.09 ? 2 : span > 0.03 ? 3.5 : 5
        let casing = Color(red: 0.04, green: 0.16, blue: 0.21)
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let car {
                    Annotation("Your car", coordinate: car) {
                        Button(action: onCarTap) { CarMarker() }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Your car")
                    }
                    .annotationTitles(.hidden)
                }
                if custom, span < 0.035, street == nil, ticket == nil,
                   let block = model.focusedBlock, block.id != model.parkedBlock?.id {
                    Annotation(block.streetName, coordinate: block.center, anchor: .bottom) {
                        BlockSign(name: block.streetName, number: block.number)
                            .allowsHitTesting(false)
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(lines.others) { segment in
                    let width = lineWidth * (segment.level == .low ? 1.12 : 1)
                    if custom {
                        // Faint dotted blocks have no recorded tickets. Keep street
                        // labels above the ink and the selected block above both.
                        segment.polyline
                            .stroke(segment.color.opacity(segment.hasHistory ? 0.68 : 0.46),
                                    style: StrokeStyle(lineWidth: width * (segment.hasHistory ? 0.68 : 0.42), lineCap: .round,
                                                       lineJoin: .round, dash: segment.hasHistory ? [] : [0.5, 5]))
                            .mapOverlayLevel(level: .aboveRoads)
                    } else {
                        segment.polyline
                            .stroke(segment.color.opacity(segment.hasHistory ? 0.85 : 0.35),
                                    style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    }
                }
                ForEach(lines.onStreet) { segment in
                    segment.polyline
                        .stroke(segment.color, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                }
                ForEach(lines.focused) { segment in
                    segment.polyline
                        .stroke(.white, style: StrokeStyle(lineWidth: 15, lineCap: .round, lineJoin: .round))
                }
                if custom {
                    ForEach(lines.focused) { segment in
                        segment.polyline
                            .stroke(casing, style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
                    }
                }
                ForEach(lines.focused) { segment in
                    segment.polyline
                        .stroke(segment.color, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                }
                if custom, span < 0.035 {
                    ForEach(lines.focused) { segment in
                        segment.polyline
                            .stroke(.white.opacity(0.94), style: StrokeStyle(lineWidth: 1.4, lineCap: .butt, dash: [4, 6]))
                    }
                }
                // The ticket's place, above everything: in the tint, on a white halo.
                ForEach(lines.ticketPlace) { segment in
                    segment.polyline
                        .stroke(.white, style: StrokeStyle(lineWidth: 13, lineCap: .round, lineJoin: .round))
                }
                ForEach(lines.ticketPlace) { segment in
                    segment.polyline
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                }
                if let pin = ticket?.pin {
                    Annotation("Ticket location", coordinate: pin) {
                        TicketMarker()
                    }
                    .annotationTitles(.hidden)
                }
            }
            // Flat, so 3D buildings never hide the coloured streets.
            .mapStyle(appearance.base)
            .onMapCameraChange(frequency: .continuous) { context in
                onCameraChange(context.camera)
                // A display resize can expose new streets long before the camera stops.
                updateCoverage(context.region, settled: false)
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                updateCoverage(context.region, settled: true)
            }
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) {
                    onTap(coordinate)
                }
            }
        }
    }

    private func updateCoverage(_ region: MKCoordinateRegion, settled: Bool) {
        let visible = MapArea(center: region.center, latitudeSpan: region.span.latitudeDelta,
                              longitudeSpan: region.span.longitudeDelta)
        guard visible.latitudeSpan > 0, visible.longitudeSpan > 0,
              CLLocationCoordinate2DIsValid(visible.center) else { return }
        let next = visible.buffered
        if !settled {
            guard next.longitudeSpan <= RiskModel.maxStreetMapSpan,
                  area?.covers(visible) != true else { return }
        }
        if area != next { area = next }
    }
}

extension MapArea {
    var buffered: MapArea {
        MapArea(center: center, latitudeSpan: latitudeSpan * 1.5, longitudeSpan: longitudeSpan * 1.5)
    }

    /// Refresh just before running out of the margin, or when zooming in far
    /// enough that the 200 closest blocks may describe the wrong part of town.
    func covers(_ visible: MapArea) -> Bool {
        func fits(_ offset: Double, _ span: Double, _ available: Double) -> Bool {
            available <= span * 2 && abs(offset) + span * 0.55 <= available / 2
        }
        return fits(center.latitude - visible.center.latitude, visible.latitudeSpan, latitudeSpan)
            && fits(center.longitude - visible.center.longitude, visible.longitudeSpan, longitudeSpan)
    }
}

/// Cache just the current drawing. Folding changes the safe area and panel several
/// times, but those layout passes don't change the ticket history or street shapes.
@MainActor
private final class StreetInk {
    struct Line: Identifiable {
        let id: String
        let polyline: MapPolyline
        let level: RiskLevel
        let hasHistory: Bool
        var color: Color { hasHistory ? level.color : .gray }
    }

    struct Lines {
        var others: [Line] = []
        var onStreet: [Line] = []
        var focused: [Line] = []
        var ticketPlace: [Line] = []
    }

    private struct Key: Equatable {
        let revision: Int
        let area: MapArea
        let window: HourWindow
        let block: Int?
        let street: StreetEntry?
        let ticket: TicketPlace?
    }

    private var key: Key?
    private var drawing = Lines()
    private var shapes: [String: MapPolyline] = [:]

    func lines(for model: RiskModel, area: MapArea?, street: StreetEntry?, ticket: TicketPlace?) -> Lines {
        let next = area.flatMap { area in
            model.stayWindow.map { Key(revision: model.mapRevision, area: area, window: $0, block: model.focusedBlock?.id, street: street, ticket: ticket) }
        }
        // Until MapKit reports its region, the fallback follows the GPS location.
        if let next, key == next { return drawing }

        var result = Lines()
        var visible: [String: MapPolyline] = [:]
        for segment in model.mapSegments(in: area, street: street, ticket: ticket) {
            let shape = shapes[segment.id] ?? MapPolyline(coordinates: segment.coordinates)
            visible[segment.id] = shape
            let line = Line(id: segment.id, polyline: shape, level: segment.level, hasHistory: segment.hasHistory)
            if segment.isFocused { result.focused.append(line) }
            if segment.isTicketPlace { result.ticketPlace.append(line) }
            if segment.isFocused || segment.isTicketPlace { continue }
            if segment.isOnStreet { result.onStreet.append(line) } else { result.others.append(line) }
        }
        shapes = visible
        drawing = result
        key = next
        return result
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
