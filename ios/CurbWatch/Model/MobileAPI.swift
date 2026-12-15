import Foundation

/// Keep credentials and coordinates on the configured HTTPS origin, even on redirects.
private final class MobileRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

struct MobileAPI: Sendable {
    static let base = URL(string: "https://api.curbwatch.io/api/v1/")!
    static let privacyURL = URL(string: "/privacy/", relativeTo: base)!.absoluteURL
    static let termsURL = URL(string: "/terms/", relativeTo: base)!.absoluteURL
    static let shared = MobileAPI()
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration, delegate: MobileRedirectPolicy(), delegateQueue: nil)
    }

    struct Failure: LocalizedError {
        let status: Int
        let errorDescription: String?
        let eventIndex: Int?
        let retryAfter: TimeInterval?
        init(_ status: Int, _ data: Data, retryAfter: TimeInterval? = nil) {
            self.retryAfter = retryAfter
            struct Rejection: Decodable { let index: Int? }
            eventIndex = (try? JSONDecoder().decode(Rejection.self, from: data))?.index
            self.status = status
            if status == 409 || status == 429,
               let fields = try? JSONDecoder().decode([String: String].self, from: data),
               let code = fields["code"], ["garage_capacity", "plate_capacity", "plate_add_limit"].contains(code),
               let detail = fields["detail"] {
                errorDescription = detail
            } else if status == 400, let fields = try? JSONDecoder().decode([String: [String]].self, from: data),
               let message = fields.values.compactMap({ $0.first }).first {
                errorDescription = message
            } else if status == 400 || status == 401 {
                errorDescription = (try? JSONDecoder().decode([String: String].self, from: data))?["detail"]
                    ?? "Check your information and try again."
            } else if status == 429 {
                errorDescription = "Too many attempts. Please wait a minute and try again."
            } else {
                errorDescription = "CurbWatch is unavailable right now. Please try again later."
            }
        }
    }

    @discardableResult
    func send(_ path: String, method: String = "POST", token: String? = nil, body: Data? = nil,
              query: [URLQueryItem] = []) async throws -> Data {
        var url = Self.base.appendingPathComponent(path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await Monitoring.send(request, using: session)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure(http.statusCode, data, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        }
        return data
    }

    /// Public, immutable map data. No credentials or GPS coordinates.
    func mapTile(_ digest: String) async throws -> Data {
        let url = URL(string: "/maps/v1/\(digest).cwmap", relativeTo: Self.base)!.absoluteURL
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 9 * 1024 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    struct Radius: Encodable {
        let latitude: Double
        let longitude: Double
        let radius_m = 1000

        init(_ lat: Double, _ lon: Double) {
            latitude = (lat * 1000).rounded() / 1000
            longitude = (lon * 1000).rounded() / 1000
        }
    }

    struct Area: Decodable, Sendable {
        let code: String?
        let snapshot: RiskSnapshot?
        let truncated: Bool

        func map() throws -> CityRiskMap? {
            guard let snapshot else {
                guard code == nil else { throw CityRiskMap.LoadError.invalid }
                return nil
            }
            let hourly = snapshot.version == 1 && (1...52).contains(snapshot.weeks)
            let daily = snapshot.version == 2 && snapshot.weeks == 0
            let annual = snapshot.version == 3 && snapshot.weeks == 0
            let streets = snapshot.version == 4 && snapshot.weeks == 0
            guard code != nil, hourly || daily || annual || streets
            else { throw CityRiskMap.LoadError.invalid }
            let map = try CityRiskMap(snapshot: snapshot)
            guard (1...250).contains(map.blocks.count), map.blocks.allSatisfy({ $0.key != nil })
            else { throw CityRiskMap.LoadError.invalid }
            return map
        }
    }

    func nearby(_ point: Radius) async throws -> (CityRiskMap?, String?, Bool) {
        let data = try await send("streets/nearby/", body: JSONEncoder().encode(point))
        let area = try JSONDecoder().decode(Area.self, from: data)
        return (try area.map(), area.code, area.truncated)
    }
}

/// Never include a saved plate or VIN in an external URL.
enum DCTicketServices {
    static let code = "us-dc-washington"
    static let lookup = URL(string: "https://prodpci.etimspayments.com/pbw/include/dc_parking/input.jsp?ticketType=P")!
    static let alerts = URL(string: "https://dmv.dc.gov/service/registration-ticket-alert-service-tas")!
}
