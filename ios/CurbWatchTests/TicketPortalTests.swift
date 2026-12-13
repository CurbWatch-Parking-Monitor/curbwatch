import Foundation
import Synchronization
import Testing
@testable import CurbWatch

/// The HTTP sequence against a URLProtocol stub that plays the repo's portal simulation
/// (postman/mocks/syracuse/default.js) with the captured bodies. No request leaves the process:
/// the session's only protocol class is the stub. Serialized because the stub is shared.
@Suite(.serialized) struct TicketPortalTests {
    typealias Seen = PortalStub.Seen
    typealias Reply = PortalStub.Reply

    static let base = "https://mvb.syr.gov"
    static let sessionCookies = "AW9_CSRF=simulation-token; Path=/, AW9_SESSIONID=simulation-session; Path=/"

    let sleeps = SleepRecorder()

    func portal(spacing: Duration = .milliseconds(1100), attempts: Int = 3) -> TicketPortal {
        var configuration = TicketPortal.Configuration()
        configuration.sessionConfiguration = { PortalStub.configuration() }
        configuration.spacing = spacing
        configuration.attempts = attempts
        let sleeps = sleeps
        configuration.sleep = { sleeps.record($0) }
        return TicketPortal(configuration: configuration)
    }

    // MARK: The simulated portal

    static func plate(in body: Data) -> String? {
        let text = String(decoding: body, as: UTF8.self)
        guard let start = text.range(of: "name=\"ticket_plate_vin\"\r\n\r\n") else { return nil }
        // "\r\n" is one Character in Swift.
        return String(text[start.upperBound...].prefix { !$0.isNewline })
    }

    static func isSearch(_ seen: Seen) -> Bool {
        seen.method == "POST" && seen.path == "/api/tickets/index.php" && seen.query == "cmd=search_tickets"
    }

    static func isDetail(_ seen: Seen) -> Bool {
        seen.method == "GET" && seen.path == "/api/tickets/index.php" && seen.query.hasPrefix("cmd=get_ticket_detail&ticketid=")
    }

    static func isSession(_ seen: Seen) -> Bool {
        seen.method == "GET" && seen.path == "/tickets/"
    }

