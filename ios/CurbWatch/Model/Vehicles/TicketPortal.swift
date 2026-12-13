import Foundation

// MARK: - Portal client

/// What the store needs from the portal. `TicketPortal` is the real one; tests pass a fake.
protocol TicketSearching: Sendable {
    /// A re-check of a saved plate: a ticket that names no plate is accepted; one that names
    /// another plate fails the whole search with `.differentPlate`.
    func search(plate: String) async throws -> [PortalTicket]
    /// A new plate, before saving: like `search`, but every ticket must name the plate
    /// (`.missingPlate` otherwise).
    func lookUp(plate: String) async throws -> [PortalTicket]
    /// Forgets the session token and every cookie.
    func endSession() async
}

/// Read-only client for https://mvb.syr.gov, the port of `SyracusePortal.search`.
///
/// One search: GET /tickets/ for the AW9_CSRF cookie when no token is held; POST the
/// multipart search with `X-CSRF-Token` (decoded), `X-Requested-With: XMLHttpRequest`,
/// `Origin` and `Referer`, cookies sent back as set; and, after a `redirect(...)` answer, one
/// GET of the ticket's detail with the same headers. Nothing else is ever requested.
///
/// Up to `attempts` tries, the whole sequence each time: 401/403/419 on the POST drops the
/// token and sleeps 1 s; 5xx, 429 and network errors sleep 1 s, then 2 s (2^n); any other
/// 4xx and every parse error fail at once. Searches are spaced at least `spacing` apart
/// (1.1 s, the backend's collector delay). Throws `PortalError` or `CancellationError`.
/// Calls are also run one at a time here, in the order they arrive, whatever the caller does.
///
/// Only `baseURL`'s host is ever contacted: the detail URL is always built from `baseURL`
/// and the ticket id (never from a host in the answer). URLSession's own redirect following
/// is switched off (a task delegate refuses every redirect); the portal follows an HTTP
/// redirect itself only when it stays on `baseURL`'s scheme, host and port and goes to the
/// ticket pages or one of the two read-only API commands, sending its cookies along.
/// Anything else (another host, a payment page) is not followed and the request fails as
/// `.unavailable(status: <the 3xx>)`.
///
/// Its own `URLSession` per portal session, on an ephemeral configuration with no URL cache,
/// no credential store and URLSession's cookie storage turned off: cookies live only in
/// this actor's own in-memory cookie store (`PortalCookieJar`), so they can't reach any
/// shared storage, and `endSession()` forgets them with the token and the session.
actor TicketPortal: TicketSearching {
    struct Configuration: Sendable {
        var baseURL = URL(string: "https://mvb.syr.gov")!
        /// Honest and anonymous: no device, account or person in it.
        var userAgent = "CurbWatch-iOS/1.0 (personal ticket lookup)"
        /// Each request's idle timeout, and the most one request may take in all.
        var requestTimeout: TimeInterval = 20
        var resourceTimeout: TimeInterval = 20
        var attempts = 3
        var spacing: Duration = .milliseconds(1100)
        /// Ephemeral: no disk cache. Tests set `protocolClasses`.
        var sessionConfiguration: @Sendable () -> URLSessionConfiguration = { .ephemeral }
        /// Backoff and spacing waits; tests record them instead of sleeping.
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

        static let standard = Configuration()
    }

    /// The only API commands ever sent (never a payment one).
    static let allowedCommands: Set<String> = ["search_tickets", "get_ticket_detail"]
    static let maximumRedirects = 5

    let configuration: Configuration

    private var session: URLSession?
    private var token: String?
    private var cookies = PortalCookieJar()
    private var lastSearchEnded: ContinuousClock.Instant?
    private var isSearching = false
    private var waitingSearches: [CheckedContinuation<Void, Never>] = []

    init(configuration: Configuration = .standard) {
        self.configuration = configuration
    }

    deinit {
        // A URLSession keeps its delegate until it is invalidated.
        session?.finishTasksAndInvalidate()
    }

    func search(plate: String) async throws -> [PortalTicket] {
        let raw = try await rawTickets(plate: plate)
        var tickets: [PortalTicket] = []
        for ticket in raw {
            tickets.append(try PortalParser.normalize(ticket, expectedPlate: plate))
        }
        return tickets
    }

    func lookUp(plate: String) async throws -> [PortalTicket] {
        let raw = try await rawTickets(plate: plate)
        // As `preview_plate`: every ticket must name a plate before any is normalized.
        for ticket in raw {
            guard case .object = ticket else { throw PortalError.invalidTicketData }
            if PortalParser.ticketPlate(ticket).isEmpty { throw PortalError.missingPlate }
        }
        var tickets: [PortalTicket] = []
        for ticket in raw {
            tickets.append(try PortalParser.normalize(ticket, expectedPlate: plate))
        }
        return tickets
    }

    func endSession() {
        token = nil
        cookies.removeAll()
        session?.finishTasksAndInvalidate()
        session = nil
    }

    // MARK: The search sequence

    private enum AttemptFailure: Error {
        /// A response that isn't 2xx.
        case status(Int)
        /// No response: a network failure or timeout.
        case network(offline: Bool)
    }

    private struct Reply {
        let status: Int
        let body: Data
    }

    /// One search, start to finish, as `SyracusePortal.search`.
    private func rawTickets(plate: String) async throws -> [JSONValue] {
        await waitForTurn()
        defer { finishTurn() }
        try Task.checkCancellation()
        try await keepSpacing()
        defer { lastSearchEnded = .now }

        let attempts = max(1, configuration.attempts)
        for attempt in 0..<attempts {
            let isLast = attempt == attempts - 1
            do {
                if token == nil { try await openSession() }
                let headers = ajaxHeaders()
                let search = try await send(searchRequest(plate: plate, headers: headers))
                if [401, 403, 419].contains(search.status), !isLast {
                    // The session expired or was refused: start a new one.
                    token = nil
                    try await configuration.sleep(.seconds(1))
                    continue
                }
                try requireSuccess(search)
                switch try PortalParser.searchAnswer(from: search.body) {
                case .tickets(let tickets):
                    return tickets
                case .detail(let ticketID):
                    let detail = try await send(detailRequest(ticketID: ticketID, headers: headers))
                    try requireSuccess(detail)
                    return [try PortalParser.detailTicket(from: detail.body)]
                }
            } catch let failure as AttemptFailure {
                switch failure {
                case .status(let code):
                    guard !isLast, code >= 500 || code == 429 else { throw PortalError.unavailable(status: code) }
                case .network(let offline):
                    guard !isLast else { throw offline ? PortalError.offline : PortalError.unavailable(status: nil) }
                }
                try await configuration.sleep(.seconds(1 << attempt))
            }
        }
        throw PortalError.unavailable(status: nil)
    }

    /// GET /tickets/ and keep the AW9_CSRF token it sets.
    private func openSession() async throws {
        let reply = try await send(makeRequest(path: "/tickets/", method: "GET"))
        try requireSuccess(reply)
        guard let token = PortalParser.sessionToken(from: cookies.all) else { throw PortalError.noSessionToken }
        self.token = token
    }

    private func requireSuccess(_ reply: Reply) throws {
        guard (200..<300).contains(reply.status) else { throw AttemptFailure.status(reply.status) }
    }

    /// Searches at least `spacing` apart, measured from the end of the last one.
    private func keepSpacing() async throws {
        guard let lastSearchEnded else { return }
        let wait = configuration.spacing - lastSearchEnded.duration(to: .now)
        if wait > .zero { try await configuration.sleep(wait) }
    }

    /// One search at a time, first come first served.
    private func waitForTurn() async {
        guard isSearching else {
            isSearching = true
            return
        }
        await withCheckedContinuation { waitingSearches.append($0) }
    }

    private func finishTurn() {
        if waitingSearches.isEmpty {
            isSearching = false
        } else {
            waitingSearches.removeFirst().resume()
        }
    }

    // MARK: Requests

    /// `baseURL` without a trailing slash, as the backend's `base_url.rstrip("/")`.
    private var origin: String {
        var text = configuration.baseURL.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private func ajaxHeaders() -> [String: String] {
        [
            "X-CSRF-Token": token ?? "",
            "X-Requested-With": "XMLHttpRequest",
            "Origin": origin,
            "Referer": origin + "/tickets/",
        ]
    }

    private func makeRequest(path: String, method: String, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: URL(string: origin + path)!)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = configuration.requestTimeout
        request.httpShouldHandleCookies = false
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func searchRequest(plate: String, headers: [String: String]) -> URLRequest {
        // 32 hex characters, as httpx's `os.urandom(16).hex()`.
        let boundary = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        var request = makeRequest(path: "/api/tickets/index.php?cmd=search_tickets", method: "POST", headers: headers)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = PortalParser.searchBody(plate: plate, boundary: boundary)
        return request
    }

    private func detailRequest(ticketID: String, headers: [String: String]) -> URLRequest {
        // The id is digits only (the parser's `ticketid=([0-9]+)`), and the URL is always ours.
        makeRequest(path: "/api/tickets/index.php?cmd=get_ticket_detail&ticketid=\(ticketID)", method: "GET", headers: headers)
    }

    // MARK: Sending

    private func urlSession() -> URLSession {
        if let session { return session }
        let settings = configuration.sessionConfiguration()
        settings.urlCache = nil
        settings.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        settings.urlCredentialStorage = nil
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.httpCookieAcceptPolicy = .never
        settings.timeoutIntervalForRequest = configuration.requestTimeout
        settings.timeoutIntervalForResource = configuration.resourceTimeout
        settings.waitsForConnectivity = false
        let made = URLSession(configuration: settings, delegate: RedirectRefusal(), delegateQueue: nil)
        session = made
        return made
    }

    /// Sends one request with this session's cookies, keeps the cookies the answer sets, and
    /// follows allowed same-site redirects (each with the cookies set so far).
    private func send(_ first: URLRequest) async throws -> Reply {
        var request = first
        var redirects = 0
        while true {
            guard let url = request.url, Self.isAllowed(url, base: configuration.baseURL) else {
                // Every URL is built from baseURL, so this can't happen; never send it anyway.
                throw AttemptFailure.status(0)
            }
            request.setValue(cookies.header(for: url, at: .now), forHTTPHeaderField: "Cookie")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await urlSession().data(for: request)
            } catch {
                throw Self.failure(for: error)
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw AttemptFailure.network(offline: false) }
            cookies.store(from: http, for: url, at: .now)
            if (300..<400).contains(http.statusCode), http.statusCode != 304, redirects < Self.maximumRedirects,
               let location = http.value(forHTTPHeaderField: "Location"),
               let next = URL(string: location, relativeTo: url)?.absoluteURL,
               Self.isAllowed(next, base: configuration.baseURL) {
                redirects += 1
                request = Self.redirect(request, to: next, status: http.statusCode)
                continue
            }
            return Reply(status: http.statusCode, body: data)
        }
    }

    private static func failure(for error: any Error) -> any Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        guard let urlError = error as? URLError else { return AttemptFailure.network(offline: false) }
        switch urlError.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return AttemptFailure.network(offline: true)
        default: return AttemptFailure.network(offline: false)
        }
    }

    /// The request a redirect leads to: GET for 301, 302 and 303 (as browsers and httpx do
    /// for a POST), the same method and body for 307 and 308.
    private static func redirect(_ request: URLRequest, to url: URL, status: Int) -> URLRequest {
        var next = request
        next.url = url
        if ![307, 308].contains(status), request.httpMethod != "GET" {
            next.httpMethod = "GET"
            next.httpBody = nil
            next.setValue(nil, forHTTPHeaderField: "Content-Type")
        }
        return next
    }

    /// Whether the portal may request `url`: `base`'s scheme, host and port, no credentials,
    /// and only the ticket pages (`/tickets/…`, no command) or the API with one of
    /// `allowedCommands`. Nothing that mentions payment, whatever the path.
    static func isAllowed(_ url: URL, base: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil) }
        guard let scheme = url.scheme?.lowercased(), scheme == base.scheme?.lowercased(),
              let host = url.host(percentEncoded: false)?.lowercased(), host == base.host(percentEncoded: false)?.lowercased(),
              port(url) == port(base), url.user == nil, url.password == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return false }
        let path = url.path(percentEncoded: false)
        let query = components.queryItems ?? []
        let target = (path + "?" + (components.percentEncodedQuery ?? "")).removingPercentEncoding ?? path
        guard !target.lowercased().contains("pay") else { return false }
        let commands = query.filter { $0.name.lowercased() == "cmd" }.map { $0.value ?? "" }
        if path == "/api/tickets/index.php" {
            return commands.count == 1 && allowedCommands.contains(commands[0])
        }
        return (path == "/tickets" || path.hasPrefix("/tickets/")) && commands.isEmpty
    }
}

