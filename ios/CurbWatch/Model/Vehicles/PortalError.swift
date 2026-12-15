import Foundation

// MARK: - Portal errors

/// Why a ticket search failed, with the message people see. Backend counterparts are in the
/// comments; the backend's "(ExceptionClass)" detail isn't shown on the phone.
enum PortalError: Error, Equatable, Sendable, LocalizedError {
    /// No AW9_CSRF cookie after GET /tickets/. Not retried.
    /// Backend: "The ticket portal did not provide a session token".
    case noSessionToken
    /// HTTP failure after the retries (`status`), or a network failure or timeout (nil).
    /// Backend: "Ticket portal unavailable (…). Try again shortly."
    case unavailable(status: Int?)
    /// The last attempt failed because the phone has no connection
    /// (URLError .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff).
    case offline
    /// HTML or other non-JSON text that isn't a redirect or the no-tickets script.
    /// Backend: "The ticket portal returned a page instead of ticket data".
    case pageInsteadOfData
    /// JSON that isn't an object. Backend: "The ticket portal returned an unexpected response".
    case unexpectedResponse
    /// An object with no `tickets` list and no followable redirect, including error JSON that
    /// says "No tickets found" (that is not an empty result).
    /// Backend: "The ticket portal returned an unrecognized search response".
    case unrecognizedSearchResponse
    /// Backend: "The portal returned an invalid monetary amount".
    case invalidAmount
    /// Backend: "The portal returned an invalid issue date".
    case invalidIssueDate
    /// Backend: "A ticket response is missing its ticket number".
    case missingTicketNumber
    /// Backend: "The portal returned a ticket for a different license plate".
    case differentPlate
    /// New-plate lookups only: a ticket with no plate number.
    /// Backend: "The ticket response did not identify a license plate. Try again later."
    case missingPlate
    /// A ticket whose fields have the wrong JSON types (a string `location`, an object
    /// `surcharges`, …). Backend collector: "Unable to process ticket data. Try again shortly."
    case invalidTicketData

    var errorDescription: String? { message }

    var message: String {
        switch self {
        case .noSessionToken: String(localized: "Syracuse's ticket site didn't start a session. Try again shortly.")
        case .unavailable(status: 429): String(localized: "Ticket checks are temporarily limited. Please try again later.")
        case .unavailable: String(localized: "Ticket checks are unavailable right now. Try again shortly.")
        case .offline: String(localized: "You're offline. Connect to the internet to check tickets.")
        case .pageInsteadOfData: String(localized: "Syracuse's ticket site sent a page instead of ticket data. Try again later.")
        case .unexpectedResponse: String(localized: "Syracuse's ticket site sent an unexpected response. Try again later.")
        case .unrecognizedSearchResponse: String(localized: "Syracuse's ticket site sent a search result CurbWatch doesn't recognize. Try again later.")
        case .invalidAmount: String(localized: "Syracuse's ticket site sent an amount CurbWatch couldn't read.")
        case .invalidIssueDate: String(localized: "Syracuse's ticket site sent an issue date CurbWatch couldn't read.")
        case .missingTicketNumber: String(localized: "A ticket from Syracuse's site is missing its ticket number.")
        case .differentPlate: String(localized: "Syracuse's ticket site returned a ticket for a different license plate.")
        case .missingPlate: String(localized: "The ticket response didn't identify a license plate. Try again later.")
        case .invalidTicketData: String(localized: "Unable to process ticket data. Try again shortly.")
        }
    }
}
