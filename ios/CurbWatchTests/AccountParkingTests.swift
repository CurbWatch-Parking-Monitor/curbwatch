import Foundation
import Testing
@testable import CurbWatch

@MainActor
@Suite struct AccountParkingTests {
    @MainActor private final class Driver {
        var id = 42
        var requests: [UUID] = []
    }

    private func spot() -> AccountStay {
        let session = ParkingSession(blockID: 37, start: Date(timeIntervalSince1970: 1_800_000_000),
                                     hours: 2, latitude: 43, longitude: -76, source: .gps)
        return AccountStay(session, city: "us-ny-syracuse", street: "Main")
    }

    @Test func accountSaveIsAutomaticAndRetriesOnRestore() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stay = spot()
        let driver = Driver()
        let parking = ParkingStore(accountRoot: root, signedIn: { driver.id }, saveChange: { change in
            driver.requests.append(change.client_id)
            if driver.requests.count == 1 { throw URLError(.networkConnectionLost) }
            return change
        })
        parking.restore(nil, preferences: DriverPreferences(), owner: 42)
        parking.submit(stay)
        while parking.writing { await Task.yield() }
        #expect(parking.saveNotice != nil)
        #expect(parking.active?.client_id == stay.client_id)
        driver.id = 7
        parking.submit(spot())
        #expect(!parking.writing)
        parking.restore(nil, preferences: DriverPreferences(), owner: 7)
        #expect(parking.session == nil)
        driver.id = 42
        parking.restore(nil, preferences: DriverPreferences(), owner: 42)
        while parking.writing { await Task.yield() }
        #expect(parking.saveNotice == nil)
        #expect(driver.requests == [stay.client_id, stay.client_id])
        let copies = try AccountParking(owner: 42, root: root)
        #expect(!copies.hasPending)
        #expect(copies.current?.client_id == stay.client_id)
    }

    @Test func unavailablePhoneStorageStillSendsTheAccountSave() async throws {
        let blocked = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let driver = Driver()
        let stay = spot()
        let parking = ParkingStore(accountRoot: blocked, signedIn: { driver.id }, saveChange: { change in
            driver.requests.append(change.client_id)
            return change
        })
        parking.restore(nil, preferences: DriverPreferences(), owner: driver.id)
        parking.submit(stay)
        while parking.writing { await Task.yield() }
        #expect(driver.requests == [stay.client_id])
        #expect(parking.active?.client_id == stay.client_id)
        #expect(parking.saveNotice?.contains("iPhone copy") == true)
    }

    @Test func interruptedSaveRetriesInOrderAndRetainsPhoneHistory() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try AccountParking(owner: 42, root: root)
        var change = spot()
        try first.enqueue(change)
        do {
            try await first.flush(signedIn: { 42 }) { _ in throw URLError(.notConnectedToInternet) }
            Issue.record("Expected an interrupted save")
        } catch is URLError {}
        let reopened = try AccountParking(owner: 42, root: root)
        #expect(reopened.hasPending)
        #expect(reopened.current?.client_id == change.client_id)
        change.hours += 1
        try reopened.enqueue(change)
        change.current = false
        change.left_at = "2027-01-15T09:00:00Z"
        try reopened.enqueue(change)
        #expect(reopened.current == nil)
        var requests: [AccountStay] = []
        try await reopened.flush(signedIn: { 42 }) { item in
            requests.append(item)
            return item
        }
        #expect(requests.map(\.hours) == [2, 3, 3])
        #expect(requests.allSatisfy { $0.client_id == change.client_id })
        #expect(requests.last?.left_at == change.left_at)
        let saved = try AccountParking(owner: 42, root: root)
        #expect(!saved.hasPending && saved.current == nil)
        let file = root.appending(path: "AccountParking/42/\(change.client_id.uuidString).json")
        let archived = try JSONDecoder().decode(AccountStay.self, from: Data(contentsOf: file))
        #expect(archived.left_at == change.left_at && archived.hours == 3)
    }

    @Test func restartPreservesOldSpotAndDoesNotReportDeparture() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let copies = try AccountParking(owner: 42, root: root)
        let original = spot()
        try copies.reconcile(original)
        var restart = spot()
        restart.replaces = original.client_id
        try copies.enqueue(restart)
        try await copies.flush(signedIn: { 42 }) { item in
            #expect(item.replaces == original.client_id)
            var saved = item
            saved.replaces = nil
            return saved
        }
        let reopened = try AccountParking(owner: 42, root: root)
        #expect(reopened.current?.client_id == restart.client_id)
        #expect(reopened.current?.replaces == nil)
        let file = root.appending(path: "AccountParking/42/\(original.client_id.uuidString).json")
        let archived = try JSONDecoder().decode(AccountStay.self, from: Data(contentsOf: file))
        #expect(!archived.current && archived.left_at == nil)
    }

    @Test func changeOfDriverDoesNotTransferOrAcknowledgePendingRecords() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let one = try AccountParking(owner: 1, root: root)
        let two = try AccountParking(owner: 2, root: root)
        try one.enqueue(spot())
        #expect(!two.hasPending && two.current == nil)
        var driver = 1
        do {
            try await one.flush(signedIn: { driver }) { stay in
                driver = 2
                return stay
            }
            Issue.record("Account switched during the request")
        } catch is CancellationError {}
        #expect(one.hasPending)
        do {
            try await one.flush(signedIn: { driver }) { item in
                Issue.record("Must never send under another account")
                return item
            }
        } catch is CancellationError {}
        try two.enqueue(spot())
        try AccountParking.erase(owner: 2, root: root)
        #expect(try AccountParking(owner: 1, root: root).hasPending)
        #expect(try AccountParking(owner: 2, root: root).current == nil)
    }

    @Test func conflictKeepsServerStayAndDoesNotRetryRejectedPin() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let copies = try AccountParking(owner: 42, root: root)
        let otherPhone = spot()
        try copies.enqueue(spot())
        try copies.reconcile(otherPhone)
        do {
            try await copies.flush(signedIn: { 42 }) { _ in throw MobileAPI.Failure(409, Data()) }
            Issue.record("Expected a conflict")
        } catch let error as MobileAPI.Failure {
            #expect(error.status == 409)
        }
        #expect(!copies.hasPending)
        #expect(copies.current?.client_id == otherPhone.client_id)
    }
}
