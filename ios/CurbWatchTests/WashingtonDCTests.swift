import Foundation
import Testing
@testable import CurbWatch

@Suite struct WashingtonDCTests {
    @Test func nearbyMapRetainsQuadrantsAndFullYearMask() throws {
        let body = """
        {"code":"us-dc-washington","truncated":true,"snapshot":{
          "version":1,"city":"Washington, DC","timeZone":"America/New_York","weeks":52,
          "coverageStart":"2025-11-02","coverageEnd":"2026-10-31","attribution":"Synthetic",
          "categories":["Other"],"streets":[
            {"name":"A ST NE","blocks":[{"key":"east","block":100,"from":"X","to":"Y",
            "lines":[[-76.99,38.9,-76.99,38.901]],"tickets":2,"slots":[[126,2251799813685249]]}]},
            {"name":"A ST NW","blocks":[{"key":"west","block":100,"from":"X","to":"Y",
            "lines":[[-77.01,38.9,-77.01,38.901]]}]}]}}
        """
        let area = try JSONDecoder().decode(MobileAPI.Area.self, from: Data(body.utf8))
        let map = try #require(try area.map())
        #expect(area.code == DCTicketServices.code)
        #expect(area.truncated)
        #expect(map.timeZone.identifier == "America/New_York")
        #expect(map.blocks.map(\.key) == ["east", "west"])
        #expect(map.blocks[0].masks[126].nonzeroBitCount == 2)
        #expect(map.blocks[1].masks[126] == 0)
    }

    @Test func externalServicesUseFixedDestinations() {
        #expect(DCTicketServices.lookup.host == "prodpci.etimspayments.com")
        #expect(DCTicketServices.lookup.query == "ticketType=P")
        #expect(DCTicketServices.alerts.host == "dmv.dc.gov")
        #expect(DCTicketServices.alerts.query == nil)
    }

    @MainActor @Test func hiddenStreetIsClearedWithoutChangingSection() {
        let panel = PanelModel()
        panel.showSection(.vehicles)
        panel.open(StreetEntry(id: 0, name: "Old street", blockIDs: [100]))
        panel.query = "Old street"
        panel.showSection(.vehicles)
        panel.resetMapSelection()
        #expect(panel.section == .vehicles)
        #expect(panel.page == .home)
        #expect(panel.query.isEmpty)
    }

    @MainActor @Test func switchingToDCClearsHiddenSyracuseDetail() {
        let panel = PanelModel()
        panel.showVehicles(.vehicle(UUID()))
        panel.showSection(.risk)
        panel.resetVehicleSelection()
        #expect(panel.section == .risk)
        #expect(panel.vehiclePage == .list)
    }
}
