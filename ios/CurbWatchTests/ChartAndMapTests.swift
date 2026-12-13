import CoreLocation
import Foundation
import Testing
@testable import CurbWatch

@Suite struct ChartAndMapTests {
    @Test func pageSwipeRequiresAnInwardDragFromTheOutsideEdge() {
        func accepts(_ x: CGFloat, _ dx: CGFloat, _ dy: CGFloat, week: Bool = false) -> Bool {
            ChartSlide.canStart(x: x, width: 350, velocity: CGPoint(x: dx, y: dy), fromWeek: week)
        }
        #expect(accepts(344, -90, 5))
        #expect(accepts(354, -90, 5))
        #expect(!accepts(330, -90, 5))
        #expect(!accepts(348, 90, 0))
        #expect(!accepts(348, -20, 90))
        #expect(accepts(8, 90, 0, week: true))
        #expect(!accepts(40, 90, 0, week: true))
        #expect(!accepts(8, -90, 0, week: true))
    }

    @Test func pagesFollowDragAndStopAtTheirBounds() {
        #expect(ChartSlide.progress(fromWeek: false, translation: -125, width: 250) == 0.5)
        #expect(ChartSlide.progress(fromWeek: true, translation: 125, width: 250) == 0.5)
        #expect(ChartSlide.progress(fromWeek: true, translation: 450, width: 250) == 0)
        #expect(ChartSlide.progress(fromWeek: false, translation: -320, width: 250) == 1)
    }

    @Test func historyMovesContinuouslyAheadOfTheTallerPage() throws {
        let sizes: [(CGFloat, CGFloat)] = [(155, 255), (360, 280), (215, 215)]
        for (today, week) in sizes {
            var previous = today
            for step in 0...100 {
                let p = CGFloat(step) / 100
                let height = try #require(ChartSlide.height(today: today, week: week, progress: p))
                #expect((height - previous) * (week - today) >= 0)
                #expect(abs(height - previous) < 3)
                if step == 0 { #expect(height == today) }
                if step == 100 { #expect(height == week) }
                if step == 50 { #expect(height >= (today + week) / 2) }
                previous = height
            }
        }
    }

    @Test func changingDisplayRefreshesStreetCoverageBeforeTheCameraSettles() {
        func region(width: Double, offset: Double = 0) -> MapArea {
            MapArea(center: CLLocationCoordinate2D(latitude: 43.04, longitude: -76.13 + offset),
                    latitudeSpan: 0.014, longitudeSpan: width)
        }
        let folded = region(width: 0.01)
        let open = region(width: 0.021)
        #expect(folded.buffered.covers(folded))
        #expect(folded.buffered.covers(region(width: 0.01, offset: 0.001)))
        #expect(!folded.buffered.covers(region(width: 0.01, offset: 0.004)))
        #expect(!folded.buffered.covers(open))
        #expect(!open.buffered.covers(folded))
    }
}
