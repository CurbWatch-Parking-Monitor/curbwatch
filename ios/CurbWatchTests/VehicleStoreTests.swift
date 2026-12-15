import Foundation
import Testing
@testable import CurbWatch

/// Persistence, throttling, the single queue and merging, with a scripted portal, a file of
/// the test's own and a settable clock.
@MainActor
@Suite struct VehicleStoreTests {
    typealias Support = VehicleTestSupport

    let file = Support.temporaryFile()
    let portal = ScriptedPortal()
    let clock = TestClock()

    func makeStore() -> VehicleStore {
        let clock = clock
        return VehicleStore(fileURL: file, portal: portal, now: { clock.now })
    }

    /// Looks up and saves a car with the portal answering `tickets`.
    @discardableResult
    func addCar(
        _ store: VehicleStore, plate: String = "TEST123", tickets: [PortalTicket] = [Support.ticket("A1")],
        nickname: String? = "Blue Civic", state: PlateState? = .newYork
    ) async throws -> Vehicle {
        await portal.then(plate, .success(tickets))
        let lookup = try await store.lookUp(plate: plate)
        return try store.add(lookup, kind: .car, nickname: nickname, state: state, confirmedNoTickets: tickets.isEmpty)
    }

    @Test func garageHistoryIncludesOlderTicketsAcrossVehicles() async throws {
        let store = makeStore()
        let now = Date.now
        try await addCar(store, tickets: (1...7).map {
            Support.ticket("A\($0)", issuedAt: now.addingTimeInterval(-Double($0)))
        })
        clock.advance(120)
        try await addCar(store, plate: "TEST456", tickets: [Support.ticket("B1", issuedAt: now)])
        let tickets = VehicleTicket.recent(in: store)
        #expect(tickets.map(\.ticket.id) == ["B1", "A1", "A2", "A3", "A4", "A5", "A6", "A7"])
    }

    // MARK: Persistence

