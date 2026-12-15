import Foundation
import Testing
@testable import CurbWatch

@Suite struct BuffaloTests {
    @Test func nearbyUsesSevenWeeksAndStableSegmentKey() throws {
        let body = """
        {"code":"us-ny-buffalo","truncated":false,"snapshot":{
          "version":1,"city":"Buffalo, NY","timeZone":"America/New_York","weeks":7,
          "coverageStart":"2026-10-13","coverageEnd":"2026-11-30","attribution":"Synthetic",
          "categories":["Alternate parking"],"streets":[
            {"name":"Example St","blocks":[{"key":"buf1","block":101,"from":"","to":"",
            "lines":[[-78.875,42.89,-78.873,42.89]],"tickets":2,"slots":[[60,65]]}]}]}}
        """
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
        let map = try #require(try area.map())
        #expect(area.code == BuffaloTicketServices.code)
        #expect(map.blocks.first?.key == "buf1")
        #expect(map.blocks[0].masks[60].nonzeroBitCount == 2)
        #expect(map.blocks[0].typicalFine == nil)
    }

    @Test func lastReportedBalanceIsSeparateFromFine() throws {
        let body = """
        {"id":7,"vehicle":"00000000-0000-0000-0000-000000000001","number":"00123",
        "details":{"description":"Alternate parking","issued_on":"2026-11-01","balance_cents":1200,"status":"Open"}}
        """
        let ticket = try JSONDecoder().decode(MonitoredTicket.self, from: Data(body.utf8))
        #expect(ticket.details.issued_on == "2026-11-01")
        #expect(ticket.details.balance_cents == 1200)
        #expect(ticket.details.fine_cents == nil)
    }
}

@Suite struct NewYorkCityTests {
    @Test func nearbyRetainsQueensAddressesAndBoroughNames() throws {
        let body = """
        {"code":"us-ny-new-york-city","truncated":true,"snapshot":{
          "version":1,"city":"New York City, NY","timeZone":"America/New_York","weeks":52,
          "coverageStart":"2025-10-02","coverageEnd":"2026-09-30","attribution":"Synthetic",
          "categories":["Street cleaning"],"streets":[
            {"name":"71 ROAD · Queens","blocks":[{"key":"q1","block":0,"from":"72-001","to":"73-099",
            "lines":[[-73.90,40.71,-73.91,40.72]],"tickets":3,"slots":[[60,2251799813685249]]},
            {"key":"q2","block":0,"from":"74-001","to":"74-099",
            "lines":[[-73.91,40.72,-73.92,40.73]]}]}]}}
        """
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
        let map = try #require(try area.map())
        #expect(area.code == NYCTicketServices.code)
        #expect(area.truncated)
        #expect(map.blocks.map(\.key) == ["q1", "q2"])
        #expect(map.blocks[0].streetName == "71 ROAD · Queens")
        #expect(map.blocks[0].detail == "72-001 to 73-099")
        #expect(map.blocks[0].masks[60].nonzeroBitCount == 2)
        #expect(map.blocks[0].typicalFine == nil)
    }

    @Test func ticketPreservesUnknownAmountsAndSummons() throws {
        let body = """
        {"id":7,"vehicle":"00000000-0000-0000-0000-000000000001","number":"0000000001",
        "details":{"description":"FIRE HYDRANT","balance_cents":null,"fine_cents":0,"status":"HEARING"}}
        """
        let ticket = try JSONDecoder().decode(MonitoredTicket.self, from: Data(body.utf8))
        #expect(ticket.number == "0000000001")
        #expect(ticket.details.balance_cents == nil)
        #expect(ticket.details.fine_cents == 0)
        #expect(ticket.details.status == "HEARING")
        #expect(NYCTicketServices.lookup.host == "nycserv.nyc.gov")
        #expect(NYCTicketServices.lookup.query == nil)
    }

    @MainActor @Test func enrollmentIncludesRegistrationType() throws {
        let body = """
        {"id":"00000000-0000-0000-0000-000000000001","city":"us-ny-new-york-city",
         "plate":"00TEST","state":"NY","license_type":"COM","failures":1,
         "source_updated_at":"2026-10-02T12:00:00Z","last_success":"2026-10-02T12:01:00.123456Z"}
        """
        let vehicle = try JSONDecoder().decode(MonitoredVehicle.self, from: Data(body.utf8))
        #expect(vehicle.label == "NYC · NY · 00TEST · COM")
        #expect(vehicle.failures == 1)
        for value in [vehicle.source_updated_at, vehicle.last_success].compactMap({ $0 }) {
            #expect(NYCTicketServices.timestamp(value) != value)
        }
    }
}
