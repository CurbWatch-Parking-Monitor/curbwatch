import CoreLocation
import Foundation
import Testing
@testable import CurbWatch

/// Checks the parts of Contract.swift that are already written (kept as they are by the
/// builders) against the research fixtures, and that the test seams compile: a fake portal,
/// an injected file and clock.
@Suite struct VehiclesContractTests {
    @MainActor @Test func onlyFullCollapseClosesAddForm() async {
        let panel = PanelModel()
        panel.showSection(.vehicles)
        panel.openAddForm()
        for _ in 0..<20 where panel.vehiclePage == .list { await Task.yield() }
        guard case .add = panel.vehiclePage else {
            Issue.record("The Add form never opened")
            return
        }
        let form = panel.vehiclePage
        panel.detent = PanelDetents.summary
        await Task.yield()
        #expect(panel.vehiclePage == form)
        panel.detent = PanelDetents.peek
        #expect(panel.move == .back)
        for _ in 0..<20 where panel.vehiclePage != .list { await Task.yield() }
        #expect(panel.vehiclePage == .list)
        #expect(panel.size == .peek)
    }

    @MainActor @Test func addFormSlidesForwardFromEveryHeight() async {
        for size in [PanelModel.Size.peek, .summary, .full] {
            let panel = PanelModel()
            panel.showSection(.vehicles)
            panel.size = size
            panel.openAddForm()
            #expect(panel.size == .full)
            #expect(panel.move == .forward)
            // The outgoing list gets the direction before the animated page change.
            #expect(panel.vehiclePage == .list)
            for _ in 0..<20 where panel.vehiclePage == .list { await Task.yield() }
            #expect(panel.vehiclePage.parent == .list)
            guard case .add = panel.vehiclePage else {
                Issue.record("The sheet expanded without the Add form")
                return
            }
        }
    }

    // research/fixtures/derived_plate_cases.json
    @Test(arguments: [
        ("local-123", "LOCAL123"), ("test-123", "TEST123"), ("TEST 123", "TEST123"), ("data-123", "DATA123"),
        ("DATA 123", "DATA123"), ("LOCAL123", "LOCAL123"), ("ABCDEFGHIJ", "ABCDEFGHIJ"), ("ab c-d\t1", "ABCD1"),
        ("maß1", "MASS1"), ("123", "123"), ("A\u{00A0}B", "AB"),
    ])
    func acceptsPlates(input: String, plate: String) {
        #expect(PlateText.validated(input) == plate)
    }

    @Test(arguments: ["<script>", "<bad>", "", "ABCDEFGHIJK", "AB.C", "abc\u{2013}123", "A B C D E F G H I J"])
    func rejectsPlates(input: String) {
        #expect(PlateText.validated(input) == nil)
    }

    @Test func cleansPortalPlates() {
        #expect(PlateText.cleaned("tst-123 ") == "TST123")
        #expect(PlateText.cleaned("") == "")
        #expect(PlateText.normalize("ab-c 1.2") == "ABC1.2")
    }