    @Test func roundTripsThroughTheFile() async throws {
        let store = makeStore()
        let car = try await addCar(store, tickets: [Support.ticket("A1"), Support.ticket("A2", balance: 4500, status: 96, issuedAt: nil)])
        clock.advance(120)
        await portal.then("PLATE1", .success([]))
        let lookup = try await store.lookUp(plate: "plate-1")
        let plate = try store.add(lookup, kind: .plate, nickname: nil, state: PlateState(code: "NJ"), confirmedNoTickets: true)
        store.rename(car.id, to: "  Work car  ")
        #expect(store.saveFailed == false)
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))

        let reopened = makeStore()
        #expect(reopened.vehicles == store.vehicles)
        #expect(reopened.vehicles.map(\.id) == [car.id, plate.id])
        #expect(reopened.vehicle(car.id)?.nickname == "Work car")
        #expect(reopened.vehicle(plate.id)?.kind == .plate)
        #expect(reopened.vehicle(plate.id)?.state?.code == "NJ")
        #expect(reopened.tickets(for: car.id) == store.tickets(for: car.id))
        #expect(reopened.tickets(for: car.id).map(\.id) == ["A1", "A2"])
        #expect(reopened.ticket(TicketRef(vehicleID: car.id, number: "A2"))?.balanceCents == 4500)
        #expect(reopened.tickets(for: plate.id).isEmpty)
    }

    @Test func plateThemeIsReversibleAndLocalToOneVehicle() async throws {
        let store = makeStore()
        let car = try await addCar(store, state: PlateState(code: "VA"))
        let other = try await addCar(store, plate: "SECOND", tickets: [])
        let tickets = store.tickets(for: car.id)
        #expect(car.plateTheme == .standard)

        store.setPlateTheme(.virginia, for: car.id)
        let reopened = makeStore()
        #expect(reopened.vehicle(car.id)?.plateTheme == .virginia)
        #expect(reopened.vehicle(other.id) == other)
        #expect(reopened.tickets(for: car.id) == tickets)

        reopened.setPlateTheme(.standard, for: car.id)
        #expect(makeStore().vehicle(car.id) == car)
    }

    @Test func writesSortedKeysUnderTheVehiclesFolder() async throws {
        let store = makeStore()
        try await addCar(store)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasPrefix(#"{"entries":[{"tickets":[{"#))
        #expect(text.hasSuffix(#""version":1}"#))
        #expect(file.deletingLastPathComponent().lastPathComponent == "Vehicles")
        #expect(!store.accountBacked)
    }

    @Test func startsEmptyWithoutAFile() {
        let store = makeStore()
        #expect(store.vehicles.isEmpty)
        #expect(store.saveFailed == false)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test func setsAnUnreadableFileAsideWithoutOverwritingTheLast() async throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(makeStore().vehicles.isEmpty)
        try Data("[1, 2".utf8).write(to: file)
        let store = makeStore()
        #expect(store.vehicles.isEmpty)
        #expect(try String(contentsOf: folder.appending(path: "vehicles.unreadable.json"), encoding: .utf8) == "not json")
        #expect(try String(contentsOf: folder.appending(path: "vehicles.unreadable-2.json"), encoding: .utf8) == "[1, 2")
        // The store carries on and writes a fresh file.
        try await addCar(store)
        #expect(makeStore().vehicles.count == 1)
    }

    /// An older or newer app's file: unknown keys, missing fields, values this build can't read.
    @Test func readsOlderAndNewerFiles() throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = #"""
        {
          "version": 2,
          "futureField": {"anything": [1, 2, 3]},
          "entries": [
            {
              "vehicle": {"id": "5F7A1C3E-0000-4000-8000-000000000001", "plate": "old-123", "state": "ZZ", "kind": "truck", "plateTheme": "future", "color": "blue"},
              "tickets": [
                {"number": " T1 ", "firstSeenAt": 700000000, "fineCents": 2500, "statusID": 19, "photo": "x"},
                {"violation": "no number"},
                {"number": "T2", "lastSeenAt": 700000500, "issuedAt": "not a date", "balanceCents": 4500, "status": "Open"}
              ]
            },
            {"vehicle": {"plate": "<bad>"}, "tickets": []},
            {"vehicle": {"id": "5F7A1C3E-0000-4000-8000-000000000002", "plate": "PLATE2", "state": "nj", "kind": "plate", "addedAt": 700000000}},
            {"vehicle": {"id": "5F7A1C3E-0000-4000-8000-000000000003", "plate": "OLD123"}, "tickets": []},
            "garbage"
          ]
        }
        """#
        try Data(json.utf8).write(to: file)
        let store = makeStore()
        #expect(store.vehicles.map(\.plate) == ["OLD123", "PLATE2"])
        let old = try #require(store.vehicle(withPlate: "OLD123"))
        #expect(old.state == nil)
        #expect(old.plateTheme == .standard)
        #expect(old.kind == .car)
        #expect(old.addedAt == .distantPast)
        let plate = try #require(store.vehicle(withPlate: "PLATE2"))
        #expect(plate.kind == .plate)
        #expect(plate.plateTheme == .standard)
        #expect(plate.state?.code == "NJ")
        let tickets = store.tickets(for: old.id)
        #expect(Set(tickets.map(\.id)) == ["T1", "T2"])
        let first = try #require(tickets.first { $0.id == "T1" })
        #expect(first.violation == "Parking violation")
        #expect(first.locationName == "Unknown location")
        #expect(first.status == "Paid in full")
        #expect(first.firstSeenAt == Date(timeIntervalSinceReferenceDate: 700000000))
        #expect(first.lastSeenAt == first.firstSeenAt)
        let second = try #require(tickets.first { $0.id == "T2" })
        #expect(second.issuedAt == nil)
        #expect(second.status == "Open")
        #expect(second.firstSeenAt == Date(timeIntervalSinceReferenceDate: 700000500))
        // What couldn't be read is kept in a copy; the original stays until the next save.
        let copy = folder.appending(path: "vehicles.unreadable.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == json)
        #expect(try String(contentsOf: file, encoding: .utf8) == json)
    }

    @Test func savesWhatItKnowsAfterAPartialRead() async throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"entries": [{"vehicle": {"plate": "KEEP1"}}, {"vehicle": {}}]}"#.utf8).write(to: file)
        let store = makeStore()
        let kept = try #require(store.vehicles.first)
        store.rename(kept.id, to: "Kept")
        let reopened = makeStore()
        #expect(reopened.vehicles.map(\.plate) == ["KEEP1"])
        #expect(reopened.vehicles.first?.nickname == "Kept")
        #expect(reopened.vehicles.first?.id == kept.id)
    }

    // MARK: Adding

    @Test func addsOnlyWithAFreshLookupItMadeItself() async throws {
        let store = makeStore()
        // Made up rather than looked up.
        let forged = PlateLookup(plate: "TEST123", tickets: [Support.ticket("A1")], checkedAt: clock.now)
        #expect(throws: VehicleStoreError.lookupRequired) {
            try store.add(forged, kind: .car, nickname: nil, state: nil, confirmedNoTickets: false)
        }
        await portal.then("TEST123", .success([Support.ticket("A1")]))
        let lookup = try await store.lookUp(plate: "test 123")
        #expect(lookup.plate == "TEST123")
        #expect(lookup.checkedAt == clock.now)
        clock.advance(PlateLookup.lifetime + 1)
        #expect(throws: VehicleStoreError.lookupExpired) {
            try store.add(lookup, kind: .car, nickname: nil, state: nil, confirmedNoTickets: false)
        }
        #expect(store.vehicles.isEmpty)
    }

    @Test func needsConfirmationWhenNoTicketsWereFound() async throws {
        let store = makeStore()
        await portal.then("EMPTY1", .success([]))
        let lookup = try await store.lookUp(plate: "EMPTY1")
        #expect(throws: VehicleStoreError.noTicketsNotConfirmed) {
            try store.add(lookup, kind: .car, nickname: nil, state: nil, confirmedNoTickets: false)
        }
        let car = try store.add(lookup, kind: .car, nickname: nil, state: nil, confirmedNoTickets: true)
        #expect(car.lastChecked == lookup.checkedAt)
        #expect(car.lastSuccess == lookup.checkedAt)
        // A lookup authorizes one save.
        #expect(throws: VehicleStoreError.duplicatePlate) {
            try store.add(lookup, kind: .car, nickname: nil, state: nil, confirmedNoTickets: true)
        }
    }

    @Test func refusesDuplicatePlatesBeforeAskingThePortal() async throws {
        let store = makeStore()
        try await addCar(store)
        let callsBefore = await portal.calls.count
        await #expect(throws: VehicleStoreError.duplicatePlate) { try await store.lookUp(plate: "test-123") }
        await #expect(throws: VehicleStoreError.invalidPlate) { try await store.lookUp(plate: "<script>") }
        #expect(await portal.calls.count == callsBefore)
    }

    @Test func plateOnlyRecordsNeedAStateAndNoName() async throws {
        let store = makeStore()
        await portal.always("PLATE1", .success([Support.ticket("P1")]))
        let lookup = try await store.lookUp(plate: "PLATE1")
        #expect(throws: VehicleStoreError.stateRequired) {
            try store.add(lookup, kind: .plate, nickname: nil, state: nil, confirmedNoTickets: false)
        }
        // Naming it makes it a car, which needs no state.
        let car = try store.add(lookup, kind: .plate, nickname: "Rental", state: nil, confirmedNoTickets: false)
        #expect(car.kind == .car)
        #expect(car.nickname == "Rental")
        #expect(throws: VehicleStoreError.vehicleNotFound) { try store.setState(nil, for: UUID()) }
        try store.setState(.newYork, for: car.id)
        #expect(store.vehicle(car.id)?.state == .newYork)
    }

    @Test func keepsATicketOnOneVehicle() async throws {
        let store = makeStore()
        try await addCar(store, plate: "CAR1", tickets: [Support.ticket("SHARED")])
        await portal.then("CAR2", .success([Support.ticket("SHARED")]))
        let lookup = try await store.lookUp(plate: "CAR2")
        #expect(throws: VehicleStoreError.ticketOnAnotherVehicle) {
            try store.add(lookup, kind: .car, nickname: nil, state: nil, confirmedNoTickets: false)
        }
    }

    @Test func reportsPortalFailuresOnLookup() async throws {
        let store = makeStore()
        await portal.then("DOWN1", .failure(PortalError.offline))
        await #expect(throws: VehicleStoreError.portal(.offline)) { try await store.lookUp(plate: "DOWN1") }
        await portal.then("DOWN1", .failure(URLError(.badServerResponse)))
        await #expect(throws: VehicleStoreError.portal(.unavailable(status: nil))) { try await store.lookUp(plate: "DOWN1") }
        #expect(store.isLookingUp == false)
        #expect(await portal.endedSessions == 2)
    }

    // MARK: Checking

    @Test func waitsTwoMinutesPerVehicleAcrossReopens() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        #expect(store.nextGarageCheck == clock.now.addingTimeInterval(120))
        clock.advance(119)
        let reopened = makeStore()
        #expect(await reopened.refresh(car.id) == .skipped)
        #expect(await portal.calls == [.lookUp("TEST123")])
        clock.advance(1)
        #expect(reopened.nextGarageCheck == nil)
        #expect(await reopened.refresh(car.id) == .checked(new: 0, updated: 0))
        clock.advance(119)
        #expect(await reopened.refresh(car.id) == .skipped)
        clock.advance(1)
        #expect(await reopened.refresh(car.id) == .checked(new: 0, updated: 0))
        #expect(await portal.calls == [.lookUp("TEST123"), .search("TEST123"), .search("TEST123")])
    }

    @Test func aFailedCheckKeepsTheTicketsAndCanBeRetried() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        let added = try #require(store.vehicle(car.id))
        clock.advance(600)
        await portal.then("TEST123", .failure(PortalError.unavailable(status: 500)))
        #expect(await store.refresh(car.id) == .failed(PortalError.unavailable(status: 500).message))
        let failed = try #require(store.vehicle(car.id))
        #expect(failed.lastError == PortalError.unavailable(status: 500).message)
        #expect(failed.lastChecked == clock.now)
        #expect(failed.lastSuccess == added.lastSuccess)
        #expect(store.tickets(for: car.id).map(\.id) == ["A1"])
        clock.advance(119)
        #expect(await store.refresh(car.id) == .skipped)
        #expect(store.vehicle(car.id)?.lastError == failed.lastError)
        clock.advance(1)
        #expect(await store.refresh(car.id) == .checked(new: 0, updated: 0))
        #expect(store.vehicle(car.id)?.lastError == nil)
        #expect(store.vehicle(car.id)?.lastSuccess == clock.now)
    }

    @Test func mergesTicketsByNumberAndNeverDeletes() async throws {
        let store = makeStore()
        let car = try await addCar(store, tickets: [Support.ticket("A1"), Support.ticket("B2", balance: 4500, status: 96)])
        let firstSeen = try #require(store.ticket(TicketRef(vehicleID: car.id, number: "B2"))?.firstSeenAt)
        clock.advance(3600)
        await portal.then("TEST123", .success([
            Support.ticket("B2", balance: 0, status: 19),
            Support.ticket("C3", balance: 3500, status: 16, issuedAt: Support.utc("2025-01-02T10:00:00+00:00")),
            Support.ticket("C3", balance: 3500, status: 16, issuedAt: Support.utc("2025-01-02T10:00:00+00:00")),
        ]))
        #expect(await store.refresh(car.id) == .checked(new: 1, updated: 1))
        let tickets = store.tickets(for: car.id)
        #expect(tickets.map(\.id) == ["C3", "A1", "B2"] || tickets.map(\.id) == ["C3", "B2", "A1"])
        let b2 = try #require(store.ticket(TicketRef(vehicleID: car.id, number: "B2")))
        #expect(b2.isPaid)
        #expect(b2.firstSeenAt == firstSeen)
        #expect(b2.lastSeenAt == clock.now)
        let a1 = try #require(store.ticket(TicketRef(vehicleID: car.id, number: "A1")))
        #expect(a1.lastSeenAt == firstSeen)
        // Newest issue first.
        #expect(tickets.first?.id == "C3")
        #expect(store.summary(for: car.id).ticketCount == 3)
        #expect(store.summary(for: car.id).balanceCents == 3500)
    }

    @Test func refusesATicketAlreadySavedOnAnotherVehicle() async throws {
        let store = makeStore()
        try await addCar(store, plate: "CAR1", tickets: [Support.ticket("SHARED")])
        let second = try await addCar(store, plate: "CAR2", tickets: [Support.ticket("OWN")])
        clock.advance(3600)
        await portal.then("CAR2", .success([Support.ticket("OWN"), Support.ticket("SHARED")]))
        #expect(await store.refresh(second.id) == .failed(VehicleStoreError.ticketOnAnotherVehicle.message))
        #expect(store.tickets(for: second.id).map(\.id) == ["OWN"])
    }

    @Test func checksEveryVehicleInOneRunAndEndsTheSession() async throws {
        let store = makeStore()
        let one = try await addCar(store, plate: "CAR1", tickets: [Support.ticket("T1")])
        let two = try await addCar(store, plate: "CAR2", tickets: [Support.ticket("T2")])
        let sessionsAfterAdding = await portal.endedSessions
        #expect(sessionsAfterAdding == 2)
        clock.advance(3600)
        await portal.then("CAR2", .failure(PortalError.invalidAmount))
        let report = await store.refreshAll()
        #expect(report.outcomes[one.id] == .checked(new: 0, updated: 0))
        #expect(report.outcomes[two.id] == .failed(PortalError.invalidAmount.message))
        #expect(await portal.calls.suffix(2) == [.search("CAR1"), .search("CAR2")])
        #expect(await portal.endedSessions == sessionsAfterAdding + 1)
        #expect(store.checking.isEmpty)
        // Both the success and the failure must wait.
        clock.advance(10)
        let skipped = await store.refreshAll()
        #expect(skipped.outcomes.values.allSatisfy { $0 == .skipped })
        #expect(await portal.endedSessions == sessionsAfterAdding + 1)
        #expect(await portal.calls.count == 4)
        // A single-vehicle refresh shares its limit with Check Now in the garage.
        clock.advance(110)
        #expect(await store.refresh(one.id) == .checked(new: 0, updated: 0))
        #expect(store.nextGarageCheck == nil)
        let retry = await store.refreshAll()
        #expect(retry.outcomes[one.id] == .skipped)
        #expect(retry.outcomes[two.id] == .checked(new: 0, updated: 0))
        #expect(await portal.endedSessions == sessionsAfterAdding + 3)
        #expect(await portal.calls.count == 6)
    }

    @Test(arguments: [PortalError.unavailable(status: nil), .unavailable(status: 503), .offline, .noSessionToken])
    func stopsAskingOnceTheSiteIsDown(_ failure: PortalError) async throws {
        let store = makeStore()
        let one = try await addCar(store, plate: "CAR1", tickets: [Support.ticket("T1")])
        let two = try await addCar(store, plate: "CAR2", tickets: [Support.ticket("T2")])
        clock.advance(90)
        let three = try await addCar(store, plate: "CAR3", tickets: [Support.ticket("T3")])
        let callsBefore = await portal.calls.count
        let sessionsBefore = await portal.endedSessions
        clock.advance(40)
        await portal.then("CAR1", .failure(failure))
        let report = await store.refreshAll()
        // The first vehicle found the site down: the second records the same failure without
        // a request, and the third, checked 40 seconds ago, is still skipped.
        #expect(report.outcomes[one.id] == .failed(failure.message))
        #expect(report.outcomes[two.id] == .failed(failure.message))
        #expect(report.outcomes[three.id] == .skipped)
        #expect(await portal.calls.dropFirst(callsBefore) == [.search("CAR1")])
        #expect(await portal.endedSessions == sessionsBefore + 1)
        #expect(store.vehicle(two.id)?.lastError == failure.message)
        #expect(store.vehicle(two.id)?.lastChecked == clock.now)
        #expect(store.tickets(for: two.id).map(\.id) == ["T2"])
        #expect(store.checking.isEmpty)
        clock.advance(120)
        let retry = await store.refreshAll()
        #expect(retry.outcomes.values.allSatisfy { $0 == .checked(new: 0, updated: 0) })
        #expect(await portal.calls.dropFirst(callsBefore + 1) == [.search("CAR1"), .search("CAR2"), .search("CAR3")])
    }

    @Test func keepsGoingAfterOnePlatesBadAnswer() async throws {
        let store = makeStore()
        let one = try await addCar(store, plate: "CAR1", tickets: [Support.ticket("T1")])
        let two = try await addCar(store, plate: "CAR2", tickets: [Support.ticket("T2")])
        clock.advance(3600)
        await portal.then("CAR1", .failure(PortalError.differentPlate))
        let report = await store.refreshAll()
        #expect(report.outcomes[one.id] == .failed(PortalError.differentPlate.message))
        #expect(report.outcomes[two.id] == .checked(new: 0, updated: 0))
        #expect(await portal.calls.suffix(2) == [.search("CAR1"), .search("CAR2")])
    }

    @Test func checksStaleVehiclesAutomatically() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        clock.advance(VehicleStore.automaticRefreshInterval - 1)
        #expect(await store.refreshIfStale() == nil)
        clock.advance(1)
        let report = try #require(await store.refreshIfStale())
        #expect(report.outcomes[car.id] == .checked(new: 0, updated: 0))
        // A failed check counts as a check: not retried automatically for one hour.
        clock.advance(VehicleStore.automaticRefreshInterval)
        await portal.then("TEST123", .failure(PortalError.offline))
        #expect(try #require(await store.refreshIfStale()).outcomes[car.id] == .failed(PortalError.offline.message))
        clock.advance(60)
        #expect(await store.refreshIfStale() == nil)
    }

    @Test func refreshingAnUnknownVehicleFails() async {
        let store = makeStore()
        #expect(await store.refresh(UUID()) == .failed(VehicleStoreError.vehicleNotFound.message))
    }

    // MARK: One at a time

    @Test func asksThePortalOneThingAtATimeInOrder() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        clock.advance(3600)
        await portal.hold()
        async let check = store.refresh(car.id)
        await portal.waitForCalls(2)
        async let lookup = store.lookUp(plate: "NEW1")
        for _ in 0..<20 { await Task.yield() }
        // The lookup waits its turn behind the check the portal is still answering.
        #expect(await portal.calls.count == 2)
        #expect(store.isChecking(car.id))
        #expect(store.isBusy)
        await portal.release()
        #expect(await check == .checked(new: 0, updated: 0))
        _ = try await lookup
        #expect(await portal.mostAtOnce == 1)
        #expect(await portal.calls.suffix(2) == [.search("TEST123"), .lookUp("NEW1")])
        #expect(store.isBusy == false)
    }

    @Test func joinsACheckAlreadyQueued() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        clock.advance(3600)
        await portal.hold()
        async let first = store.refresh(car.id)
        await portal.waitForCalls(2)
        async let second = store.refresh(car.id)
        async let all = store.refreshAll()
        // Let the joining calls register before the portal answers.
        for _ in 0..<20 { await Task.yield() }
        await portal.release()
        let (a, b, c) = await (first, second, all)
        #expect(a == .checked(new: 0, updated: 0))
        #expect(b == a)
        #expect(c.outcomes[car.id] == a)
        #expect(await portal.calls.filter { $0 == .search("TEST123") }.count == 1)
    }

    @Test func dropsTheAnswerForAVehicleRemovedMeanwhile() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        clock.advance(3600)
        await portal.hold()
        await portal.then("TEST123", .success([Support.ticket("LATE")]))
        async let check = store.refresh(car.id)
        await portal.waitForCalls(2)
        store.remove(car.id)
        await portal.release()
        #expect(await check == .cancelled)
        #expect(store.vehicles.isEmpty)
        #expect(store.tickets(for: car.id).isEmpty)
        #expect(makeStore().vehicles.isEmpty)
    }

    @Test func cancellingAWaitingCheckLeavesTheVehicleAlone() async throws {
        let store = makeStore()
        let car = try await addCar(store)
        clock.advance(3600)
        await portal.hold()
        let blocker = Task { try await store.lookUp(plate: "NEW1") }
        await portal.waitForCalls(2)
        let check = Task { await store.refresh(car.id) }
        await Task.yield()
        check.cancel()
        await portal.release()
        _ = try await blocker.value
        #expect(await check.value == .cancelled)
        #expect(store.vehicle(car.id)?.lastError == nil)
        #expect(store.checking.isEmpty)
    }

    // MARK: Totals

    @Test func addsUpEveryVehicle() async throws {
        let raw = try VehicleFixtures.json("search_result_paid_unpaid_dismissed.json").testArray
        let tickets = try raw.map { raw throws(PortalError) in try PortalParser.normalize(raw, expectedPlate: "TEST123") }
        let store = makeStore()
        let car = try await addCar(store, tickets: tickets)
        let other = try await addCar(store, plate: "OTHER1", tickets: [Support.ticket("O1", fine: 1000, balance: 1000, status: 96)])
        let summary = store.summary(for: car.id)
        #expect(summary.balanceCents == 4500)
        #expect(summary.totalPaidCents == 4500)
        #expect(summary.chargesCents == 13500)
        #expect(store.totals == summary + store.summary(for: other.id))
        #expect(store.totals.balanceCents == 5500)
        #expect(store.totals.outstandingTicketCount == 2)
        #expect(store.lastSuccess == clock.now)
    }
}

/// The Add Vehicle form against the store.
@MainActor
@Suite struct VehicleDraftTests {
    typealias Support = VehicleTestSupport

    let portal = ScriptedPortal()
    let clock = TestClock()

    func makeStore() -> VehicleStore {
        let clock = clock
        return VehicleStore(fileURL: Support.temporaryFile(), portal: portal, now: { clock.now })
    }

    @Test func newVehicleStartsInNewYorkAndAcceptsAnOptionalName() async throws {
        let store = makeStore()
        let draft = VehicleDraft(plate: "CAR123")
        #expect(draft.state == .newYork)
        draft.state = PlateState(code: "PA")
        draft.nickname = "  Mustang  "
        await portal.then("CAR123", .success([Support.ticket("A1")]))
        await draft.runCheck(in: store)
        let saved = try draft.save(in: store)
        #expect(saved.displayName == "Mustang")
        #expect(saved.state?.code == "PA")
    }

    @Test func editingThePlateThrowsAwayTheCheck() async throws {
        let store = makeStore()
        await portal.always("EMPTY1", .success([]))
        let draft = VehicleDraft()
        draft.plateText = "empty1"
        #expect(draft.canCheck)
        await draft.runCheck(in: store)
        guard case .checked(let lookup) = draft.check else {
            Issue.record("Expected a check, got \(draft.check)")
            return
        }
        #expect(lookup.plate == "EMPTY1")
        #expect(!draft.canSave)
        draft.confirmedNoTickets = true
        #expect(draft.canSave)
        // The same plate typed differently keeps the check.
        draft.plateText = "EMPTY 1"
        #expect(draft.canSave)
        draft.plateText = "EMPTY2"
        #expect(draft.check == .notChecked)
        #expect(!draft.confirmedNoTickets)
        #expect(!draft.canSave)
    }

    @Test func ignoresAnAnswerForAPlateNoLongerTyped() async throws {
        let store = makeStore()
        await portal.hold()
        let draft = VehicleDraft()
        draft.plateText = "OLD1"
        let check = Task { await draft.runCheck(in: store) }
        await portal.waitForCalls(1)
        #expect(draft.check == .checking)
        draft.plateText = "NEW2"
        await portal.release()
        await check.value
        #expect(draft.check == .notChecked)
    }

    @Test func editingThePlateDropsALookupStillWaiting() async throws {
        let store = makeStore()
        await portal.hold()
        let blocker = Task { try await store.lookUp(plate: "BLOCK1") }
        await portal.waitForCalls(1)
        let draft = VehicleDraft(plate: "OLD1")
        draft.startCheck(in: store)
        for _ in 0..<20 { await Task.yield() }
        #expect(draft.check == .checking)
        draft.plateText = "NEW2"
        #expect(draft.check == .notChecked)
        await portal.release()
        _ = try await blocker.value
        // Queued after the abandoned lookup, so it has drained by the time this answers.
        _ = try await store.lookUp(plate: "LAST1")
        #expect(await portal.calls == [.lookUp("BLOCK1"), .lookUp("LAST1")])
        #expect(draft.check == .notChecked)
        #expect(store.isBusy == false)
    }

    @Test func closingTheFormDropsALookupStillWaiting() async throws {
        let store = makeStore()
        await portal.hold()
        let blocker = Task { try await store.lookUp(plate: "BLOCK1") }
        await portal.waitForCalls(1)
        let draft = VehicleDraft(plate: "OLD1")
        draft.startCheck(in: store)
        for _ in 0..<20 { await Task.yield() }
        #expect(VehiclePage.add(draft).holds(draft))
        #expect(VehiclePage.scan(draft).holds(draft))
        #expect(!VehiclePage.add(VehicleDraft()).holds(draft))
        #expect(!VehiclePage.list.holds(draft))
        draft.cancelCheck()
        #expect(draft.check == .notChecked)
        await portal.release()
        _ = try await blocker.value
        _ = try await store.lookUp(plate: "LAST1")
        #expect(await portal.calls == [.lookUp("BLOCK1"), .lookUp("LAST1")])
        #expect(draft.check == .notChecked)
    }

    @Test func startedChecksFinishOnTheirOwn() async throws {
        let store = makeStore()
        await portal.always("TEST123", .success([Support.ticket("A1", balance: 4500, status: 96)]))
        let draft = VehicleDraft(plate: "TEST123")
        draft.startCheck(in: store)
        await portal.waitForCalls(1)
        while draft.check == .checking { await Task.yield() }
        guard case .checked(let lookup) = draft.check else {
            Issue.record("Expected a check, got \(draft.check)")
            return
        }
        #expect(lookup.tickets.map(\.number) == ["A1"])
        #expect(draft.canSave)
    }

    @Test func announcesHowTheCheckWent() {
        let time = clock.now
        let found = PlateLookup(plate: "TEST123", tickets: [Support.ticket("A1", balance: 4500, status: 96), Support.ticket("A2")], checkedAt: time)
        #expect(AddVehiclePage.announcement(for: .checked(found)) == "2 tickets found for TEST123, $45 owed.")
        let none = PlateLookup(plate: "EMPTY1", tickets: [], checkedAt: time)
        #expect(AddVehiclePage.announcement(for: .checked(none)) == "No tickets found for EMPTY1. To save it, confirm you checked the plate text.")
        #expect(AddVehiclePage.announcement(for: .failed("You're offline.")) == "You're offline.")
        #expect(AddVehiclePage.announcement(for: .checking) == nil)
        #expect(AddVehiclePage.announcement(for: .notChecked) == nil)
    }

    @Test func reportsAFailedCheck() async {
        let store = makeStore()
        await portal.then("DOWN1", .failure(PortalError.offline))
        let draft = VehicleDraft(plate: "DOWN1")
        await draft.runCheck(in: store)
        #expect(draft.check == .failed(VehicleStoreError.portal(.offline).message))
        #expect(!draft.canSave)
    }

    @Test func signedInSaveMonitorsNamedAndUnnamedVehiclesAndRetriesWithoutAnotherLookup() async throws {
        for nickname in ["", "Mustang"] {
            let store = makeStore()
            await portal.always("TEST123", .success([]))
            let draft = VehicleDraft(plate: "test-123")
            draft.nickname = nickname
            draft.state = PlateState(code: "PA")
            draft.licenseType = "COM"
            #expect(draft.notificationsEnabled)
            draft.notificationsEnabled = false
            await draft.runCheck(in: store)
            do {
                _ = try await draft.saveAndMonitor(in: store) { _ in
                    Issue.record("Unconfirmed empty lookup reached enrollment")
                }
                Issue.record("Accepted an unconfirmed plate")
            } catch {
                #expect((error as? VehicleStoreError) == .noTicketsNotConfirmed)
            }
            draft.confirmedNoTickets = true
            do {
                _ = try await draft.saveAndMonitor(in: store) { _ in throw URLError(.timedOut) }
                Issue.record("Saved after enrollment failed")
            } catch {
                #expect((error as? URLError)?.code == .timedOut)
            }
            #expect(store.vehicles.isEmpty)
            #expect(!draft.saving)
            let saved = try await draft.saveAndMonitor(in: store) { request in
                #expect(request.plate == "TEST123")
                #expect(request.state == "PA")
                #expect(request.license_type == "COM")
                #expect(!request.notifications_enabled)
                #expect(request.confirmed)
            }
            #expect(saved.plate == "TEST123")
            #expect(store.vehicles.count == 1)
        }
    }

    @Test func unnamedVehicleUsesPlateForDisplay() async throws {
        let store = makeStore()
        await portal.always("TEST123", .success([Support.ticket("A1")]))
        let draft = VehicleDraft(plate: "test-123")
        await draft.runCheck(in: store)
        #expect(draft.canSave)
        let saved = try draft.save(in: store)
        #expect(saved.kind == .car)
        #expect(saved.displayName == "TEST123")
        #expect(saved.nickname == nil)
        #expect(saved.state == .newYork)
        #expect(store.tickets(for: saved.id).map(\.id) == ["A1"])
    }

    @Test func remembersThePlateCameFromTheScanner() {
        let draft = VehicleDraft()
        draft.fill(fromScan: "ABC1234")
        #expect(draft.filledFromScan)
        #expect(draft.normalizedPlate == "ABC1234")
        draft.plateText = "ABC1235"
        #expect(!draft.filledFromScan)
    }

    @Test func explainsAnInvalidPlate() {
        let draft = VehicleDraft()
        #expect(draft.plateProblem == nil)
        draft.plateText = "AB.C"
        #expect(draft.plateProblem == PlateText.problem)
        #expect(!draft.canCheck)
    }
}
