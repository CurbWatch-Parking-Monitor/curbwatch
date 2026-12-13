import Foundation

// MARK: - Navigation

/// The Vehicles section's own page stack (kept in `PanelModel.vehiclePage`), so the section
/// keeps its place while you visit Risk or Parked, as Risk keeps an open street.
enum VehiclePage: Hashable {
    /// The section's first page: totals and every vehicle. Lays out to the risk page's
    /// heights; dragging it resizes the panel.
    case list
    /// One vehicle: its plate card, what's owed and paid, its tickets.
    case vehicle(Vehicle.ID)
    /// One ticket, with Show on Map.
    case ticket(TicketRef)
    /// The Add Vehicle form.
    case add(VehicleDraft)
    /// The plate scanner, filling the form's plate.
    case scan(VehicleDraft)

    /// Drives the slide direction, like `PanelModel.Page.depth`.
    var depth: Int {
        switch self {
        case .list: 0
        case .vehicle, .add: 1
        case .ticket, .scan: 2
        }
    }

    /// Whether this is the Add form or the scanner working on `draft`: while it is, the
    /// form is still open, even with another section showing.
    func holds(_ draft: VehicleDraft) -> Bool {
        switch self {
        case .add(let held), .scan(let held): held === draft
        case .list, .vehicle, .ticket: false
        }
    }

    /// Where Back and the back swipe go.
    var parent: VehiclePage? {
        switch self {
        case .list: nil
        case .vehicle, .add: .list
        case .ticket(let ref): .vehicle(ref.vehicleID)
        case .scan(let draft): .add(draft)
        }
    }
}