    // research/fixtures/derived_plate_state_cases.json
    @Test func readsPlateStates() throws {
        #expect(PlateState.all.count == 56)
        #expect(PlateState(code: " ny ")?.code == "NY")
        #expect(PlateState(code: "ma")?.name == "Massachusetts")
        for code in ["DC", "PR", "VI"] { #expect(PlateState(code: code) != nil) }
        for bad in ["ZZ", "New York", "<script>", "52", "", "  "] { #expect(PlateState(code: bad) == nil) }
        #expect(PlateState.byName.first?.code == "AL")
        #expect(PlateState.byName.last?.code == "WY")
        let data = try JSONEncoder().encode([PlateState.newYork])
        #expect(String(decoding: data, as: UTF8.self) == "[\"NY\"]")
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([PlateState].self, from: Data("[\"ZZ\"]".utf8)) }
    }

    private func ticket(_ number: String, status: Int?, balance: Int, issued: Date? = nil) -> PortalTicket {
        PortalTicket(
            number: number, issuedAt: issued, violation: "Parking violation", locationName: "WAVERLY AVE",
            locationID: "39", streetKey: "WAVERLY AVE", fineCents: 2500, surchargeCents: 1500,
            additionalFeesCents: 500, balanceCents: balance, statusID: status, status: "x"
        )
    }

    // expected/search_result_paid_unpaid_dismissed.aggregates.json
    @Test func addsUpPaidUnpaidAndDismissed() {
        let summary = VehicleSummary([
            ticket("TEST001", status: 19, balance: 0), ticket("UNPAID", status: 96, balance: 4500),
            ticket("DISMISSED", status: 12, balance: 0),
        ])
        #expect(summary.ticketCount == 3)
        #expect(summary.balanceCents == 4500)
        #expect(summary.chargesCents == 13500)
        #expect(summary.totalPaidCents == 4500)
        #expect(summary.paidTicketCount == 1)
        #expect(summary.outstandingTicketCount == 1)
        let doubled = summary + summary
        #expect(doubled.totalPaidCents == 9000 && doubled.ticketCount == 6)
    }

    @MainActor @Test func separatesPendingFromOwedUntilADecision() throws {
        let old = #"{"number":"CASE1","statusID":13,"status":"Status 13","balanceCents":4000,"firstSeenAt":700000000}"#
        var saved = try JSONDecoder().decode(SavedTicket.self, from: Data(old.utf8))
        #expect(saved.status == "Adjudication pending")
        #expect(TicketStanding(saved) == .pending)
        let pending = VehicleSummary(tickets: [saved])
        #expect(pending.balanceCents == 0 && pending.pendingCents == 4000)
        #expect(pending.outstandingTicketCount == 0 && pending.paidTicketCount == 0)
        let both = pending + VehicleSummary([ticket("OTHER", status: 96, balance: 2500)])
        #expect(both.balanceCents == 2500 && both.pendingCents == 4000)
        #expect(both.ticketCount == 2 && both.outstandingTicketCount == 1)
        _ = saved.update(from: ticket("CASE1", status: 16, balance: 4000), seenAt: .now)
        #expect(TicketStanding(saved) == .owed)
        let after = VehicleSummary(tickets: [saved])
        #expect(after.balanceCents == 4000 && after.pendingCents == 0)
    }

    @Test func readsSavedTicketsThroughTheRecord() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var saved = SavedTicket(ticket("A1", status: 96, balance: 4500), seenAt: now)
        #expect(saved.id == "A1" && saved.balanceCents == 4500 && saved.isOutstanding && !saved.isPaid)
        let unchanged = saved.update(from: ticket("A1", status: 96, balance: 4500), seenAt: now + 60)
        let changed = saved.update(from: ticket("A1", status: 19, balance: 0), seenAt: now + 120)
        #expect(!unchanged && changed)
        #expect(saved.isPaid && saved.firstSeenAt == now && saved.lastSeenAt == now + 120)
    }

