import Foundation

/// One account's protected parking copy. Keep the small, ordered list of unconfirmed
/// changes with the current stay so a relaunch can retry the same request IDs.
@MainActor
final class AccountParking {
    private struct State: Codable {
        var current: AccountStay?
        var pending: [AccountStay] = []
    }

    let owner: Int
    private let directory: URL
    private var state: State
    private var stateURL: URL { directory.appending(path: "current.json") }
    var hasPending: Bool { !state.pending.isEmpty }
    var current: AccountStay? {
        let latest = state.pending.last ?? state.current
        return latest?.current == true ? latest : nil
    }

    private static func folder(_ owner: Int, in root: URL) -> URL {
        root.appending(path: "AccountParking/\(owner)", directoryHint: .isDirectory)
    }

    init(owner: Int, root: URL = .applicationSupportDirectory) throws {
        self.owner = owner
        var url = Self.folder(owner, in: root)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        directory = url
        state = State()
        if FileManager.default.fileExists(atPath: stateURL.path) {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
        }
    }

    static func erase(owner: Int, root: URL = .applicationSupportDirectory) throws {
        let url = folder(owner, in: root)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func commit(_ next: State) throws {
        try write(next, to: stateURL)
        state = next
    }

    func enqueue(_ stay: AccountStay) throws {
        var next = state
        next.pending.append(stay)
        try commit(next)
    }

    func keepImported(_ stay: AccountStay) throws {
        if stay.current { try reconcile(stay) } else { try archive(stay) }
    }

    private func archive(_ stay: AccountStay) throws {
        try write(stay, to: directory.appending(path: stay.client_id.uuidString + ".json"))
    }

    /// Replacing a pin never invents a departure. A reported departure has its
    /// own final timestamp in the server response.
    func reconcile(_ stay: AccountStay?) throws {
        try save(stay, acknowledging: false)
    }

    private func save(_ stay: AccountStay?, acknowledging: Bool) throws {
        var next = state
        if var previous = state.current, previous.client_id != stay?.client_id {
            previous.current = false
            try archive(previous)
        }
        if let stay, !stay.current { try archive(stay) }
        next.current = stay?.current == true ? stay : nil
        if acknowledging { next.pending.removeFirst() }
        try commit(next)
    }

    /// Never retry a rejected update against a different active stay. The caller
    /// reloads the account on a conflict. Network failures leave the queue intact.
    func flush(
        signedIn: @MainActor () -> Int?,
        send: @MainActor (AccountStay) async throws -> AccountStay
    ) async throws {
        while let change = state.pending.first {
            guard signedIn() == owner else { throw CancellationError() }
            let saved: AccountStay
            do {
                saved = try await send(change)
            } catch let failure as MobileAPI.Failure where [400, 409].contains(failure.status) {
                guard signedIn() == owner else { throw CancellationError() }
                var next = state
                next.pending.removeFirst()
                try commit(next)
                throw failure
            }
            guard signedIn() == owner else { throw CancellationError() }
            guard saved.client_id == change.client_id else { throw URLError(.badServerResponse) }
            try save(saved, acknowledging: true)
        }
    }
}
