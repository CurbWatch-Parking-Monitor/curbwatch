import Foundation

/// A social screen is scoped to one sign-in. Never persist, enqueue or retry a
/// write under another grant, including a second sign-in to the same account.
@MainActor
struct SocialAPI {
    typealias Transport = @MainActor (String, String, Data?, [URLQueryItem]) async throws -> Data
    private let authorized: @MainActor () -> Bool
    private let send: Transport

    init(owner: Int, expiry: Date?) {
        let session = AccountSession.shared
        authorized = {
            session.signedIn && session.user?.id == owner && session.expiresAt == expiry
        }
        send = { path, method, body, query in
            try await session.privateRequest(path, method: method, body: body, query: query)
        }
    }

    init(authorized: @escaping @MainActor () -> Bool, send: @escaping Transport) {
        self.authorized = authorized
        self.send = send
    }

    var current: Bool { authorized() }

    func request(_ path: String, method: String = "GET", fields: [String: Any]? = nil,
                 query: [URLQueryItem] = []) async throws -> Data {
        try Task.checkCancellation()
        guard current else { throw CancellationError() }
        let body = try fields.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        let data = try await send(path, method, body, query)
        try Task.checkCancellation()
        guard current else { throw CancellationError() }
        return data
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try JSONDecoder().decode(T.self, from: await request(path, query: query))
    }

    @discardableResult
    func write(_ path: String, _ fields: [String: Any] = [:], method: String = "POST") async throws -> Data {
        try await request(path, method: method, fields: method == "DELETE" ? nil : fields)
    }

    func list<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> [T] {
        var result = [T]()
        var page = 1
        while true {
            // Never follow a URL in the response with the account's bearer token.
            let batch: AccountPage<T> = try await get(path, query: query + [.init(name: "page", value: String(page))])
            result += batch.results
            guard batch.next != nil, !batch.results.isEmpty else { return result }
            page += 1
        }
    }
}

extension UUID {
    var socialKey: String { uuidString.lowercased() }
}

struct FriendIdentity: Decodable, Hashable {
    let handle: String
    let display_name: String
    var label: String { display_name.isEmpty ? "@\(handle)" : "\(display_name) · @\(handle)" }
}

struct FriendProfile: Codable {
    var handle = ""
    var display_name = ""
    var allow_handle_requests = false

    static func normalized(_ raw: String) -> String? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.wholeMatch(of: /@?[A-Za-z][A-Za-z0-9_]{2,23}/) != nil else { return nil }
        return String(input.dropFirst(input.hasPrefix("@") ? 1 : 0)).lowercased()
    }
}

struct FriendConnection: Decodable, Identifiable {
    let id: UUID
    let peer: FriendIdentity
    let state: String
    let accepted_at: String?
    let phrase: String?
    var path: String { "friends/\(id.socialKey)/" }
}

struct FriendInvitation: Decodable {
    let url: String
    let id: UUID
    let expires_at: String

    /// Accept only the exact first-party invitation route. Never send a link to a QR service.
    static func token(_ input: String) -> String? {
        let prefix = "https://app.curbwatch.io/#settings/friends/"
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix(prefix) else { return nil }
        let token = String(value.dropFirst(prefix.count))
        return token.wholeMatch(of: /[A-Za-z0-9_-]{43}/) == nil ? nil : token
    }
}

struct FriendBoard: Identifiable, Hashable {
    let id: String
    let title: String
    let metric: String
    init(_ id: String, _ title: String, _ metric: String) {
        self.id = id
        self.title = title
        self.metric = metric
    }
    static let all = [
        FriendBoard("law_abiding_citizen", "Longest streak", "streaks"),
        FriendBoard("most_wanted", "Most tickets", "counts"),
        FriendBoard("most_improved", "Most improved", "counts"),
        FriendBoard("high_roller", "Largest fine", "fines"),
        FriendBoard("biggest_taxpayer", "Total fines", "fines"),
        FriendBoard("most_paid", "Payments reported", "payments"),
        FriendBoard("repeat_offender", "Repeat category", "categories")
    ]

    func score(_ value: Int) -> String {
        switch metric {
        case "streaks": String(localized: "\(value) days")
        case "fines", "payments": socialMoney(value)
        default: value.formatted()
        }
    }
}

func socialMoney(_ cents: Int) -> String {
    (Decimal(cents) / 100).formatted(.currency(code: "USD"))
}

struct FriendChoices: Decodable, Equatable {
    var metrics: Set<String> = []
    var history = false
    var boards: Set<String> = []
    var extra_badges: Set<String> = []

    mutating func select(_ metric: String, enabled: Bool) {
        if enabled { metrics.insert(metric) }
        else {
            metrics.remove(metric)
            boards.subtract(FriendBoard.all.filter { $0.metric == metric }.map(\.id))
            if metric == "badges" { extra_badges.removeAll() }
        }
    }

    var fields: [String: Any] {
        ["metrics": metrics.sorted(), "boards": boards.sorted(), "history": history,
         "extra_badges": extra_badges.sorted()]
    }
}

struct SharedStats: Decodable {
    struct Window: Decodable {
        let start: String?
        let end: String?
        let empty: Bool?
        let delayed: Bool
        let complete: Bool
    }
    struct Metric: Decodable {
        let complete: Bool
        let total: Int?
        let unknown_dates: Int?
        let total_cents: Int?
        let longest_days: Int?
        let top: String?
        let repeatCount: Int?
        enum CodingKeys: String, CodingKey {
            case complete, total, unknown_dates, total_cents, longest_days, top, repeatCount = "repeat"
        }
    }
    let window: Window?
    let counts, fines, payments, streaks, categories: Metric?
    let badges: [String]?
}

struct TicketNotice: Decodable, Identifiable {
    let id: Int
    let ticket: Int
    let event: String
    let created_at: String
    let read_at: String?
}
