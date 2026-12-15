import Foundation
import Testing
@testable import CurbWatch

@Suite struct MobileAPITests {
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
