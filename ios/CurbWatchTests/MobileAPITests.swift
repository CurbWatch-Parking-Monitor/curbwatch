import Foundation
import Testing
@testable import CurbWatch

@Suite struct MobileAPITests {
    @Test func weekdayHistoryCannotProduceAnHourlyEstimate() throws {
        let body = """
        {"code":"us-md-montgomery-county","truncated":false,"snapshot":{
          "version":2,"city":"Montgomery County, MD","timeZone":"America/New_York","weeks":0,
          "coverageStart":"2025-07-01","coverageEnd":"2026-06-30","attribution":"Test",
          "categories":[],"streets":[{"name":"Example","blocks":[{"key":"stable","block":100,
          "from":"","to":"","lines":[[-77.096,38.988,-77.097,38.988]],"tickets":3,"weekdays":[1,2,0,0,0,0,0]}]}]}}
        """
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
        let map = try #require(try area.map())
        #expect(area.code == MontgomeryTicketServices.code)
        #expect(map.blocks[0].weekdays == [1, 2, 0, 0, 0, 0, 0])
        let window = HourWindow(weekday: 0, startHour: 1, hourCount: 1)
        #expect(map.activity(for: map.blocks[0], in: window) == nil)
        let bad = body.replacingOccurrences(of: "[1,2,0,0,0,0,0]", with: "[1,2]")
        let malformed = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(bad.utf8))
        #expect(throws: CityRiskMap.LoadError.self) { try malformed.map() }
    }

    @Test func publicLegalPages() {
        #expect(MobileAPI.privacyURL.absoluteString == "https://api.curbwatch.io/privacy/")
        #expect(MobileAPI.termsURL.absoluteString == "https://api.curbwatch.io/terms/")
    }

    @Test func accountContract() throws {
        let body = #"{"token":"test","expires_at":"2027-01-12T18:00:00Z","user":{"id":1,"first_name":"A","last_name":"B","email":"a@example.invalid"}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let account = try decoder.decode(AccountGrant.self, from: Data(body.utf8))
        #expect(account.user.firstName == "A")
        #expect(account.user.lastName == "B")
        #expect(account.token == "test")
        #expect(MobileAPI.base.appendingPathComponent("auth/login/").absoluteString == "https://api.curbwatch.io/api/v1/auth/login/")
    }

    @Test func radiusAndCoverage() throws {
        let point = MobileAPI.Radius(43.04421, -76.1517)
        #expect(point.latitude == 43.044)
        #expect(point.longitude == -76.152)
        #expect(point.radius_m == 1000)
        let empty = #"{"snapshot":null,"code":null,"truncated":false}"#
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(empty.utf8))
        let map = try area.map()
        #expect(map == nil)
    }

    @Test func denverShowsAreaGuidanceWithoutBlockTicketHistory() throws {
        let body = """
        {"code":"us-co-denver","truncated":false,"snapshot":{
          "version":3,"city":"Denver, CO","timeZone":"America/Denver","weeks":0,
          "coverageStart":"2026-01-01","coverageEnd":"2026-12-14","attribution":"Test",
          "categories":[],"citywide":{"year":2026,"categories":{"Street Sweeping":345,"Meter":123}},
          "streets":[{"name":"Example","blocks":[{"key":"stable","block":100,
          "from":"A","to":"B","lines":[[-104.99,39.74,-104.991,39.74]],"sweeping":"Night sweeping"}]}]}}
        """
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
        let city = try #require(try area.map())
        #expect(area.code == ColoradoParking.denver)
        #expect(city.timeZone.identifier == "America/Denver")
        #expect(city.citywide?.total == 468)
        #expect(city.citywide?.mostCommon.first?.name == "Street Sweeping")
        #expect(city.blocks[0].sweeping == "Night sweeping")
        #expect(city.activity(for: city.blocks[0], in: HourWindow(weekday: 1, startHour: 8, hourCount: 2)) == nil)
        let bad = body.replacingOccurrences(of: #""block":100"#, with: #""block":100,"tickets":12"#)
        let malformed = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(bad.utf8))
        #expect(throws: CityRiskMap.LoadError.self) { try malformed.map() }
        for portal in ColoradoParking.portals {
            #expect(portal.url.scheme == "https")
            switch portal.url.host {
            case "www.ncourt.com":
                #expect(portal.url.query == "juris=936BE52E-C56E-460D-A461-3AF6C25A19FD")
            case "boulder.aimsparking.com":
                #expect(portal.url.query == "cmd=search")
            default:
                #expect(portal.url.query == nil)
            }
        }
    }

    @Test func coloradoStreetsDoNotInferTicketCounts() throws {
        for code in [ColoradoParking.boulder, ColoradoParking.springs] {
            let body = """
            {"code":"\(code)","truncated":false,"snapshot":{
              "version":4,"city":"Example, CO","timeZone":"America/Denver","weeks":0,
              "coverageStart":"2026-10-06","coverageEnd":"2026-10-06","attribution":"Test",
              "categories":[],"streets":[{"name":"Example","blocks":[{"key":"stable","block":100,
              "from":"100","to":"199","lines":[[-104.823,38.834,-104.822,38.834]]}]}]}}
            """
            let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
            let city = try #require(try area.map())
            #expect(city.streetsOnly)
            #expect(city.citywide == nil)
            #expect(city.timeZone.identifier == "America/Denver")
            #expect(city.activity(for: city.blocks[0], in: HourWindow(weekday: 1, startHour: 8, hourCount: 2)) == nil)
            let bad = body.replacingOccurrences(of: #""block":100"#, with: #""block":100,"tickets":0"#)
            let malformed = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(bad.utf8))
            #expect(throws: CityRiskMap.LoadError.self) { try malformed.map() }
        }
        #expect(ColoradoParking.portals.filter { $0.code == ColoradoParking.boulder }.count == 2)
        let result = try JSONDecoder().decode(ColoradoParking.CourtResult.self, from: Data(#""review_required""#.utf8))
        #expect(result == .reviewRequired)
    }

    @Test func serverKeySurvivesDecoding() throws {
        let body = """
        {"code":"us-ny-syracuse","truncated":false,"snapshot":{
          "version":1,"city":"Syracuse","timeZone":"America/New_York","weeks":4,
          "coverageStart":"2026-01-05","coverageEnd":"2026-02-01","attribution":"Test",
          "categories":[],"streets":[{"name":"Example","blocks":[{"key":"stable","block":100,
          "from":"A","to":"B","lines":[[-76,43,-76,43.01]],"tickets":1,"slots":[[0,1]]}]}]}}
        """
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
        let map = try area.map()
        #expect(map?.blocks.first?.key == "stable")
        #expect(map?.blocks.first?.masks.first == 1)
    }
}

@Suite struct AccountParkingTests {
    @MainActor @Test func onlyOwnerCanConfirmAStay() async throws {
        let session = ParkingSession(blockID: 1, start: .now, hours: 1, latitude: 43, longitude: -76)
        let stay = AccountStay(session, city: "us-ny-syracuse")
        let account = AccountParking(owner: 1)
        account.enqueue(stay)
        await #expect(throws: CancellationError.self) {
            try await account.flush(signedIn: { 2 }) { _ in
                Issue.record("Wrong account attempted to save the stay")
                return stay
            }
        }
        #expect(account.current == nil)
        try await account.flush(signedIn: { 1 }) { $0 }
        #expect(account.current?.client_id == stay.client_id)
        #expect(account.pending == nil)
    }
}