/// Refuses every HTTP redirect, so URLSession hands the 3xx back and `TicketPortal` decides
/// (it follows only same-site ticket pages, with its own cookies).
private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// The portal session's cookies, in memory only: what the backend's httpx cookie jar does for
/// one client. Cookies are parsed with `HTTPCookie`, replaced by name, domain and path, dropped
/// when they expire, and sent back to matching URLs (longest path first).
struct PortalCookieJar {
    private(set) var all: [HTTPCookie] = []

    mutating func store(from response: HTTPURLResponse, for url: URL, at now: Date) {
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            let expired = cookie.expiresDate.map { $0 <= now } ?? false
            if let index = all.firstIndex(where: { Self.sameSlot($0, cookie) }) {
                if expired { all.remove(at: index) } else { all[index] = cookie }
            } else if !expired {
                all.append(cookie)
            }
        }
    }

    mutating func removeAll() {
        all.removeAll()
    }

    /// The `Cookie` header for `url`, or nil when no cookie applies.
    func header(for url: URL, at now: Date) -> String? {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let path = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
        let secure = url.scheme?.lowercased() == "https"
        let matching = all.enumerated().filter { _, cookie in
            if let expires = cookie.expiresDate, expires <= now { return false }
            if cookie.isSecure && !secure { return false }
            return Self.domain(cookie.domain, matches: host) && Self.path(cookie.path, matches: path)
        }
        guard !matching.isEmpty else { return nil }
        return matching
            .sorted { $0.element.path.count != $1.element.path.count ? $0.element.path.count > $1.element.path.count : $0.offset < $1.offset }
            .map { "\($0.element.name)=\($0.element.value)" }
            .joined(separator: "; ")
    }

    private static func sameSlot(_ lhs: HTTPCookie, _ rhs: HTTPCookie) -> Bool {
        lhs.name == rhs.name && lhs.domain.lowercased() == rhs.domain.lowercased() && lhs.path == rhs.path
    }

    private static func domain(_ domain: String, matches host: String) -> Bool {
        let domain = domain.lowercased()
        guard domain.hasPrefix(".") else { return host == domain }
        return host == domain.dropFirst() || host.hasSuffix(domain)
    }

    private static func path(_ cookiePath: String, matches path: String) -> Bool {
        let cookiePath = cookiePath.isEmpty ? "/" : cookiePath
        guard path.hasPrefix(cookiePath) else { return false }
        return path.count == cookiePath.count || cookiePath.hasSuffix("/") || path.dropFirst(cookiePath.count).first == "/"
    }
}
