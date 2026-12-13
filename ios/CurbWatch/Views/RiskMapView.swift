import MapKit
import SwiftUI

/// The city map: every block in view coloured by risk, your block outlined. Pan
/// or zoom and the streets you move to fill in. Tap any street to check it.
struct RiskMapView: View {
    let model: RiskModel
    @Binding var camera: MapCameraPosition
    /// The street open in the panel, drawn bolder.
    var street: StreetEntry?
    /// Where the ticket open in the panel was written: drawn bold, pinned at a corner.
    var ticket: TicketPlace?
    /// Where you parked, if you have.
    var car: CLLocationCoordinate2D?
    var onCarTap: () -> Void = {}
    /// Where the camera came to rest after any move, yours or the app's.
    var onCameraChange: (MapCamera) -> Void = { _ in }
    /// Called with the map coordinate under a tap.
    let onTap: (CLLocationCoordinate2D) -> Void

    /// What the map shows, once it settles after a pan or zoom.
    @State private var area: MapArea?

    var body: some View {
        let segments = model.mapSegments(in: area, street: street, ticket: ticket)
        let others = segments.filter { !$0.isFocused && !$0.isOnStreet && !$0.isTicketPlace }
        let onStreet = segments.filter { !$0.isFocused && $0.isOnStreet && !$0.isTicketPlace }
        let focused = segments.filter(\.isFocused)
        let ticketPlace = segments.filter(\.isTicketPlace)
        // Thinner lines as you zoom out over more streets.
        let span = area?.longitudeSpan ?? 0
        let lineWidth: CGFloat = span > 0.09 ? 2 : span > 0.03 ? 3.5 : 5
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
                ForEach(others) { segment in
                    MapPolyline(coordinates: segment.coordinates)
                        .stroke(
                            segment.level.color.opacity(segment.hasHistory ? 0.85 : 0.35),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                        )
                }
                ForEach(onStreet) { segment in
                    MapPolyline(coordinates: segment.coordinates)
                        .stroke(segment.level.color, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                }
                ForEach(focused) { segment in
                    MapPolyline(coordinates: segment.coordinates)
                        .stroke(.white, style: StrokeStyle(lineWidth: 15, lineCap: .round, lineJoin: .round))
                }
                ForEach(focused) { segment in
                    MapPolyline(coordinates: segment.coordinates)
                        .stroke(segment.level.color, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                }
                // The ticket's place, above everything: in the tint, on a white halo.
                ForEach(ticketPlace) { segment in
                    MapPolyline(coordinates: segment.coordinates)
                        .stroke(.white, style: StrokeStyle(lineWidth: 13, lineCap: .round, lineJoin: .round))
                }
                ForEach(ticketPlace) { segment in
                    MapPolyline(coordinates: segment.coordinates)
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
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            // Draw a margin around the view too, so a short pan never shows bare streets.
            .onMapCameraChange(frequency: .onEnd) { context in
                onCameraChange(context.camera)
                let region = context.region
                area = MapArea(
                    center: region.center,
                    latitudeSpan: region.span.latitudeDelta * 1.5,
                    longitudeSpan: region.span.longitudeDelta * 1.5
                )
            }
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) {
                    onTap(coordinate)
                }
            }
        }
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
