import MapKit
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

    @Test func visibleStreetCoverageFollowsTheCamera() throws {
        let index = try MapFixture.index()
        let window = HourWindow(weekday: 0, startHour: 10, hourCount: 2)
        func count(_ latitude: Double, _ longitude: Double, radius: Double) throws -> Int {
            let center = MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
            let d = radius * MKMapPointsPerMeterAtLatitude(latitude)
            let rect = MKMapRect(x: center.x - d, y: center.y - d, width: 2 * d, height: 2 * d)
            var hits = 0
            try index.draw(in: rect, window: window, overrides: [:]) { _, _ in hits += 1 }
            return hits
        }
        let narrow = try count(40.754, -73.986, radius: 200)
        let wide = try count(40.754, -73.986, radius: 2000)
        #expect(narrow > 0 && narrow < wide)
        #expect(wide > 250)
        // Brooklyn, Bronx, Queens and Staten Island are independent of GPS too.
        for (lat, lon) in [(40.687, -73.978), (40.861, -73.891), (40.749, -73.883), (40.641, -74.077)] {
            #expect(try count(lat, lon, radius: 500) > 0)
        }
        #expect(try count(38.988, -77.097, radius: 500) > 0)
        #expect(try count(38.898, -77.026, radius: 500) > 0)
        #expect(try count(43.0445, -76.144, radius: 500) > 0)
        #expect(try count(41.5, -74, radius: 500) == 0)
    }

    @MainActor @Test func browsingAnotherCityKeepsParkingAndVehicleContext() async throws {
        let model = RiskModel(maps: OfflineMaps(index: try MapFixture.index()))
        await model.prepareCity()
        let home = try #require(model.locationMap?.blocks.first)
        let stay = ParkingSession(blockID: home.id, start: .now, hours: 2,
                                  latitude: home.center.latitude, longitude: home.center.longitude)
        model.parking.restore(AccountStay(stay, city: "us-ny-syracuse"), preferences: DriverPreferences())
        let point = CLLocationCoordinate2D(latitude: 40.754, longitude: -73.986)
        let (_, nyc) = try #require(try MapFixture.index().neighborhood(at: point))
        let block = try #require(nyc.candidates(near: point, within: 180).first?.block)
        #expect(model.selectBlock(near: block.lines[0][0]) != nil)
        #expect(model.displayedCityCode == NYCTicketServices.code)
        #expect(model.focusedBlock?.key != nil)
        #expect(model.ticketCity == "us-ny-syracuse")
        #expect(model.parkingOutlook?.block == home)
        let bethesda = CLLocationCoordinate2D(latitude: 38.988, longitude: -77.097)
        let (code, county) = try #require(try MapFixture.index().neighborhood(at: bethesda))
        #expect(code == MontgomeryTicketServices.code)
        let street = try #require(county.blocks.first(where: { $0.ticketCount > 0 }))
        let days = try #require(street.weekdays)
        #expect(days.count == 7)
        #expect(days.reduce(0, +) == street.ticketCount)
        #expect(model.selectBlock(near: street.lines[0][0]) != nil)
        #expect(model.displayedCityCode == code)
        #expect(model.hourlyRisk(for: street).isEmpty)
        #expect(model.ticketCity == "us-ny-syracuse")
        let parked = try #require(model.parkingOutlook)
        #expect(model.hourlyRisk(for: home, highlighting: parked.window).count == 24)
        #expect(model.selectBlock(near: home.lines[0][0]) != nil)
        #expect(!model.inspectingMap)
    }

    @Test func indexedColorsMatchTheBlockDialAcrossMidnight() throws {
        let index = try MapFixture.index()
        let location = CLLocationCoordinate2D(latitude: 40.754, longitude: -73.986)
        let (code, map) = try #require(try index.neighborhood(at: location))
        #expect(code == NYCTicketServices.code)
        let window = HourWindow(weekday: 6, startHour: 23, hourCount: 3)
        let point = MKMapPoint(location)
        let d = 600 * MKMapPointsPerMeterAtLatitude(location.latitude)
        var expected: [String: Int] = [:]
        for block in map.blocks {
            expected[try #require(block.key)] = map.activity(for: block, in: window)?.level.rawValue ?? -1
        }
        var actual: [Int] = []
        try index.draw(in: MKMapRect(x: point.x - d, y: point.y - d, width: 2 * d, height: 2 * d),
                       window: window, overrides: [:]) { level, _ in actual.append(level) }
        #expect(actual.sorted() == expected.values.sorted())
        #expect(actual.contains { $0 >= 0 })
    }
}
