import Foundation
import Testing
@testable import CurbWatch

/// The pure port of `backend/portal.py`, against the fixtures the backend itself produced
/// (research/fixtures): every payload variant, amounts, dates, statuses, plates, aggregates.
@Suite struct PortalParserTests {
    typealias Support = VehicleTestSupport

    // MARK: Search answers: every payload variant

    @Test func readsAListOfTickets() throws {
        let answer = try PortalParser.searchAnswer(from: VehicleFixtures.data("portal_search_multi_list.json"))
        guard case .tickets(let raw) = answer else {
            Issue.record("Expected tickets, got \(answer)")
            return
        }
        let tickets = try raw.map { raw throws(PortalError) in try PortalParser.normalize(raw, expectedPlate: "MULTI123") }
        #expect(tickets.map(\.number) == ["SIM001", "SIM002"])
    }

    @Test func readsTheRedirectToOneTicket() throws {
        let answer = try PortalParser.searchAnswer(from: VehicleFixtures.data("portal_search_single_redirect.txt"))
        #expect(answer == .detail(ticketID: "123"))
    }

    @Test func readsTheDetailOfOneTicket() throws {
        let raw = try PortalParser.detailTicket(from: VehicleFixtures.data("portal_detail_single_ticket.json"))
        let ticket = try PortalParser.normalize(raw, expectedPlate: "SINGLE123")
        #expect(ticket.number == "SIM003")
        #expect(ticket.fineCents == 2500)
        #expect(ticket.statusID == 19)
        #expect(ticket.isPaid)
    }

    @Test func readsTheNoTicketsScriptAsEmpty() throws {
        let answer = try PortalParser.searchAnswer(from: VehicleFixtures.data("portal_search_no_tickets_modal.txt"))
        #expect(answer == .tickets([]))
    }

