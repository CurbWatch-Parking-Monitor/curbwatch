import Foundation
import Testing
@testable import CurbWatch

@MainActor
@Suite struct CommunityTests {
    @Test func acceptsOnlyFirstPartyInvitationLinks() {
        let key = String(repeating: "A_", count: 21) + "-"
        let url = "https://app.curbwatch.io/#settings/friends/" + key
        #expect(FriendInvitation.token(" \(url)\n") == key)
        for invalid in [url + "B", String(url.dropLast()), url + "?debug", url + "/",
                        url.replacingOccurrences(of: "https", with: "http"),
                        url.replacingOccurrences(of: ".io/", with: ".io.example.org/"),
                        url.replacingOccurrences(of: "#settings", with: "settings")] {
            #expect(FriendInvitation.token(invalid) == nil)
        }
    }

    @Test func matchesProfileHandleRules() {
        #expect(FriendProfile.normalized(" @River_24 ") == "river_24")
        for value in ["9river", "xy", "hi there", "abc.org", "@@a_b", "éclair", String(repeating: "a", count: 25)] {
            #expect(FriendProfile.normalized(value) == nil)
        }
    }

    @Test func sharingIsIndependentAndStartsPrivate() throws {
        var choices = FriendChoices()
        #expect(choices.metrics.isEmpty && choices.boards.isEmpty && !choices.history)
        choices.select("fines", enabled: true)
        #expect(choices.boards.isEmpty)
        choices.select("streaks", enabled: true)
        choices.boards = ["high_roller", "biggest_taxpayer", "law_abiding_citizen"]
        choices.select("fines", enabled: false)
        #expect(choices.boards == ["law_abiding_citizen"])
        let body = try JSONSerialization.data(withJSONObject: choices.fields)
        #expect(try JSONDecoder().decode(FriendChoices.self, from: body) == choices)
        #expect(Set(choices.fields.keys) == ["metrics", "boards", "extra_badges", "history"])
    }

    @Test func hiddenMetricsAndPartialResultsAreDistinct() throws {
        let empty = try JSONDecoder().decode(SharedStats.self, from: Data("{}".utf8))
        #expect(empty.counts == nil && empty.streaks == nil)
        let data = Data(#"{"counts":{"total":0,"complete":false},"streaks":{"longest_days":null,"complete":false}}"#.utf8)
        let stats = try JSONDecoder().decode(SharedStats.self, from: data)
        #expect(stats.counts?.complete == false && stats.counts?.total == 0)
        #expect(stats.streaks?.longest_days == nil)
    }

    @Test func calendarInvitesUseEasternBoundaries() throws {
        let late = try #require(accountDate("2027-01-01T02:00:00Z"))
        #expect(FriendChallenge.startDate(forGroup: true, now: late) == "2027-01-01")
        #expect(FriendChallenge.startDate(forGroup: false, now: late) == "2027-01-01")
        let early = try #require(accountDate("2027-01-01T05:01:00Z"))
        #expect(FriendChallenge.startDate(forGroup: true, now: early) == "2027-02-01")
        #expect(FriendChallenge.startDate(forGroup: false, now: early) == "2027-01-02")
    }

    @Test func buddyAlertsRequireAConfirmedFutureReminder() throws {
        let now = try #require(accountDate("2026-12-20T14:00:00Z"))
        let next = "2026-12-20T14:55:00Z"
        func timer(_ role: String, _ accepted: Bool, _ reminder: String?) -> BuddyTimer {
            BuddyTimer(id: UUID(), role: role, peer: .init(handle: "test", display_name: ""),
                       accepted: accepted, ends_at: "2026-12-20T15:00:00Z", remind_at: reminder)
        }
        #expect(timer("buddy", true, next).reminderDate(now: now) == accountDate(next))
        #expect(timer("buddy", false, next).reminderDate(now: now) == nil)
        #expect(timer("driver", true, next).reminderDate(now: now) == nil)
        #expect(timer("buddy", true, nil).reminderDate(now: now) == nil)
        #expect(timer("buddy", true, next).reminderDate(now: now.addingTimeInterval(3600)) == nil)
        #expect(timer("buddy", true, "2026-12-20T15:01:00Z").reminderDate(now: now) == nil)
    }

    @Test func groupExportRequiresThisViewerAndEveryoneElse() throws {
        func receipt(_ approved: Bool, _ count: Int) throws -> ParkingReceipt {
            let body = """
            {"year":2026,"start":"2026-01-01","end":"2026-12-20","version":"v1",
            "svg":"<svg viewBox=\\"0 0 820 1640\\"></svg>","summary":{"partial":true},
            "approvals":\(count),"required":3,"approved_by_me":\(approved)}
            """
            return try JSONDecoder().decode(ParkingReceipt.self, from: Data(body.utf8))
        }
        #expect(try !receipt(false, 3).canExportGroup)
        #expect(try !receipt(true, 2).canExportGroup)
        #expect(try receipt(true, 3).canExportGroup)
        #expect(try receipt(true, 3).aspectRatio == 0.5)
    }

    @Test func historyFollowsPageNumbersOnly() async throws {
        var pages = [String]()
        let api = SocialAPI(authorized: { true }) { path, method, body, query in
            #expect(path == "notifications/" && method == "GET" && body == nil)
            let page = try #require(query.first(where: { $0.name == "page" })?.value)
            pages.append(page)
            let next = page == "1" ? "\"https://other.example/\"" : "null"
            let payload = """
            {"next":\(next),"count":2,"results":[{"id":\(page),"ticket":5,"event":"new","created_at":"2026-12-19T20:00:00Z","read_at":null}]}
            """
            return Data(payload.utf8)
        }
        let items: [TicketNotice] = try await api.list("notifications/")
        #expect(pages == ["1","2"])
        #expect(items.map(\.id) == [1,2])
    }

    @Test func aChangedSessionCannotReceiveOrSendFriendData() async {
        var valid = true
        var calls = 0
        let api = SocialAPI(authorized: { valid }) { _, _, _, _ in
            calls += 1
            valid = false
            return Data()
        }
        await #expect(throws: CancellationError.self) { _ = try await api.request("friends/") }
        await #expect(throws: CancellationError.self) { _ = try await api.write("friends/requests/", ["handle":"test"]) }
        #expect(calls == 1)
    }

    @Test func deletionSendsNeitherPermissionsNorPersonalFields() async throws {
        var count = 0
        let api = SocialAPI(authorized: { true }) { _, method, body, _ in
            #expect(method == "DELETE" && body == nil)
            count += 1
            return Data()
        }
        try await api.write("friends/links/test/", method: "DELETE")
        #expect(count == 1)
    }
}
