import Foundation
import Synchronization
import Testing
@testable import CurbWatch

// Shared helpers for the Vehicles tests. Nothing here touches the network: the portal tests
// answer every request from `PortalStub`, and the store tests use `ScriptedPortal`.

extension JSONValue {
    /// An integral JSON number (`19`, `19.0`) as an Int.
    var testInt: Int? {
        guard case .number(let literal) = self, let value = Double(literal), value.rounded() == value else { return nil }
        return Int(value)
    }

    var testString: String? {
        if case .string(let text) = self { text } else { nil }
    }

    var testArray: [JSONValue] {
        if case .array(let items) = self { items } else { [] }
    }
}

enum VehicleTestSupport {
    /// "2024-11-04T14:30:00+00:00", optionally with a fraction, read without the parser under
    /// test.
    static func utc(_ text: String) -> Date {
        var main = text
        var fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            let zone = text[dot...].firstIndex { $0 == "+" || $0 == "-" } ?? text.endIndex
            fraction = Double("0" + text[dot..<zone]) ?? 0
            main = String(text[..<dot] + text[zone...])
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: main) else { fatalError("Not an ISO time: \(text)") }
        return date.addingTimeInterval(fraction)
    }

    /// A table fixture's rows.
    static func rows(_ name: String) -> [JSONValue] {
        (try? VehicleFixtures.json(name))?.testArray ?? []
    }

    static func ticket(
        _ number: String, fine: Int = 2500, surcharge: Int = 0, fees: Int = 0, balance: Int = 0,
        status: Int? = PortalTicket.paidStatusID, issuedAt: Date? = utc("2024-11-04T14:30:00+00:00"),
        location: String = "WAVERLY AVE"
    ) -> PortalTicket {
        PortalTicket(
            number: number, issuedAt: issuedAt, violation: "Parking violation", locationName: location,
            locationID: "39", streetKey: PortalParser.streetKey(location), fineCents: fine,
            surchargeCents: surcharge, additionalFeesCents: fees, balanceCents: balance, statusID: status,
            status: status.map { PortalParser.statusLabels[$0] ?? "Status \($0)" } ?? "Unknown"
        )
    }

    /// A folder of its own under the temporary directory, for one store test.
    static func temporaryFile(_ name: String = "vehicles.json") -> URL {
        FileManager.default.temporaryDirectory
            .appending(components: "CurbWatchVehicleTests", UUID().uuidString, "Vehicles", name)
    }

    /// Distance in metres between two coordinates, flat-earth (fine at city scale).
    static func metres(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dy = (a.0 - b.0) * 111_195
        let dx = (a.1 - b.1) * 111_195 * cos(a.0 * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// A settable clock for the store.
@MainActor
final class TestClock {
    var now: Date

    init(_ now: Date = VehicleTestSupport.utc("2026-12-10T15:00:00+00:00")) {
        self.now = now
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

/// Records the waits the portal asks for instead of sleeping.
final class SleepRecorder: Sendable {
    private let waits = Mutex<[Duration]>([])

    var recorded: [Duration] { waits.withLock { $0 } }

    func record(_ duration: Duration) {
        waits.withLock { $0.append(duration) }
    }
}

/// A fake portal for the store and form tests: answers from a script, can hold a call open
/// until released, and records what it was asked.
actor ScriptedPortal: TicketSearching {
    enum Call: Equatable, Sendable {
        case search(String)
    }

    private var answers: [String: [Result<[PortalTicket], any Error>]] = [:]
    private var standing: [String: Result<[PortalTicket], any Error>] = [:]
    private(set) var calls: [Call] = []
    private(set) var endedSessions = 0
    private(set) var mostAtOnce = 0
    private var running = 0
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    /// Every call for `plate` answers this, after any queued `then` answers.
    func always(_ plate: String, _ result: Result<[PortalTicket], any Error>) {
        standing[plate] = result
    }

    /// The next call for `plate` answers this.
    func then(_ plate: String, _ result: Result<[PortalTicket], any Error>) {
        answers[plate, default: []].append(result)
    }

    /// Calls wait in the portal until `release()`.
    func hold() {
        holding = true
    }

    func release() {
        holding = false
        let waiting = held
        held.removeAll()
        for call in waiting { call.resume() }
    }

    /// Waits until `count` calls have arrived.
    func waitForCalls(_ count: Int) async {
        while calls.count < count {
            await withCheckedContinuation { arrivals.append($0) }
        }
    }

    let clock: TestClock?

    init(clock: TestClock? = nil) { self.clock = clock }

    func history(for vehicle: Vehicle) async throws -> MonitoredHistory? {
        let tickets = try await answer(.search(vehicle.plate), plate: vehicle.plate)
        let checked = await clock?.now
        return MonitoredHistory(tickets: tickets, lastSuccess: checked ?? .now)
    }

    func endSession() {
        endedSessions += 1
    }

    private func answer(_ call: Call, plate: String) async throws -> [PortalTicket] {
        calls.append(call)
        let waiting = arrivals
        arrivals.removeAll()
        for arrival in waiting { arrival.resume() }
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        defer { running -= 1 }
        if holding {
            await withCheckedContinuation { held.append($0) }
        }
        let result: Result<[PortalTicket], any Error>
        if var queued = answers[plate], !queued.isEmpty {
            result = queued.removeFirst()
            answers[plate] = queued
        } else {
            result = standing[plate] ?? .success([])
        }
        return try result.get()
    }
}

// MARK: - HTTP stub

/// Answers every request of a session configured with it (`protocolClasses = [PortalStub.self]`
/// and nothing else), so no request can reach a network. Used by the `.serialized` portal suite.
final class PortalStub: URLProtocol {
    struct Seen: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        var path: String { url.path(percentEncoded: false) }
        var query: String { url.query(percentEncoded: false) ?? "" }
        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Fail with this instead of answering.
        var failure: URLError.Code?

        static func text(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: Data(text.utf8))
        }

        static func failing(_ code: URLError.Code) -> Reply {
            Reply(failure: code)
        }
    }

    typealias Handler = @Sendable (Seen) -> Reply

    private struct State {
        var handler: Handler?
        var seen: [Seen] = []
    }

    private static let state = Mutex(State())

    static func install(_ handler: @escaping Handler) {
        state.withLock { $0 = State(handler: handler) }
    }

    static var seen: [Seen] { state.withLock { $0.seen } }

    /// A session configuration whose only protocol is this stub.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PortalStub.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let seen = Seen(
            method: request.httpMethod ?? "GET", url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request)
        )
        let reply = Self.state.withLock { state -> Reply in
            state.seen.append(seen)
            return state.handler?(seen) ?? Reply(status: 404)
        }
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let response = HTTPURLResponse(url: seen.url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