    @Test func listsNewestFirstAndUndatedLast() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let old = SavedTicket(ticket("OLD", status: nil, balance: 0, issued: base), seenAt: base)
        let new = SavedTicket(ticket("NEW", status: nil, balance: 0, issued: base + 86_400), seenAt: base)
        let undated = SavedTicket(ticket("UNDATED", status: nil, balance: 0), seenAt: base + 10)
        #expect([undated, old, new].sorted(by: SavedTicket.listOrder).map(\.id) == ["NEW", "OLD", "UNDATED"])
    }

    private func spaced(_ text: String) -> String {
        text.replacing("\u{202F}", with: " ").replacing("\u{00A0}", with: " ")
    }

    @Test func formatsMoneyAndDates() {
        #expect(VehicleFormat.money(cents: 8500) == "$85")
        #expect(VehicleFormat.money(cents: 8550) == "$85.50")
        #expect(VehicleFormat.money(cents: 0) == "$0")
        let issued = Date(timeIntervalSince1970: 1_730_730_600) // 2024-11-04T14:30:00Z
        #expect(spaced(VehicleFormat.issued(issued)) == "Nov 4, 2024 at 9:30 AM")
        #expect(VehicleFormat.issued(nil) == "Issue time unavailable")
        #expect(VehicleFormat.day(issued) == "Nov 4, 2024")
        #expect(spaced(VehicleFormat.checked(issued, now: issued + 3600)) == "Checked 9:30 AM")
        #expect(spaced(VehicleFormat.checked(issued, now: issued + 86_400 * 3)) == "Checked Nov 4 at 9:30 AM")
    }

    @Test func reportsChecks() {
        let a = UUID(), b = UUID()
        #expect(RefreshReport(outcomes: [a: .checked(new: 1, updated: 2)]).message == "Check complete. 1 new ticket, 2 updated.")
        #expect(RefreshReport(outcomes: [a: .checked(new: 2, updated: 0)]).message == "Check complete. 2 new tickets, 0 updated.")
        #expect(RefreshReport(outcomes: [a: .checked(new: 0, updated: 0)]).message == "Check complete. No changes.")
        let failed = RefreshReport(outcomes: [a: .failed(PortalError.offline.message), b: .skipped])
        #expect(failed.message == PortalError.offline.message && failed.errors.count == 1)
    }

    @MainActor @Test func pagesKnowWhereBackGoes() {
        let id = UUID()
        let ref = TicketRef(vehicleID: id, number: "A1")
        #expect(VehiclePage.ticket(ref).parent == .vehicle(id))
        #expect(VehiclePage.vehicle(id).parent == .list)
        #expect(VehiclePage.list.parent == nil)
        let draft = VehicleDraft()
        #expect(VehiclePage.scan(draft).parent == .add(draft))
        #expect(VehiclePage.add(draft) != .add(VehicleDraft()))
        #expect(draft.state == .newYork)
        #expect(VehicleDraft(plate: "<bad>").plateProblem == PlateText.problem)
        #expect(VehicleDraft(plate: "abc 123").normalizedPlate == "ABC123")
    }

    @Test func captionsPlacesWithoutInventingPoints() {
        let line = [CLLocationCoordinate2D(latitude: 43.04, longitude: -76.15), CLLocationCoordinate2D(latitude: 43.041, longitude: -76.15)]
        let block = StreetBlock(
            id: 3, streetID: 1, streetName: "S Salina St", number: 100, from: "Water", to: "Fayette",
            lines: [line], ticketCount: 0, typicalFine: nil, topCategories: [], masks: Array(repeating: 0, count: 168)
        )
        let street = StreetEntry(id: 1, name: "S Salina St", blockIDs: [3, 4])
        #expect(TicketPlace.block(block).caption == "On the 100 block of S Salina St")
        #expect(TicketPlace.street(street).caption == "Somewhere on S Salina St")
        #expect(TicketPlace.street(street).highlightedBlockIDs == [3, 4])
        #expect(TicketPlace.street(street).pin == nil && TicketPlace.block(block).pin == nil)
        #expect(TicketPlace.corner(block, crossing: street, point: line[0]).pin?.latitude == 43.04)
        #expect(!TicketPlace.unplaced.isMappable)
    }

    @MainActor @Test func storeTakesAFakePortalAFileAndAClock() {
        let file = URL.temporaryDirectory.appending(path: "vehicles-\(UUID().uuidString).json")
        let store = VehicleStore(fileURL: file, portal: FakePortal(), now: { Date(timeIntervalSince1970: 0) })
        #expect(store.vehicles.isEmpty && store.totals == VehicleSummary())
        #expect(!store.accountBacked && VehicleStore().accountBacked)
    }
}

/// The shape a store test's fake portal takes.
private actor FakePortal: TicketSearching {
    var searched: [String] = []
    func history(for vehicle: Vehicle) async throws -> MonitoredHistory? {
        searched.append(vehicle.plate)
        return MonitoredHistory(tickets: [], lastSuccess: .now)
    }
    func endSession() {}
}