    /// default.js: the session page sets the two cookies; a search needs the token header,
    /// the session cookie and a multipart body; then the answer depends on the plate.
    static func simulation(_ seen: Seen) -> Reply {
        if isSession(seen) {
            return .text(VehicleFixtures.text("portal_session_tickets_page.txt"), headers: ["Set-Cookie": sessionCookies, "Content-Type": "text/html"])
        }
        guard seen.header("X-CSRF-Token") == "simulation-token",
              seen.header("Cookie")?.contains("AW9_SESSIONID=simulation-session") == true
        else {
            return .text(VehicleFixtures.text("portal_search_session_rejected_403.json"), status: 403)
        }
        if isDetail(seen) {
            return seen.query.hasSuffix("ticketid=123")
                ? .text(VehicleFixtures.text("portal_detail_single_ticket.json"))
                : .text("{}", status: 404)
        }
        guard isSearch(seen) else { return Reply(status: 404) }
        guard seen.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true else {
            return .text(VehicleFixtures.text("portal_search_not_multipart_400.json"), status: 400)
        }
        switch plate(in: seen.body) {
        case "MULTI123": return .text(VehicleFixtures.text("portal_search_multi_list.json"))
        case "SINGLE123": return .text(VehicleFixtures.text("portal_search_single_redirect.txt"), headers: ["Content-Type": "text/javascript"])
        case "EMPTY123": return .text(VehicleFixtures.text("portal_search_no_tickets_modal.txt"))
        case "BROKEN123": return .text(VehicleFixtures.text("portal_search_unknown_html.txt"))
        case "ERROR123": return .text(VehicleFixtures.text("portal_search_http_500.txt"), status: 500)
        case "JSONERR1": return .text(VehicleFixtures.text("portal_search_json_error_mentions_no_tickets.json"))
        case "TEST123":
            let ticket = VehicleFixtures.text("ticket_conftest_raw_ticket.json")
            return .text("{\"tickets\": [\(ticket)]}")
        case "NOPLATE1":
            let ticket = VehicleFixtures.text("ticket_missing_plate_number.json")
            return .text("{\"tickets\": [\(ticket)]}")
        default: return .text(#"{"tickets": []}"#)
        }
    }

    /// The simulation, but answering the n-th search POST (0-based) from `replies` first.
    static func simulation(searchReplies replies: [Int: Reply]) -> PortalStub.Handler {
        let count = Mutex(0)
        return { seen in
            if isSearch(seen) {
                let index = count.withLock { value -> Int in
                    defer { value += 1 }
                    return value
                }
                if let reply = replies[index] { return reply }
            }
            return simulation(seen)
        }
    }

    /// Every request went to the portal's host, over HTTPS, to the ticket pages or one of the two
    /// read-only commands. Nothing mentions payment.
    func expectOnlyPortalRequests(sourceLocation: SourceLocation = #_sourceLocation) {
        for seen in PortalStub.seen {
            #expect(seen.url.scheme == "https", sourceLocation: sourceLocation)
            #expect(seen.url.host() == "mvb.syr.gov", sourceLocation: sourceLocation)
            #expect(TicketPortal.isAllowed(seen.url, base: URL(string: Self.base)!), "\(seen.url)", sourceLocation: sourceLocation)
            #expect(!seen.url.absoluteString.lowercased().contains("pay"), sourceLocation: sourceLocation)
            #expect(seen.header("User-Agent") == "CurbWatch-iOS/1.0 (personal ticket lookup)", sourceLocation: sourceLocation)
        }
    }

    func requestKinds() -> [String] {
        PortalStub.seen.map { seen in
            if Self.isSession(seen) { "session" } else if Self.isSearch(seen) { "search" } else if Self.isDetail(seen) { "detail" } else { "\(seen.method) \(seen.url)" }
        }
    }

    // MARK: The sequence

    @Test func turnsTheSessionCookieIntoTheTokenHeader() async throws {
        PortalStub.install(Self.simulation)
        let tickets = try await portal().search(plate: "MULTI123")
        #expect(tickets.map(\.number) == ["SIM001", "SIM002"])
        try #require(requestKinds() == ["session", "search"])

        let session = PortalStub.seen[0]
        #expect(session.header("X-CSRF-Token") == nil)
        #expect(session.header("Cookie") == nil)

        let search = PortalStub.seen[1]
        #expect(search.header("X-CSRF-Token") == "simulation-token")
        #expect(search.header("X-Requested-With") == "XMLHttpRequest")
        #expect(search.header("Origin") == "https://mvb.syr.gov")
        #expect(search.header("Referer") == "https://mvb.syr.gov/tickets/")
        let cookies = Set((search.header("Cookie") ?? "").components(separatedBy: "; "))
        #expect(cookies == ["AW9_CSRF=simulation-token", "AW9_SESSIONID=simulation-session"])

        let contentType = try #require(search.header("Content-Type"))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        #expect(boundary.count == 32 && boundary.allSatisfy(\.isHexDigit))
        #expect(search.body == PortalParser.searchBody(plate: "MULTI123", boundary: boundary))
        expectOnlyPortalRequests()
    }

    @Test func decodesAPercentEncodedToken() async throws {
        PortalStub.install { seen in
            if Self.isSession(seen) {
                return Reply(headers: ["Set-Cookie": "AW9_CSRF=tok%3Den%2Fcoded; Path=/, AW9_SESSIONID=s1; Path=/"])
            }
            return seen.header("X-CSRF-Token") == "tok=en/coded" ? .text(#"{"tickets": []}"#) : Reply(status: 403)
        }
        #expect(try await portal().search(plate: "EMPTY123").isEmpty)
        // The cookie goes back exactly as it was set.
        try #require(PortalStub.seen.count == 2)
        #expect(PortalStub.seen[1].header("Cookie")?.contains("AW9_CSRF=tok%3Den%2Fcoded") == true)
    }

    @Test func followsTheRedirectToTheTicketsDetail() async throws {
        PortalStub.install(Self.simulation)
        let tickets = try await portal().search(plate: "SINGLE123")
        #expect(tickets.map(\.number) == ["SIM003"])
        #expect(tickets.first?.fineCents == 2500)
        try #require(requestKinds() == ["session", "search", "detail"])
        let search = PortalStub.seen[1], detail = PortalStub.seen[2]
        #expect(detail.url.absoluteString == "https://mvb.syr.gov/api/tickets/index.php?cmd=get_ticket_detail&ticketid=123")
        for name in ["X-CSRF-Token", "X-Requested-With", "Origin", "Referer", "Cookie"] {
            #expect(detail.header(name) == search.header(name), "\(name)")
        }
        #expect(detail.body.isEmpty)
        expectOnlyPortalRequests()
    }

    @Test func readsTheNoTicketsScriptAsNoTickets() async throws {
        PortalStub.install(Self.simulation)
        #expect(try await portal().search(plate: "EMPTY123").isEmpty)
        #expect(sleeps.recorded.isEmpty)
    }

    @Test func doesNotRetryAPageInsteadOfData() async {
        PortalStub.install(Self.simulation)
        await #expect(throws: PortalError.pageInsteadOfData) { try await portal().search(plate: "BROKEN123") }
        #expect(requestKinds() == ["session", "search"])
        #expect(sleeps.recorded.isEmpty)
    }

    @Test func doesNotTakeAnErrorForNoTickets() async {
        PortalStub.install(Self.simulation)
        await #expect(throws: PortalError.unrecognizedSearchResponse) { try await portal().search(plate: "JSONERR1") }
        #expect(requestKinds() == ["session", "search"])
    }

    // MARK: Retries

    @Test func startsANewSessionAfterA419() async throws {
        PortalStub.install(Self.simulation(searchReplies: [0: Reply(status: 419), 1: Reply(status: 419)]))
        let tickets = try await portal().search(plate: "MULTI123")
        #expect(tickets.count == 2)
        #expect(requestKinds() == ["session", "search", "session", "search", "session", "search"])
        #expect(sleeps.recorded == [.seconds(1), .seconds(1)])
        expectOnlyPortalRequests()
    }

    @Test func givesUpAfterThreeRejectedSessions() async {
        PortalStub.install(Self.simulation(searchReplies: [0: Reply(status: 419), 1: Reply(status: 401), 2: Reply(status: 419)]))
        await #expect(throws: PortalError.unavailable(status: 419)) { try await portal().search(plate: "MULTI123") }
        #expect(requestKinds() == ["session", "search", "session", "search", "session", "search"])
        #expect(sleeps.recorded == [.seconds(1), .seconds(1)])
    }

    @Test func retriesAfterTheSimulationsOwn403() async throws {
        // The first search goes out with a token the portal no longer accepts.
        let first = Mutex(true)
        PortalStub.install { seen in
            if Self.isSearch(seen), first.withLock({ value in defer { value = false }; return value }) {
                return .text(VehicleFixtures.text("portal_search_session_rejected_403.json"), status: 403)
            }
            return Self.simulation(seen)
        }
        #expect(try await portal().search(plate: "MULTI123").count == 2)
        #expect(sleeps.recorded == [.seconds(1)])
    }

    @Test func backsOffOnServerErrors() async {
        PortalStub.install(Self.simulation)
        await #expect(throws: PortalError.unavailable(status: 500)) { try await portal().search(plate: "ERROR123") }
        // The token is kept: only the search is repeated.
        #expect(requestKinds() == ["session", "search", "search", "search"])
        #expect(sleeps.recorded == [.seconds(1), .seconds(2)])
    }

    @Test func backsOffOnTooManyRequests() async throws {
        PortalStub.install(Self.simulation(searchReplies: [0: Reply(status: 429)]))
        #expect(try await portal().search(plate: "MULTI123").count == 2)
        #expect(sleeps.recorded == [.seconds(1)])
    }

    @Test func retriesTheSessionPage() async {
        PortalStub.install { _ in Reply(status: 503) }
        await #expect(throws: PortalError.unavailable(status: 503)) { try await portal().search(plate: "MULTI123") }
        #expect(requestKinds() == ["session", "session", "session"])
        #expect(sleeps.recorded == [.seconds(1), .seconds(2)])
    }

    @Test func retriesTheWholeSequenceWhenTheDetailFails() async {
        PortalStub.install { seen in Self.isDetail(seen) ? Reply(status: 502) : Self.simulation(seen) }
        await #expect(throws: PortalError.unavailable(status: 502)) { try await portal().search(plate: "SINGLE123") }
        #expect(requestKinds() == ["session", "search", "detail", "search", "detail", "search", "detail"])
        #expect(sleeps.recorded == [.seconds(1), .seconds(2)])
    }

    @Test func doesNotRetryABadRequest() async {
        PortalStub.install(Self.simulation(searchReplies: [0: .text(VehicleFixtures.text("portal_search_not_multipart_400.json"), status: 400)]))
        await #expect(throws: PortalError.unavailable(status: 400)) { try await portal().search(plate: "MULTI123") }
        #expect(requestKinds() == ["session", "search"])
        #expect(sleeps.recorded.isEmpty)
    }

    @Test func doesNotRetryAMissingSessionToken() async {
        PortalStub.install { _ in Reply(headers: ["Set-Cookie": "AW9_SESSIONID=s1; Path=/"]) }
        await #expect(throws: PortalError.noSessionToken) { try await portal().search(plate: "MULTI123") }
        #expect(requestKinds() == ["session"])
        #expect(sleeps.recorded.isEmpty)
    }

    @Test func reportsANetworkFailureAsUnavailable() async {
        PortalStub.install { _ in .failing(.timedOut) }
        await #expect(throws: PortalError.unavailable(status: nil)) { try await portal().search(plate: "MULTI123") }
        #expect(requestKinds() == ["session", "session", "session"])
        #expect(sleeps.recorded == [.seconds(1), .seconds(2)])
    }

    @Test func reportsBeingOffline() async {
        PortalStub.install { _ in .failing(.notConnectedToInternet) }
        await #expect(throws: PortalError.offline) { try await portal().search(plate: "MULTI123") }
    }

    @Test func recoversFromOneNetworkFailure() async throws {
        let failed = Mutex(false)
        PortalStub.install { seen in
            if Self.isSearch(seen), !failed.withLock({ value in defer { value = true }; return value }) {
                return .failing(.networkConnectionLost)
            }
            return Self.simulation(seen)
        }
        #expect(try await portal().search(plate: "MULTI123").count == 2)
        #expect(sleeps.recorded == [.seconds(1)])
    }

    @Test func stopsWhenCancelledDuringBackoff() async {
        PortalStub.install(Self.simulation)
        var configuration = TicketPortal.Configuration()
        configuration.sessionConfiguration = { PortalStub.configuration() }
        configuration.sleep = { _ in throw CancellationError() }
        let portal = TicketPortal(configuration: configuration)
        await #expect(throws: CancellationError.self) { try await portal.search(plate: "ERROR123") }
        #expect(requestKinds() == ["session", "search"])
    }

    // MARK: Spacing and sessions

    @Test func spacesSearchesApart() async throws {
        PortalStub.install(Self.simulation)
        let portal = portal()
        _ = try await portal.search(plate: "MULTI123")
        #expect(sleeps.recorded.isEmpty)
        _ = try await portal.search(plate: "EMPTY123")
        let wait = try #require(sleeps.recorded.first)
        #expect(wait > .zero && wait <= .milliseconds(1100))
        // The session is reused within one portal session.
        #expect(requestKinds() == ["session", "search", "search"])
    }

    @Test func runsConcurrentSearchesOneAtATime() async throws {
        PortalStub.install(Self.simulation)
        let portal = portal(spacing: .zero)
        async let first = portal.search(plate: "MULTI123")
        async let second = portal.search(plate: "SINGLE123")
        let (a, b) = try await (first, second)
        #expect(a.count == 2 && b.count == 1)
        // A search's detail is fetched before the other search starts.
        let kinds = requestKinds().filter { $0 != "session" }
        #expect(kinds == ["search", "search", "detail"] || kinds == ["search", "detail", "search"])
        if kinds == ["search", "search", "detail"] {
            #expect(Self.plate(in: PortalStub.seen.filter(Self.isSearch)[0].body) == "MULTI123")
        }
    }

    @Test func endingTheSessionForgetsTokenAndCookies() async throws {
        PortalStub.install(Self.simulation)
        let portal = portal(spacing: .zero)
        _ = try await portal.search(plate: "MULTI123")
        await portal.endSession()
        PortalStub.install(Self.simulation)
        _ = try await portal.search(plate: "MULTI123")
        // A new session: nothing from the old one is sent before the portal sets it again.
        try #require(requestKinds() == ["session", "search"])
        #expect(PortalStub.seen[0].header("Cookie") == nil)
        #expect(PortalStub.seen[0].header("X-CSRF-Token") == nil)
    }

    @Test func keepsCookiesOutOfSharedStorage() async throws {
        let shared = HTTPCookieStorage.shared.cookies(for: URL(string: Self.base)!) ?? []
        PortalStub.install(Self.simulation)
        _ = try await portal().search(plate: "MULTI123")
        let after = HTTPCookieStorage.shared.cookies(for: URL(string: Self.base)!) ?? []
        #expect(after.map(\.name) == shared.map(\.name))
        #expect(!after.contains { $0.value.hasPrefix("simulation") })
    }

    // MARK: New plates

    @Test func newPlateLookupNeedsEveryTicketToNameThePlate() async throws {
        PortalStub.install(Self.simulation)
        let portal = portal(spacing: .zero)
        await #expect(throws: PortalError.missingPlate) { try await portal.lookUp(plate: "NOPLATE1") }
        // A saved car's re-check accepts the same answer.
        #expect(try await portal.search(plate: "NOPLATE1").map(\.number) == ["TEST001"])
        #expect(try await portal.lookUp(plate: "TEST123").map(\.number) == ["TEST001"])
    }

    @Test func refusesATicketForAnotherPlate() async {
        PortalStub.install { seen in
            Self.isSearch(seen)
                ? .text("{\"tickets\": [\(VehicleFixtures.text("ticket_conftest_raw_ticket.json"))]}")
                : Self.simulation(seen)
        }
        let portal = portal(spacing: .zero)
        await #expect(throws: PortalError.differentPlate) { try await portal.lookUp(plate: "OTHER123") }
        await #expect(throws: PortalError.differentPlate) { try await portal.search(plate: "OTHER123") }
    }

    // MARK: Redirects

    @Test func followsARedirectThatStaysOnTheTicketPages() async throws {
        PortalStub.install { seen in
            switch (seen.method, seen.path) {
            case ("GET", "/tickets/"):
                return Reply(status: 302, headers: ["Location": "/tickets/index.php", "Set-Cookie": "AW9_CSRF=simulation-token; Path=/"])
            case ("GET", "/tickets/index.php"):
                // The cookie set by the redirect comes along.
                guard seen.header("Cookie") == "AW9_CSRF=simulation-token" else { return Reply(status: 400) }
                return Reply(headers: ["Set-Cookie": "AW9_SESSIONID=simulation-session; Path=/"])
            default:
                return Self.simulation(seen)
            }
        }
        #expect(try await portal().search(plate: "MULTI123").count == 2)
        #expect(PortalStub.seen.map(\.path) == ["/tickets/", "/tickets/index.php", "/api/tickets/index.php"])
        expectOnlyPortalRequests()
    }

    @Test(arguments: [
        "https://example.com/tickets/",
        "http://mvb.syr.gov/api/tickets/index.php?cmd=search_tickets",
        "https://mvb.syr.gov:8443/tickets/",
        "https://user:secret@mvb.syr.gov/tickets/",
        "/api/tickets/index.php?cmd=pay_ticket&ticketid=1",
        "/tickets/pay/1",
        "/tickets/index.php?cmd=detail&ticketid=1",
        "/api/tickets/index.php?cmd=get_ticket_detail&cmd=search_tickets",
        "/admin",
    ])
    func refusesARedirectAwayFromTheTicketPages(_ location: String) async {
        PortalStub.install { seen in
            Self.isSearch(seen) ? Reply(status: 303, headers: ["Location": location]) : Self.simulation(seen)
        }
        await #expect(throws: PortalError.unavailable(status: 303)) { try await portal().search(plate: "MULTI123") }
        #expect(requestKinds() == ["session", "search"])
        expectOnlyPortalRequests()
    }

    @Test func stopsFollowingAfterFiveRedirects() async {
        PortalStub.install { seen in
            Self.isSession(seen) ? Reply(status: 302, headers: ["Location": "/tickets/"]) : Self.simulation(seen)
        }
        await #expect(throws: PortalError.unavailable(status: 302)) { try await portal().search(plate: "MULTI123") }
        #expect(PortalStub.seen.count == 1 + TicketPortal.maximumRedirects)
    }

    @Test func allowsOnlyTheTicketPagesAndTwoCommands() {
        let base = URL(string: Self.base)!
        let allowed = [
            "https://mvb.syr.gov/tickets/",
            "https://mvb.syr.gov/tickets",
            "https://MVB.SYR.GOV/tickets/index.php",
            "https://mvb.syr.gov:443/tickets/",
            "https://mvb.syr.gov/api/tickets/index.php?cmd=search_tickets",
            "https://mvb.syr.gov/api/tickets/index.php?cmd=get_ticket_detail&ticketid=123",
        ]
        let refused = [
            "https://mvb.syr.gov/",
            "https://mvb.syr.gov/api/tickets/index.php",
            "https://mvb.syr.gov/api/tickets/index.php?cmd=pay",
            "https://mvb.syr.gov/api/tickets/index.php?cmd=get_ticket_detail&ticketid=1&next=pay",
            "https://mvb.syr.gov/tickets/payment",
            "https://mvb.syr.gov/tickets/%70ay",
            "https://mvb.syr.gov/tickets/?cmd=detail",
            "https://mvb.syr.gov/ticketsX",
            "https://mvb.syr.gov.example.com/tickets/",
            "https://services.arcgis.com/tickets/",
            "http://mvb.syr.gov/tickets/",
        ]
        for url in allowed { #expect(TicketPortal.isAllowed(URL(string: url)!, base: base), "\(url)") }
        for url in refused { #expect(!TicketPortal.isAllowed(URL(string: url)!, base: base), "\(url)") }
    }

    @Test func usesTheTasksDefaults() {
        let standard = TicketPortal.Configuration.standard
        #expect(standard.baseURL.absoluteString == "https://mvb.syr.gov")
        #expect(standard.userAgent == "CurbWatch-iOS/1.0 (personal ticket lookup)")
        #expect(standard.requestTimeout == 20)
        #expect(standard.resourceTimeout == 20)
        #expect(standard.attempts == 3)
        #expect(standard.spacing == .milliseconds(1100))
    }
}
