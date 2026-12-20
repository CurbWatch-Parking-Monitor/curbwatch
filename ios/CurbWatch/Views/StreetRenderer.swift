import MapKit
import SwiftUI

/// One overlay across all zoom levels. MapKit splits it into visible map rectangles,
/// clips them and redraws only the newly exposed parts during a pan.
final class StreetLayer: NSObject, MKOverlay {
    let index: StreetIndex
    let area: StreetIndex.Coverage
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: area.bounds.midX, y: area.bounds.midY).coordinate }
    var boundingMapRect: MKMapRect { area.bounds }
    let window: HourWindow
    let custom: Bool
    let overrides: [String: Int]

    init(index: StreetIndex, area: StreetIndex.Coverage, window: HourWindow, custom: Bool, overrides: [String: Int]) {
        self.index = index
        self.area = area
        self.window = window
        self.custom = custom
        self.overrides = overrides
    }
}

final class StreetRenderer: MKOverlayRenderer {
    // MapKit draws tiles concurrently. Keep drawing inputs immutable and all paths local.
    private let layer: StreetLayer
    private let palette: [CGColor]

    @MainActor init(_ layer: StreetLayer) {
        self.layer = layer
        palette = [UIColor.systemGray.cgColor] + [RiskLevel.low, .moderate, .high].map {
            UIColor($0.color).cgColor
        }
        super.init(overlay: layer)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale scale: MKZoomScale, in context: CGContext) {
        guard scale > 0 else { return }
        let width = min(5, max(0.65, scale * 215))
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // At city scale one tile can contain tens of thousands of blocks. Bound the
        // size of each stroke without dropping streets or limiting the zoom.
        var paths = palette.map { _ in CGMutablePath() }
        var counts = Array(repeating: 0, count: paths.count)
        func stroke(_ i: Int) {
            let unknown = i == 0
            let factor = layer.custom ? (unknown ? 0.42 : 0.68) : 1.0
            context.setLineWidth(width * factor * (i == 1 ? 1.12 : 1) / scale)
            context.setStrokeColor(palette[i])
            context.setAlpha(unknown ? 0.43 : (layer.custom ? 0.68 : 0.85))
            context.setLineDash(phase: 0, lengths: unknown && layer.custom ? [0.5 / scale, 5 / scale] : [])
            context.addPath(paths[i])
            context.strokePath()
            paths[i] = CGMutablePath()
            counts[i] = 0
        }

        // A small stroke bleed avoids seams at tile boundaries.
        let rect = mapRect.insetBy(dx: -4 / scale, dy: -4 / scale).intersection(layer.boundingMapRect)
        guard !rect.isNull else { return }
        do {
            let index = layer.index
            try index.draw(in: rect, activeCity: layer.area.code, window: layer.window, overrides: layer.overrides) { level, bytes in
                let i = level + 1
                StreetIndex.readLines(bytes) { points in
                    let path = paths[i]
                    path.move(to: point(for: points[0]))
                    for next in points.dropFirst() { path.addLine(to: point(for: next)) }
                    counts[i] += points.count
                    if counts[i] >= 4096 { stroke(i) }
                }
            }
        } catch {
            return
        }
        for i in counts.indices where counts[i] > 0 { stroke(i) }
    }
}
