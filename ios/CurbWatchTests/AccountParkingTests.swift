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
        let stay = spot()
        let driver = Driver()
        let parking = ParkingStore(signedIn: { driver.id }, saveChange: { change in
            driver.requests.append(change.client_id)
            if driver.requests.count == 1 { throw URLError(.networkConnectionLost) }
            return change
        })
        parking.restore(nil, preferences: DriverPreferences(), owner: 42)
        parking.submit(stay)
        while parking.writing { await Task.yield() }
        #expect(parking.saveNotice != nil)
        #expect(parking.active == nil)
        #expect(parking.session == nil)
        parking.restore(nil, preferences: DriverPreferences(), owner: 42)
        while parking.writing { await Task.yield() }
        #expect(parking.saveNotice == nil)
        #expect(driver.requests == [stay.client_id, stay.client_id])
        #expect(parking.active?.client_id == stay.client_id)
    }

    @Test func switchingAccountsClearsTheRetry() async {
        let driver = Driver()
        let stay = spot()
        let parking = ParkingStore(signedIn: { driver.id }, saveChange: { change in
            driver.requests.append(change.client_id)
            throw URLError(.networkConnectionLost)
        })
        parking.restore(nil, preferences: DriverPreferences(), owner: 42)
        parking.submit(stay)
        while parking.writing { await Task.yield() }
        parking.restore(nil, preferences: DriverPreferences())
        driver.id = 7
        parking.restore(nil, preferences: DriverPreferences(), owner: 7)
        driver.id = 42
        parking.restore(nil, preferences: DriverPreferences(), owner: 42)
        #expect(!parking.writing)
        #expect(parking.session == nil)
        #expect(driver.requests == [stay.client_id])
    }

    @Test func interruptedChangeDoesNotOverwriteConfirmedPinOrWriteFiles() async throws {
        let owner = Int.random(in: 100000000...999999999)
        let directory = URL.applicationSupportDirectory.appending(path: "AccountParking/\(owner)")
        let account = AccountParking(owner: owner)
        let confirmed = spot()
        account.reconcile(confirmed)
        var change = confirmed
        change.hours += 1
        account.enqueue(change)
        do {
            try await account.flush(signedIn: { owner }) { _ in throw URLError(.notConnectedToInternet) }
            Issue.record("Expected an interrupted save")
        } catch is URLError {}
        #expect(account.current?.hours == confirmed.hours)
        #expect(AccountParking(owner: owner).pending == nil)
        try await account.flush(signedIn: { owner }) { $0 }
        #expect(account.current?.hours == change.hours)
        change.current = false
        change.left_at = "2027-01-15T09:00:00Z"
        account.enqueue(change)
        try await account.flush(signedIn: { owner }) { $0 }
        #expect(account.current == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func restartPreservesOldSpotUntilConfirmation() async throws {
        let account = AccountParking(owner: 42)
        let original = spot()
        account.reconcile(original)
        var restart = spot()
        restart.replaces = original.client_id
        account.enqueue(restart)
        #expect(account.current?.client_id == original.client_id)
        try await account.flush(signedIn: { 42 }) { item in
            #expect(item.replaces == original.client_id)
            var saved = item
            saved.replaces = nil
            return saved
        }
        #expect(account.current?.client_id == restart.client_id)
        #expect(account.current?.replaces == nil)
    }

    @Test func changeOfDriverDoesNotAcknowledgePendingRecords() async throws {
        let one = AccountParking(owner: 1)
        one.enqueue(spot())
        let driver = Driver()
        driver.id = 1
        do {
            try await one.flush(signedIn: { driver.id }) { stay in
                driver.id = 2
                return stay
            }
            Issue.record("Account switched during the request")
        } catch is CancellationError {}
        #expect(one.pending != nil)
        do {
            try await one.flush(signedIn: { driver.id }) { item in
                Issue.record("Must never send under another account")
                return item
            }
        } catch is CancellationError {}
    }

    @Test func conflictKeepsServerStayAndDoesNotRetryRejectedPin() async throws {
        let copies = AccountParking(owner: 42)
        let otherPhone = spot()
        copies.enqueue(spot())
        copies.reconcile(otherPhone)
        do {
            try await copies.flush(signedIn: { 42 }) { _ in throw MobileAPI.Failure(409, Data()) }
            Issue.record("Expected a conflict")
        } catch let error as MobileAPI.Failure {
            #expect(error.status == 409)
        }
        #expect(copies.pending == nil)
        #expect(copies.current?.client_id == otherPhone.client_id)
    }
}
