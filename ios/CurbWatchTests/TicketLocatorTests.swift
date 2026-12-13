import CoreLocation
import Foundation
import Testing
@testable import CurbWatch

/// Placing ticket location text: a small hand-built city for the geometry, then the app's own
/// bundled Syracuse data with real street names.
@Suite struct TicketLocatorTests {
    typealias Support = VehicleTestSupport

    // MARK: A small city

    static func coordinate(_ latitude: Double, _ longitude: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// Main St runs east–west with blocks 100, 200 and 400; N and S Oak St leave it from the
    /// middle of Main's 100 block, between two of Main's drawn points; Far Rd is a kilometre
    /// north; E and W Pine St share a base; Maple Terr only has a 300 block.
    static let city: CityRiskMap = {
        let lines: [(street: String, number: Int, points: [CLLocationCoordinate2D])] = [
            ("Main St", 100, [coordinate(43.0400, -76.1300), coordinate(43.0400, -76.1290)]),
            ("Main St", 200, [coordinate(43.0400, -76.1290), coordinate(43.0400, -76.1280)]),
            ("Main St", 400, [coordinate(43.0400, -76.1270), coordinate(43.0400, -76.1260)]),
            ("N Oak St", 100, [coordinate(43.0400, -76.1295), coordinate(43.0410, -76.1295)]),
            ("S Oak St", 100, [coordinate(43.0400, -76.1295), coordinate(43.0390, -76.1295)]),
            ("Far Rd", 100, [coordinate(43.0500, -76.1300), coordinate(43.0500, -76.1290)]),
            ("E Pine St", 100, [coordinate(43.0450, -76.1200), coordinate(43.0450, -76.1190)]),
            ("W Pine St", 100, [coordinate(43.0450, -76.1400), coordinate(43.0450, -76.1390)]),
            ("Maple Terr", 300, [coordinate(43.0300, -76.1300), coordinate(43.0310, -76.1300)]),
        ]
        var blocks: [StreetBlock] = []
        var streets: [StreetEntry] = []
        for line in lines {
            let streetID = streets.firstIndex { $0.name == line.street } ?? streets.count
            let block = StreetBlock(
                id: blocks.count, streetID: streetID, streetName: line.street, number: line.number, from: "", to: "",
                lines: [line.points], ticketCount: 0, typicalFine: nil, topCategories: [],
                masks: Array(repeating: 0, count: 168)
            )
            blocks.append(block)
            if streetID == streets.count {
                streets.append(StreetEntry(id: streetID, name: line.street, blockIDs: [block.id]))
            } else {
                let street = streets[streetID]
                streets[streetID] = StreetEntry(id: street.id, name: street.name, blockIDs: street.blockIDs + [block.id])
            }
        }
        let zone = TimeZone(identifier: "America/New_York")!
        return CityRiskMap(
            city: "Test", timeZone: zone, weeks: 52, coverageStart: Date(timeIntervalSince1970: 0),
            coverageEnd: Date(timeIntervalSince1970: 86_400 * 365), attribution: "Test", blocks: blocks, streets: streets
        )
    }()

    let locator = TicketLocator(city: Self.city)

    func street(_ name: String) -> StreetEntry {
        Self.city.streets.first { $0.name == name }!
    }

    func block(_ name: String, _ number: Int) -> StreetBlock {
        Self.city.blocks.first { $0.streetName == name && $0.number == number }!
    }

    @Test func keysAsTheSnapshotBuilderWithTheCitysSpellings() {
        #expect(TicketLocator.key("100 BLK OF S SALINA ST").text == "SALINA ST|S")
        #expect(TicketLocator.key("WATER ST E").text == "WATER ST|E")
        #expect(TicketLocator.key("REAR 400 WESTCOTT ST").text == "WESTCOTT ST")
        #expect(TicketLocator.key("E ST").text == "E ST")
        #expect(TicketLocator.key("N E ST").text == "E ST|N")
        #expect(TicketLocator.key("Aberdeen Terr").text == "ABERDEEN TER")
        #expect(TicketLocator.key("ABERDEEN TERRACE").text == "ABERDEEN TER")
        #expect(TicketLocator.key("Lakeview La").text == "LAKEVIEW LN")
        #expect(TicketLocator.key("James Bl").text == "JAMES BLVD")
        #expect(TicketLocator.key("Velasko Circle").text == "VELASKO CIR")
        #expect(TicketLocator.key("Old Turnpike").text == "OLD TPK")
        #expect(TicketLocator.key("  ").text == "")
    }

    @Test func readsHouseNumbersAndIntersections() {
        #expect(TicketLocator.houseNumber(in: "  123-125 E WATER ST") == 123)
        #expect(TicketLocator.houseNumber(in: "REAR 400 WESTCOTT ST") == nil)
        #expect(TicketLocator.houseNumber(in: "MAIN ST 100") == nil)
        #expect(TicketLocator.sides(of: "Main St & N Oak St") == ["MAIN ST", "N OAK ST"])
        #expect(TicketLocator.sides(of: "MAIN ST/OAK ST") == ["MAIN ST", "OAK ST"])
        #expect(TicketLocator.sides(of: "MAIN ST @ OAK ST") == ["MAIN ST", "OAK ST"])
        #expect(TicketLocator.sides(of: "MAIN ST at OAK ST") == ["MAIN ST", "OAK ST"])
        #expect(TicketLocator.sides(of: "MAIN ST AND OAK ST") == ["MAIN ST", "OAK ST"])
        #expect(TicketLocator.sides(of: "123 1/2 MAIN ST") == ["123 1/2 MAIN ST"])
        #expect(TicketLocator.sides(of: "BATTERY ST") == ["BATTERY ST"])
        #expect(TicketLocator.sides(of: "SANDALWOOD DR") == ["SANDALWOOD DR"])
        #expect(TicketLocator.sides(of: "  ") == [])
    }

    @Test func placesASingleAddress() {
        #expect(locator.place(for: "MAIN ST") == .street(street("Main St")))
        #expect(locator.place(for: "150 MAIN ST") == .block(block("Main St", 100)))
        #expect(locator.place(for: "250 BLK OF MAIN STREET") == .block(block("Main St", 200)))
        #expect(locator.place(for: "450 Main St.") == .block(block("Main St", 400)))
        // No 300 block: the nearest within 100, the lower on a tie.
        #expect(locator.place(for: "399 MAIN ST") == .block(block("Main St", 200)))
        // Nothing within 100: the street.
        #expect(locator.place(for: "600 MAIN ST") == .street(street("Main St")))
        #expect(locator.place(for: "123 1/2 MAIN ST") == .block(block("Main St", 100)))
        #expect(locator.place(for: "300 MAPLE TERRACE") == .block(block("Maple Terr", 300)))
        #expect(locator.place(for: "200 MAPLE TERR") == .block(block("Maple Terr", 300)))
        #expect(locator.place(for: "100 MAPLE TERR") == .street(street("Maple Terr")))
        #expect(locator.place(for: "500 MAPLE TER") == .street(street("Maple Terr")))
    }

    @Test func usesDirectionsAndRefusesToGuess() {
        #expect(locator.place(for: "E PINE ST") == .street(street("E Pine St")))
        #expect(locator.place(for: "PINE ST W") == .street(street("W Pine St")))
        #expect(locator.place(for: "100 EAST PINE STREET") == .block(block("E Pine St", 100)))
        // Two streets share the base: ambiguous, so not placed.
        #expect(locator.place(for: "PINE ST") == .unplaced)
        #expect(locator.place(for: "150 OAK ST") == .unplaced)
        #expect(locator.place(for: "UNKNOWN LOCATION") == .unplaced)
        #expect(locator.place(for: "") == .unplaced)
    }

    @Test func findsTheCornerBetweenDrawnPoints() throws {
        let place = locator.place(for: "MAIN ST & N OAK ST")
        guard case .corner(let block, let crossing, let point) = place else {
            Issue.record("Expected a corner, got \(place)")
            return
        }
        #expect(block == self.block("Main St", 100))
        #expect(crossing == street("N Oak St"))
        #expect(Support.metres((point.latitude, point.longitude), (43.0400, -76.1295)) < 0.5)
        #expect(place.highlightedBlockIDs == [block.id])
        #expect(place.pin != nil)
    }

    @Test func placesTheCornerOnTheFirstNamedStreet() {
        let place = locator.place(for: "N OAK ST @ MAIN ST")
        guard case .corner(let block, let crossing, let point) = place else {
            Issue.record("Expected a corner, got \(place)")
            return
        }
        #expect(block == self.block("N Oak St", 100))
        #expect(crossing == street("Main St"))
        #expect(point.latitude == 43.0400 && point.longitude == -76.1295)
    }

    @Test func triesEveryStreetWithTheBaseAtACorner() {
        // "OAK ST" alone is ambiguous, but at Main St both Oaks meet it; the first wins a tie.
        let place = locator.place(for: "MAIN ST AND OAK ST")
        guard case .corner(let block, let crossing, _) = place else {
            Issue.record("Expected a corner, got \(place)")
            return
        }
        #expect(block == self.block("Main St", 100))
        #expect(crossing == street("N Oak St"))
    }

    @Test func fallsBackWhenTheStreetsDoNotMeet() {
        // A kilometre apart: the first street that can be placed alone.
        #expect(locator.place(for: "MAIN ST / FAR RD") == .street(street("Main St")))
        #expect(locator.place(for: "NOWHERE ST AT FAR RD") == .street(street("Far Rd")))
        #expect(locator.place(for: "NOWHERE ST & ELSEWHERE AVE") == .unplaced)
        #expect(locator.place(for: "MAIN ST & MAIN ST") == .street(street("Main St")))
    }

    @Test func cachesAndIsSafeFromManyThreads() async {
        let locator = locator
        let texts = (0..<300).map { "\($0 % 7 * 100) MAIN ST" } + ["MAIN ST & N OAK ST", "PINE ST"]
        let expected = texts.map { locator.place(for: $0) }
        let results = await withTaskGroup(of: [TicketPlace].self) { group in
            for _ in 0..<8 {
                group.addTask { texts.map { locator.place(for: $0) } }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        for result in results { #expect(result == expected) }
        // More texts than the cache keeps: still right.
        for number in 0..<(TicketLocator.cacheLimit + 10) {
            _ = locator.place(for: "\(number) FAR RD")
        }
        #expect(locator.place(for: "150 MAIN ST") == .block(block("Main St", 100)))
    }

    // MARK: Syracuse, from the app's bundled data

    static let syracuse: CityRiskMap? = try? CityRiskMap.loadBundled()
    static let syracuseLocator: TicketLocator? = syracuse.map { TicketLocator(city: $0) }

    func bundled() throws -> (CityRiskMap, TicketLocator) {
        let city = try #require(Self.syracuse, "The app's bundled syracuse-risk.json")
        return (city, try #require(Self.syracuseLocator))
    }

    func describe(_ place: TicketPlace) -> String {
        switch place {
        case .block(let block): "block \(block.number) \(block.streetName)"
        case .corner(let block, let crossing, let point): "corner \(block.number) \(block.streetName) x \(crossing.name) @ \(point.latitude),\(point.longitude)"
        case .street(let street): "street \(street.name)"
        case .unplaced: "unplaced"
        }
    }

    @Test func everyBundledStreetNameFindsItself() throws {
        let (city, locator) = try bundled()
        #expect(city.streets.count > 900)
        var misses: [String] = []
        for street in city.streets where TicketLocator.sides(of: street.name).count == 1 && !TicketLocator.key(street.name).base.isEmpty {
            if locator.place(for: street.name) != .street(street) {
                misses.append("\(street.name) → \(describe(locator.place(for: street.name)))")
            }
        }
        #expect(misses.isEmpty, "\(misses.prefix(20))")
        // Keys are unique with the extended aliases.
        let keys = city.streets.map { TicketLocator.key($0.name).text }
        #expect(Set(keys).count == keys.count)
    }

    @Test func everyBundledBlockFindsItselfByNumber() throws {
        let (city, locator) = try bundled()
        var misses: [String] = []
        for block in city.blocks where block.number > 0 && TicketLocator.sides(of: block.streetName).count == 1 {
            let text = "\(block.number) \(block.streetName.uppercased())"
            guard case .block(let found) = locator.place(for: text), found.number == block.number, found.streetName == block.streetName else {
                misses.append("\(text) → \(describe(locator.place(for: text)))")
                continue
            }
        }
        #expect(misses.isEmpty, "\(misses.prefix(20))")
    }

    @Test(arguments: Support.rows("derived_street_key_cases.json"))
    func resolvesTheFixtureLocationsOnTheBundledMap(_ row: JSONValue) throws {
        let (city, locator) = try bundled()
        let input = try #require(row["input"]?.testString)
        #expect(TicketLocator.key(input).text == row["snapshot_key"]?.testString)
        let place = locator.place(for: input)
        switch input {
        case "100 ABERDEEN TERRACE":
            // The builder's aliases miss the city's "Terr"; the extended ones find it.
            #expect(describe(place).hasSuffix("Aberdeen Terr"))
            return
        case "JAMES ST & N STATE ST":
            // The builder doesn't split intersections; the locator finds the corner.
            guard case .corner(let block, let crossing, _) = place else {
                Issue.record("Expected a corner, got \(describe(place))")
                return
            }
            #expect(block.streetName == "James St")
            #expect(crossing.name == "N State St")
            return
        default:
            break
        }
        guard let name = row["street_name"]?.testString else {
            #expect(place == .unplaced, "\(input) → \(describe(place))")
            return
        }
        if let number = row["block"]?.testInt {
            let expected = city.blocks.first { $0.streetName == name && $0.number == number }
            #expect(place == expected.map { .block($0) }, "\(input) → \(describe(place))")
        } else {
            let expected = city.streets.first { $0.name == name }
            #expect(place == expected.map { .street($0) }, "\(input) → \(describe(place))")
        }
    }

    @Test(arguments: [
        ("123 S SALINA ST", "block 100 S Salina St"),
        ("SALINA ST", "street Salina Street"),
        ("123 SALINA ST", "block 100 Salina Street"),
        ("100 WAVERLY AVE", "block 100 Waverly Ave"),
        ("WAVERLY AVENUE", "street Waverly Ave"),
        ("750 MARSHALL ST", "street Marshall St"),
        ("1500 E FAYETTE ST", "block 1500 E Fayette St"),
        ("EAST FAYETTE STREET", "street E Fayette St"),
        ("210 WALNUT AVE", "block 200 Walnut Ave"),
        ("ABERDEEN TERRACE", "street Aberdeen Terr"),
        ("300 WATER ST E", "block 300 E Water St"),
        ("ADAMS ST", "unplaced"),
        ("200 ADAMS ST", "unplaced"),
    ])
    func placesRealSyracuseAddresses(_ text: String, _ expected: String) throws {
        let (_, locator) = try bundled()
        #expect(describe(locator.place(for: text)) == expected)
    }

    @Test(arguments: [
        ("S SALINA ST & E FAYETTE ST", "S Salina St", 200, "E Fayette St", 43.04869, -76.15222),
        ("MARSHALL ST & UNIVERSITY AVE", "Marshall St", 100, "University Ave", 43.0416, -76.13444),
        ("E GENESEE ST / S CROUSE AVE", "E Genesee St", 900, "S Crouse Ave", 43.04687, -76.13656),
        ("WALNUT AVE AT HARRISON ST", "Walnut Ave", 600, "Harrison St", 43.04416, -76.13216),
    ])
    func placesRealSyracuseCorners(
        _ text: String, _ streetName: String, _ number: Int, _ crossingName: String, _ latitude: Double, _ longitude: Double
    ) throws {
        let (_, locator) = try bundled()
        let place = locator.place(for: text)
        guard case .corner(let block, let crossing, let point) = place else {
            Issue.record("Expected a corner, got \(describe(place))")
            return
        }
        #expect(block.streetName == streetName)
        #expect(block.number == number)
        #expect(crossing.name.hasSuffix(crossingName))
        #expect(Support.metres((point.latitude, point.longitude), (latitude, longitude)) < 3)
    }

    @Test func triesEveryDirectionOfAnUndirectedSide() throws {
        let (_, locator) = try bundled()
        // "SALINA ST" alone is the one-block "Salina Street", which is far from Fayette; at a
        // corner every Salina is tried, and the one that meets Fayette wins.
        let place = locator.place(for: "SALINA ST & E FAYETTE ST")
        guard case .corner(let block, let crossing, let point) = place else {
            Issue.record("Expected a corner, got \(describe(place))")
            return
        }
        #expect(block.streetName.hasSuffix("Salina St"))
        #expect(crossing.name == "E Fayette St")
        let corner = block.lines.flatMap(\.self).map { Support.metres(($0.latitude, $0.longitude), (point.latitude, point.longitude)) }.min() ?? .infinity
        #expect(corner < TicketLocator.cornerReach)
    }
}
