#if DEBUG
import Foundation
import Testing
@testable import CurbWatch

/// The `-CWVehiclesDemo` sample data (debug builds only) parses through `PortalParser` like a
/// real answer and covers each kind of place: a whole street, a corner and a block.
@Suite struct VehiclesDemoTests {
    @Test func sampleTicketsParse() {
        let car = VehiclesDemo.tickets(for: VehiclesDemo.carPlate)
        #expect(car.map(\.number) == ["D1001", "D1002", "D1003"])
        #expect(VehicleSummary(car).balanceCents == 4500)
        #expect(VehicleSummary(car).totalPaidCents == 5000)
        #expect(VehiclesDemo.tickets(for: VehiclesDemo.platePlate).map(\.number) == ["S2001"])
        #expect(VehiclesDemo.tickets(for: "OTHER1").isEmpty)
    }

    @Test func sampleTicketsArePlaced() throws {
        let city = try CityRiskMap.loadBundled()
        let locator = TicketLocator(city: city)
        let places = VehiclesDemo.tickets(for: VehiclesDemo.carPlate).map { locator.place(for: $0.locationName) }
        guard places.count == 3 else {
            Issue.record("expected three sample tickets")
            return
        }
        if case .street = places[0] {} else { Issue.record("WAVERLY AVE should be a street, got \(places[0])") }
        if case .corner = places[1] {} else { Issue.record("S SALINA ST & E FAYETTE ST should be a corner, got \(places[1])") }
        if case .block = places[2] {} else { Issue.record("200 BLK OF S SALINA ST should be a block, got \(places[2])") }
    }
}
#endif
