import Foundation
import Testing
@testable import CurbWatch

@MainActor
@Suite struct AnalyticsTests {
    private func events(_ data: Data) throws -> [[String: Any]] {
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(body["events"] as? [[String: Any]])
    }

    @Test func accountBoundariesAndChoices() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = Analytics(defaults: defaults)
        var bodies: [Data] = []
        client.record("vehicles_opened", ["entry": "navigation"])
        client.bind(owner: 1) { data in bodies.append(data); return .accepted }
        client.view(city: "undisclosed", hours: 2, key: "private-block-A", level: "high", online: false)
        client.view(city: "undisclosed", hours: 2, key: "private-block-B", level: "moderate", online: false)
        client.choice(city: "undisclosed", hours: 2, key: "private-block-B", level: "moderate", restart: false)
        client.followUp("extend")
        client.reminder("parking.ending", phase: "opened")
        client.followUp("depart")
        client.followUp("depart")
        await client.flush()
        let body = try #require(bodies.first)
        #expect(!String(decoding: body, as: UTF8.self).contains("private-block"))
        let sent = try events(body)
        #expect(sent.compactMap { $0["event_name"] as? String } == [
            "session_started", "activity_viewed", "activity_viewed", "parking_choice",
            "reminder_observed", "reminder_follow_up"
        ])
        #expect(sent.compactMap { $0["sequence"] as? Int } == Array(1...6))
        let choice = try #require(sent[3]["event_data"] as? [String: String])
        #expect(choice["comparison"] == "high_to_lower")
        #expect(choice["alternatives"] == "one")
        for item in sent {
            #expect(item["surface"] as? String == "ios")
            #expect((item["occurred_at"] as? String)?.hasSuffix(":00Z") == true)
        }
        client.record("duration_selected", ["hours": 2])
        client.clear()
        client.bind(owner: 2) { data in bodies.append(data); return .accepted }
        await client.flush()
        #expect(try events(bodies[1]).count == 1)
        #expect(defaults.data(forKey: "clientEvents.v1.1") == nil)
        client.clear()
    }

    @Test func discardingParkingDoesNotDropOtherPendingActions() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = Analytics(defaults: defaults)
        var bodies: [Data] = []
        client.bind(owner: 1, pad: true) { data in bodies.append(data); return .accepted }
        client.choice(city: "undisclosed", hours: 2, key: "private-block", level: "low", restart: false)
        client.reminder("parking.rise", phase: "opened")
        client.operation("parking_sync", since: .now, result: "success")
        client.discardParking()
        client.followUp("extend")
        client.ticket()
        await client.flush()
        let batch = try events(#require(bodies.first))
        #expect(batch.compactMap { $0["event_name"] as? String } == ["session_started", "ticket_opened"])
        #expect((batch[0]["event_data"] as? [String: Any])?["device"] as? String == "ipad")
        client.clear()
    }

    @Test func indexedRejectionKeepsOtherIDsAndExpiredSessionClears() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = Analytics(defaults: defaults)
        var bodies: [Data] = []
        client.bind(owner: 11) { data in
            bodies.append(data)
            return bodies.count == 1 ? .invalid(1) : .unauthorized
        }
        client.record("duration_selected", ["hours": 1])
        client.ticket()
        await client.flush()
        await client.flush()
        let original = try events(bodies[0])
        let retry = try events(bodies[1])
        #expect(retry.count == 2)
        #expect(retry[1]["event_id"] as? String == original[2]["event_id"] as? String)
        #expect(defaults.data(forKey: "clientEvents.v1.11") == nil)
        client.ticket()
        await client.flush()
        #expect(bodies.count == 2)
    }
}