    @Test func refusesAPageInsteadOfData() {
        #expect(throws: PortalError.pageInsteadOfData) {
            try PortalParser.searchAnswer(from: VehicleFixtures.data("portal_search_unknown_html.txt"))
        }
        #expect(throws: PortalError.pageInsteadOfData) {
            try PortalParser.searchAnswer(from: VehicleFixtures.data("portal_search_http_500.txt"))
        }
    }

    /// Text that says "No tickets found" must never count as an empty result.
    @Test func refusesAnErrorThatMentionsNoTickets() {
        #expect(throws: PortalError.unrecognizedSearchResponse) {
            try PortalParser.searchAnswer(from: VehicleFixtures.data("portal_search_json_error_mentions_no_tickets.json"))
        }
    }

    @Test func refusesTheErrorBodiesOfRejectedRequests() {
        for name in ["portal_search_session_rejected_403.json", "portal_search_not_multipart_400.json"] {
            #expect(throws: PortalError.unrecognizedSearchResponse) {
                try PortalParser.searchAnswer(from: VehicleFixtures.data(name))
            }
        }
    }

    /// The raw curl captures parse exactly as the simulation's bodies.
    @Test(arguments: [
        ("mock_http/search_multi_list.body.txt", "portal_search_multi_list.json"),
        ("mock_http/search_single_redirect.body.txt", "portal_search_single_redirect.txt"),
        ("mock_http/search_empty_modal.body.txt", "portal_search_no_tickets_modal.txt"),
    ])
    func readsTheCapturedBodiesAlike(_ capture: String, _ fixture: String) throws {
        let captured = try PortalParser.searchAnswer(from: VehicleFixtures.data(capture))
        let simulated = try PortalParser.searchAnswer(from: VehicleFixtures.data(fixture))
        #expect(captured == simulated)
    }

    @Test(arguments: [
        ("mock_http/search_unknown_html.body.txt", PortalError.pageInsteadOfData),
        ("mock_http/search_json_error_mentions_no_tickets.body.txt", .unrecognizedSearchResponse),
        ("mock_http/search_bad_csrf_403.body.txt", .unrecognizedSearchResponse),
        ("mock_http/search_no_session_cookie_403.body.txt", .unrecognizedSearchResponse),
        ("mock_http/search_not_multipart_400.body.txt", .unrecognizedSearchResponse),
    ])
    func refusesTheCapturedFailures(_ capture: String, _ error: PortalError) {
        #expect(throws: error) { try PortalParser.searchAnswer(from: VehicleFixtures.data(capture)) }
    }

    @Test func readsTheCapturedDetail() throws {
        let raw = try PortalParser.detailTicket(from: VehicleFixtures.data("mock_http/detail_get_ticket_detail.body.txt"))
        #expect(try PortalParser.normalize(raw, expectedPlate: "SINGLE123").number == "SIM003")
    }

    /// The other shapes backend.md §2 lists, read by body and never by Content-Type.
    @Test(arguments: [
        (#"{"tickets": []}"#, PortalParser.SearchAnswer.tickets([])),
        (#"  {"tickets": [{"ticket_number": "A1"}], "extra": 1}  "#, .tickets([.object(["ticket_number": .string("A1")])])),
        (#"$('#no_tickets_found').modal()"#, .tickets([])),
        (##"$("#no_tickets_found").modal();"##, .tickets([])),
        ("\n  $(\"#no_tickets_found\").modal();\n", .tickets([])),
        (#"redirect("https:\/\/mvb.syr.gov\/tickets\/index.php?cmd=detail&ticketid=55");"#, .detail(ticketID: "55")),
        (#"redirect ('/tickets/index.php?cmd=detail&ticketid=7')"#, .detail(ticketID: "7")),
        (#"redirect("/tickets/index.php?ticketid=8")"#, .detail(ticketID: "8")),
        (#"redirect("/tickets/index.php?cmd=detail&amp;ticketid=9");"#, .detail(ticketID: "9")),
        (#"  redirect("/tickets/index.php?cmd=detail&ticketid=10")  "#, .detail(ticketID: "10")),
        (#"{"data": "redirect(\"https://mvb.syr.gov/tickets/index.php?cmd=detail&ticketid=11\")"}"#, .detail(ticketID: "11")),
        (#"{"data": "redirect('/tickets/index.php?cmd=detail&ticketid=12')", "tickets": []}"#, .tickets([])),
    ])
    func readsEveryAnswerShape(_ body: String, _ expected: PortalParser.SearchAnswer) throws {
        #expect(try PortalParser.searchAnswer(from: Data(body.utf8)) == expected)
    }

    @Test(arguments: [
        (#"{"tickets": null}"#, PortalError.unrecognizedSearchResponse),
        (#"{"tickets": {"a": 1}}"#, .unrecognizedSearchResponse),
        (#"{"type": "error", "message": "No tickets found"}"#, .unrecognizedSearchResponse),
        (#"{}"#, .unrecognizedSearchResponse),
        (#"[]"#, .unexpectedResponse),
        (#"[{"ticket_number": "A1"}]"#, .unexpectedResponse),
        (#""text""#, .unexpectedResponse),
        (#"null"#, .unexpectedResponse),
        (#"42"#, .unexpectedResponse),
        // A command other than detail (a payment page, say) is never followed.
        (#"redirect("/tickets/index.php?cmd=pay&ticketid=13")"#, .unrecognizedSearchResponse),
        (#"redirect("/tickets/index.php?cmd=detail")"#, .unrecognizedSearchResponse),
        (#"{"data": "redirect('/tickets/index.php?cmd=checkout&ticketid=14')"}"#, .unrecognizedSearchResponse),
        (#"{"data": "nothing to see"}"#, .unrecognizedSearchResponse),
        (##"$("#no_tickets_found").modal(); alert(1)"##, .pageInsteadOfData),
        (##"$("#tickets_found").modal();"##, .pageInsteadOfData),
        ("<html>No tickets found</html>", .pageInsteadOfData),
        ("No tickets found", .pageInsteadOfData),
        ("", .pageInsteadOfData),
        ("window.redirect(\"/tickets/?ticketid=1\")", .pageInsteadOfData),
    ])
    func refusesEveryOtherShape(_ body: String, _ error: PortalError) {
        #expect(throws: error) { try PortalParser.searchAnswer(from: Data(body.utf8)) }
    }

    @Test(arguments: [
        (#"{"ticket": null}"#, PortalError.unrecognizedSearchResponse),
        (#"{"ticket": "SIM003"}"#, .unrecognizedSearchResponse),
        (#"{"tickets": [{"ticket_number": "SIM003"}]}"#, .unrecognizedSearchResponse),
        (#"[]"#, .unexpectedResponse),
        ("<html>Gone</html>", .pageInsteadOfData),
    ])
    func refusesABadDetail(_ body: String, _ error: PortalError) {
        #expect(throws: error) { try PortalParser.detailTicket(from: Data(body.utf8)) }
    }

    // MARK: Session and request body

    private func cookie(_ name: String, _ value: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: "mvb.syr.gov", .path: "/"])!
    }

    @Test func readsTheSessionToken() {
        #expect(PortalParser.sessionToken(from: [cookie("AW9_SESSIONID", "s"), cookie("AW9_CSRF", "simulation-token")]) == "simulation-token")
        #expect(PortalParser.sessionToken(from: [cookie("AW9_CSRF", "tok%3Den%2Fcoded")]) == "tok=en/coded")
        // Bad escapes stay as they are (Python's unquote).
        #expect(PortalParser.sessionToken(from: [cookie("AW9_CSRF", "a%zzb%2")]) == "a%zzb%2")
        #expect(PortalParser.sessionToken(from: [cookie("AW9_CSRF", "caf%C3%A9")]) == "café")
        #expect(PortalParser.sessionToken(from: [cookie("AW9_SESSIONID", "s")]) == nil)
        #expect(PortalParser.sessionToken(from: []) == nil)
    }

    @Test func writesTheSearchFormAsTheBackendDoes() {
        let boundary = "0123456789abcdef0123456789abcdef"
        let body = PortalParser.searchBody(plate: "TEST123", boundary: boundary)
        #expect(body.count == 247)
        let expected = "--\(boundary)\r\nContent-Disposition: form-data; name=\"ticket_plate_vin\"\r\n\r\nTEST123\r\n"
            + "--\(boundary)\r\nContent-Disposition: form-data; name=\"formid\"\r\n\r\nticket_search_form\r\n"
            + "--\(boundary)--\r\n"
        #expect(String(decoding: body, as: UTF8.self) == expected)
    }

    @Test func decodesQueriesAndEntitiesAsPython() {
        #expect(PortalParser.queryValues("cmd=detail&ticketid=1&blank=&flag&a+b=c%2Fd") == ["cmd": ["detail"], "ticketid": ["1"], "a b": ["c/d"]])
        #expect(PortalParser.percentDecoded("%41%2x%") == "A%2x%")
        #expect(PortalParser.htmlUnescaped("a&amp;b&quot;c&#39;d&#x41;&lt;&gt;&unknown;&amp") == "a&b\"c'dA<>&unknown;&")
    }

    // MARK: Amounts

    @Test(arguments: Support.rows("derived_cents_cases.json"))
    func readsAmountsAsTheBackend(_ row: JSONValue) throws {
        if let output = row["output"] {
            #expect(try PortalParser.cents(row["input"]) == output.testInt)
        } else {
            #expect(row["error"]?.testString == "The portal returned an invalid monetary amount")
            #expect(throws: PortalError.invalidAmount) { try PortalParser.cents(row["input"]) }
        }
    }

    @Test(arguments: [
        // Banker's rounding on the exact decimal, as Decimal.quantize(ROUND_HALF_EVEN).
        (#""2.675""#, 268), (#""2.665""#, 266), (#""-0.005""#, 0), (#""-0.015""#, -2), (#""0.0051""#, 1),
        // Python's Decimal grammar.
        (#""1.""#, 100), (#"".5""#, 50), (#""+5""#, 500), (#""1E-3""#, 0), (#""\t7\n""#, 700), (#""-0""#, 0),
        // JSON numbers go through str(float) first.
        ("1.005", 100), ("25.50", 2550), ("1e2", 10000), ("-0.0", 0), ("100000", 10_000_000),
        // Mongo wrappers.
        (#"{"$numberDecimal": null, "$numberInt": "5"}"#, 0), (#"{"$numberInt": 7}"#, 700),
        (#"{"$numberDecimal": "1.10", "$numberInt": "9"}"#, 110), (#"{"$numberLong": "5"}"#, 0),
    ])
    func roundsAndReadsEdgeAmounts(_ json: String, _ cents: Int) throws {
        #expect(try PortalParser.cents(JSONValue(jsonData: Data(json.utf8))) == cents)
    }

    @Test(arguments: [
        #""1 000""#, #""25 USD""#, #""1e""#, #""--5""#, #"".""#, #""snan""#, #""-Infinity""#, #""inf""#,
        "NaN", "Infinity", #""1e400""#, #"[25]"#, #"{"$numberDecimal": "x"}"#, #"{"$numberDecimal": "25,00"}"#,
    ])
    func refusesBadAmounts(_ json: String) throws {
        let value = try JSONValue(jsonData: Data(json.utf8))
        #expect(throws: PortalError.invalidAmount) { try PortalParser.cents(value) }
    }

    @Test func treatsAMissingAmountAsZero() throws {
        #expect(try PortalParser.cents(nil) == 0)
        #expect(try PortalParser.cents(.object([:])) == 0)
        #expect(try PortalParser.cents(.array([])) == 0)
        #expect(try PortalParser.cents(.string("0.00")) == 0)
    }

    // MARK: Dates

    @Test(arguments: Support.rows("derived_issue_time_cases.json"))
    func readsIssueTimesAsTheBackend(_ row: JSONValue) throws {
        switch row["output"] {
        case .string(let expected)?:
            let date = try #require(try PortalParser.issueTime(row["input"]))
            #expect(abs(date.timeIntervalSince1970 - Support.utc(expected).timeIntervalSince1970) < 0.000_001)
        case .null?:
            #expect(try PortalParser.issueTime(row["input"]) == nil)
        default:
            #expect(row["error"]?.testString == "The portal returned an invalid issue date")
            #expect(throws: PortalError.invalidIssueDate) { try PortalParser.issueTime(row["input"]) }
        }
    }

    @Test(arguments: [
        // Python 3.12's fromisoformat forms: short times, basic formats, any separator.
        ("2024-11-04T09:30", "2024-11-04T14:30:00+00:00"),
        ("2024-11-04T09", "2024-11-04T14:00:00+00:00"),
        ("20241104T093000", "2024-11-04T14:30:00+00:00"),
        ("2024-11-04T0930", "2024-11-04T14:30:00+00:00"),
        ("2024-11-04x09:30:00", "2024-11-04T14:30:00+00:00"),
        ("2024-11-04T09:30:00.5Z", "2024-11-04T09:30:00.5+00:00"),
        ("2024-11-04T09:30:00.1234567", "2024-11-04T14:30:00.123456+00:00"),
        ("2024-11-04T09:30:00+0130", "2024-11-04T08:00:00+00:00"),
        ("2024-11-04T09:30:00-05", "2024-11-04T14:30:00+00:00"),
        ("2024-11-04T09:30:00+00:00:30", "2024-11-04T09:29:30+00:00"),
        ("2024-02-29", "2024-02-29T05:00:00+00:00"),
        // Daylight saving: the repeated hour is its first (EDT) pass, the skipped hour keeps EST.
        ("2024-11-03T01:00:00", "2024-11-03T05:00:00+00:00"),
        ("2024-11-03T01:59:59", "2024-11-03T05:59:59+00:00"),
        ("2024-11-03T02:00:00", "2024-11-03T07:00:00+00:00"),
        ("2024-03-10T01:59:00", "2024-03-10T06:59:00+00:00"),
        ("2024-03-10T02:00:00", "2024-03-10T07:00:00+00:00"),
        ("2024-03-10T03:00:00", "2024-03-10T07:00:00+00:00"),
    ])
    func readsEdgeIssueTimes(_ text: String, _ expected: String) throws {
        let date = try #require(try PortalParser.issueTime(.string(text)))
        #expect(abs(date.timeIntervalSince1970 - Support.utc(expected).timeIntervalSince1970) < 0.000_001)
    }

    @Test(arguments: [
        "2024-02-30", "2023-02-29", "0000-01-01", "2024-13-01", "2024-11-04T25:00", "2024-11-04T09:60",
        "2024-11-04T09:30:00+5", "2024-11-04T09:3", "2024-11-04T09:30:00.", "2024/11/04",
        " 1730730600000", "1730730600000 ", "1.5e12", "None", "tomorrow", "2024-11-04T09:30:00Zulu",
    ])
    func refusesBadIssueTimes(_ text: String) {
        #expect(throws: PortalError.invalidIssueDate) { try PortalParser.issueTime(.string(text)) }
    }

    @Test func readsEpochMillisecondsInEveryWrapper() throws {
        let expected = Support.utc("2024-11-04T14:30:00+00:00")
        let wrapped: [JSONValue] = [
            .number("1730730600000"), .number("1730730600000.9"), .string("1730730600000"),
            .object(["$date": .number("1730730600000")]),
            .object(["$date": .object(["$numberLong": .string("1730730600000")])]),
        ]
        for value in wrapped {
            #expect(try PortalParser.issueTime(value) == expected)
        }
        // Python's bool is an int: True is 1 ms after the epoch.
        #expect(try PortalParser.issueTime(.bool(true)) == Date(timeIntervalSince1970: 0.001))
        // Past datetime's year 9999.
        #expect(throws: PortalError.invalidIssueDate) { try PortalParser.issueTime(.number("253402300800000")) }
        #expect(throws: PortalError.invalidIssueDate) { try PortalParser.issueTime(.number("1e300")) }
        #expect(throws: PortalError.invalidIssueDate) { try PortalParser.issueTime(.array([])) }
    }

    // MARK: Status, description, location, plate

    @Test(arguments: Support.rows("derived_status_cases.json"))
    func mapsStatusesAsTheBackend(_ row: JSONValue) throws {
        let input = try #require(row["input"])
        let expectedID: Int? = switch row["status_id"] {
        case .string(let text)?: Int(text)
        case let value?: value.testInt
        case nil: nil
        }
        let status = PortalParser.status(of: input)
        #expect(status.id == expectedID, "\(row["case"]?.testString ?? "")")
        #expect(status.label == row["status"]?.testString, "\(row["case"]?.testString ?? "")")
        let ticket = try PortalParser.normalize(input, expectedPlate: "")
        #expect(ticket.statusID == expectedID)
        #expect(ticket.status == row["status"]?.testString)
    }

    @Test(arguments: [JSONValue.number("13"), .string("13")])
    func pendingAdjudicationPreservesTheReportedBalance(_ code: JSONValue) throws {
        let raw = JSONValue.object([
            "ticket_number": .string("TEST13"), "tstatusid": code, "balance": .string("40.00"),
            "tstatus": .string("Open"),
        ])
        let ticket = try PortalParser.normalize(raw, expectedPlate: "")
        #expect(ticket.statusID == 13 && ticket.status == "Adjudication pending")
        #expect(ticket.balanceCents == 4000 && !ticket.isOutstanding)
        #expect(!ticket.isPaid && !ticket.isDismissed)
    }

    @Test func statusDrivesPaidAndDismissed() {
        let paid = Support.ticket("A", status: 19)
        let dismissed = Support.ticket("B", status: 12)
        let sustained = Support.ticket("C", balance: 3500, status: 16)
        #expect(paid.isPaid && !paid.isDismissed && !paid.isOutstanding)
        #expect(dismissed.isDismissed && !dismissed.isPaid)
        #expect(sustained.isOutstanding && !sustained.isPaid)
        #expect(PortalParser.status(of: .object(["tstatusid": .string(" 19 ")])) == (id: 19, label: "Status  19 "))
    }

    @Test(arguments: Support.rows("derived_description_cases.json"))
    func describesViolationsAsTheBackend(_ row: JSONValue) throws {
        let ticket = try PortalParser.normalize(try #require(row["input"]), expectedPlate: "")
        #expect(ticket.violation == row["description"]?.testString)
        #expect(ticket.fineCents == row["fine_cents"]?.testInt)
    }

    @Test(arguments: Support.rows("derived_location_cases.json"))
    func readsLocationsAsTheBackend(_ row: JSONValue) throws {
        let ticket = try PortalParser.normalize(try #require(row["input"]), expectedPlate: "")
        #expect(ticket.locationName == row["location_name"]?.testString)
        #expect(ticket.locationID == row["location_id"]?.testString)
        #expect(ticket.streetKey == row["street_key"]?.testString)
    }

    @Test(arguments: Support.rows("derived_street_key_cases.json"))
    func keysStreetsAsTheBackend(_ row: JSONValue) throws {
        let input = try #require(row["input"]?.testString)
        #expect(PortalParser.streetKey(input) == row["backend_street_key"]?.testString)
    }

    @Test(arguments: Support.rows("derived_ticket_plate_check_cases.json"))
    func checksTheTicketsPlate(_ row: JSONValue) throws {
        var raw: [String: JSONValue] = ["ticket_number": .string("X1")]
        raw["plate_number"] = row["plate_number"]
        let expected = row["expected_plate"]?.testString ?? ""
        if row["error"] == .null {
            #expect(try PortalParser.normalize(.object(raw), expectedPlate: expected).number == "X1")
        } else {
            #expect(throws: PortalError.differentPlate) { try PortalParser.normalize(.object(raw), expectedPlate: expected) }
        }
    }

    @Test func cleansTheTicketsPlate() {
        #expect(PortalParser.ticketPlate(.object(["plate_number": .string("test-123")])) == "TEST123")
        #expect(PortalParser.ticketPlate(.object(["plate_number": .number("123")])) == "123")
        #expect(PortalParser.ticketPlate(.object(["plate_number": .null])) == "")
        #expect(PortalParser.ticketPlate(.object([:])) == "")
    }

    @Test(arguments: Support.rows("derived_plate_cases.json"))
    func normalizesAndValidatesPlates(_ row: JSONValue) throws {
        let input = try #require(row["input"]?.testString)
        #expect(PlateText.validated(input) == row["plate"]?.testString)
    }

    @Test(arguments: Support.rows("derived_plate_state_cases.json"))
    func readsPlateStates(_ row: JSONValue) {
        let state = row["input"]?.testString.flatMap { PlateState(code: $0) }
        #expect(state?.code == row["plate_state"]?.testString)
    }

    @Test func listsPlateStatesInTheBackendsOrder() {
        // The file is an object; read its keys in written order.
        let text = VehicleFixtures.text("plate-states.json")
        let pairs = text.matches(of: /"([A-Z]{2})":\s*"([^"]+)"/).map { (String($0.output.1), String($0.output.2)) }
        #expect(pairs.count == 56)
        #expect(PlateState.all.map(\.code) == pairs.map(\.0))
        #expect(PlateState.all.map(\.name) == pairs.map(\.1))
        #expect(PlateState.newYork.name == "New York")
    }

    // MARK: Whole tickets

    static let ticketFixtures: [(file: String, plate: String, expected: String)] = [
        ("ticket_conftest_raw_ticket.json", "TEST123", "ticket_conftest_raw_ticket.normalized.json"),
        ("ticket_conftest_raw_ticket.json", "OTHER123", "ticket_conftest_raw_ticket.as_OTHER123.normalized.json"),
        ("ticket_missing_plate_number.json", "TEST123", "ticket_missing_plate_number.normalized.json"),
        ("ticket_missing_ticket_number.json", "TEST123", "ticket_missing_ticket_number.normalized.json"),
        ("ticket_paid_totals_paid_with_surcharge_and_uplift.json", "TEST123", "ticket_paid_totals_paid_with_surcharge_and_uplift.normalized.json"),
        ("ticket_paid_totals_unpaid_status96.json", "TEST123", "ticket_paid_totals_unpaid_status96.normalized.json"),
        ("ticket_paid_totals_dismissed_status12.json", "TEST123", "ticket_paid_totals_dismissed_status12.normalized.json"),
        ("ticket_repeated_check_updated_status16.json", "TEST123", "ticket_repeated_check_updated_status16.normalized.json"),
        ("ticket_surcharge_has_its_own_issue_date.json", "TEST123", "ticket_surcharge_has_its_own_issue_date.normalized.json"),
        ("ticket_multiple_violations_source_status.json", "TEST123", "ticket_multiple_violations_source_status.normalized.json"),
        ("ticket_sustained_balance_35.json", "TEST123", "ticket_sustained_balance_35.normalized.json"),
        ("ticket_sustained_balance_0.json", "TEST123", "ticket_sustained_balance_0.normalized.json"),
        ("ticket_new_data_ticket.json", "TEST123", "ticket_new_data_ticket.normalized.json"),
        ("ticket_sim003_detail_violations_array.json", "SINGLE123", "ticket_sim003_detail_violations_array.normalized.json"),
    ]

    @Test(arguments: ticketFixtures)
    func normalizesEveryTicketFixture(_ file: String, _ plate: String, _ expectedFile: String) throws {
        let raw = try VehicleFixtures.json(file)
        let expected = try VehicleFixtures.json("expected/" + expectedFile)
        if let error = expected["error"]?.testString {
            let portalError: PortalError = error.contains("ticket number") ? .missingTicketNumber : .differentPlate
            #expect(throws: portalError) { try PortalParser.normalize(raw, expectedPlate: plate) }
            return
        }
        let ticket = try PortalParser.normalize(raw, expectedPlate: plate)
        #expect(ticket.number == expected["ticket_number"]?.testString)
        if let issued = expected["issued_at"]?.testString {
            #expect(ticket.issuedAt == Support.utc(issued))
        } else {
            #expect(ticket.issuedAt == nil)
        }
        #expect(ticket.violation == expected["description"]?.testString)
        #expect(ticket.locationName == expected["location_name"]?.testString)
        #expect(ticket.locationID == expected["location_id"]?.testString)
        #expect(ticket.streetKey == expected["street_key"]?.testString)
        #expect(ticket.fineCents == expected["fine_cents"]?.testInt)
        #expect(ticket.balanceCents == expected["balance_cents"]?.testInt)
        #expect(ticket.surchargeCents == expected["surcharge_cents"]?.testInt)
        #expect(ticket.additionalFeesCents == expected["additional_fees_cents"]?.testInt)
        #expect(ticket.statusID == expected["status_id"]?.testInt)
        #expect(ticket.status == expected["status"]?.testString)
    }

    @Test func addsUpBalanceOwedAndTotalPaid() throws {
        let raw = try VehicleFixtures.json("search_result_paid_unpaid_dismissed.json").testArray
        let tickets = try raw.map { raw throws(PortalError) in try PortalParser.normalize(raw, expectedPlate: "TEST123") }
        let expected = try VehicleFixtures.json("expected/search_result_paid_unpaid_dismissed.aggregates.json")
        let summary = VehicleSummary(tickets)
        #expect(summary.ticketCount == expected["ticket_count"]?.testInt)
        #expect(summary.balanceCents == expected["balance_cents"]?.testInt)
        #expect(summary.chargesCents == expected["cost_cents"]?.testInt)
        #expect(summary.totalPaidCents == expected["total_spent_cents"]?.testInt)
        #expect(summary.paidTicketCount == expected["paid_ticket_count"]?.testInt)
        #expect(summary.outstandingTicketCount == expected["outstanding_ticket_count"]?.testInt)
        #expect(Set(tickets.map(\.streetKey)).count == expected["streets"]?.testInt)
        #expect(summary.newestIssuedAt == Support.utc("2024-11-04T14:30:00+00:00"))
        // Two vehicles' summaries add up to the summary of all their tickets.
        let split = VehicleSummary(tickets.prefix(1)) + VehicleSummary(tickets.dropFirst())
        #expect(split == summary)
    }

    @Test func oneBadTicketRejectsTheWholeResult() throws {
        let raw = try VehicleFixtures.json("search_result_bad_ticket_rolls_back.json").testArray
        #expect(raw.count == 2)
        #expect(throws: PortalError.missingTicketNumber) {
            for ticket in raw { _ = try PortalParser.normalize(ticket, expectedPlate: "TEST123") }
        }
    }

    @Test(arguments: [
        #"{"ticket_number": "X1", "violations": "abc"}"#,
        #"{"ticket_number": "X1", "violations": [5]}"#,
        #"{"ticket_number": "X1", "violation": "SPEEDING"}"#,
        #"{"ticket_number": "X1", "violation": {"type": "X"}}"#,
        #"{"ticket_number": "X1", "location": "MAIN ST"}"#,
        #"{"ticket_number": "X1", "surcharges": {"amount": 5}}"#,
        #"{"ticket_number": "X1", "uplifts": ["5"]}"#,
        #"{"ticket_number": "X1", "tstatusid": [19]}"#,
        #"["X1"]"#,
        #""X1""#,
    ])
    func refusesWrongTypedTickets(_ json: String) throws {
        let raw = try JSONValue(jsonData: Data(json.utf8))
        #expect(throws: PortalError.invalidTicketData) { try PortalParser.normalize(raw, expectedPlate: "") }
    }

    @Test func readsTicketNumbersAsPython() throws {
        func number(_ json: String) throws -> String {
            try PortalParser.normalize(JSONValue(jsonData: Data(json.utf8)), expectedPlate: "").number
        }
        #expect(try number(#"{"ticket_number": "  X1 "}"#) == "X1")
        #expect(try number(#"{"ticket_number": 12345}"#) == "12345")
        #expect(try number(#"{"ticket_number": 1.0}"#) == "1.0")
        for json in [#"{"ticket_number": 0}"#, #"{"ticket_number": "   "}"#, #"{"ticket_number": null}"#, #"{}"#] {
            #expect(throws: PortalError.missingTicketNumber) { try number(json) }
        }
    }

    // MARK: JSON as Python reads it

    @Test func readsJSONAsPython() throws {
        #expect(try JSONValue(jsonData: Data(#"{"a": 1, "a": 2}"#.utf8))["a"] == .number("2"))
        #expect(try JSONValue(jsonData: Data(#"[NaN, -Infinity]"#.utf8)) == .array([.number("NaN"), .number("-Infinity")]))
        #expect(try JSONValue(jsonData: Data(#""🚗 é""#.utf8)) == .string("🚗 é"))
        for bad in ["", "{", "[1,]", "01", "1e", "\"a\nb\"", "{\"a\" 1}", "tru", "[1] x"] {
            #expect(throws: (any Error).self) { try JSONValue(jsonData: Data(bad.utf8)) }
        }
    }

    @Test func printsNumbersAsPython() {
        let cases: [(String, String)] = [
            ("25", "25"), ("-0", "0"), ("25.0", "25.0"), ("25.50", "25.5"), ("1e2", "100.0"), ("1E+2", "100.0"),
            ("0.0001", "0.0001"), ("0.00001", "1e-05"), ("1e16", "1e+16"), ("1e15", "1000000000000000.0"),
            ("-0.0", "-0.0"), ("123456789012345678901234567890", "123456789012345678901234567890"),
            ("NaN", "nan"), ("Infinity", "inf"), ("-Infinity", "-inf"), ("0.1", "0.1"), ("1.5e300", "1.5e+300"),
        ]
        for (literal, printed) in cases {
            #expect(JSONValue.number(literal).pythonString == printed, "\(literal)")
        }
        #expect(JSONValue.null.pythonString == "None")
        #expect(JSONValue.bool(true).pythonString == "True")
        #expect(JSONValue.object(["a": .string("x")]).pythonString == "{'a': 'x'}")
        #expect(JSONValue.array([.number("1"), .null]).pythonString == "[1, None]")
    }
}
