import Foundation

/// A retry is scoped to this sign-in and exists only for the lifetime of the app.
/// Only an acknowledged response may become the visible parking record.
@MainActor
final class AccountParking {
    let owner: Int
    private(set) var pending: AccountStay?
    private(set) var current: AccountStay?

    init(owner: Int) { self.owner = owner }

    func reconcile(_ stay: AccountStay?) {
        current = stay?.current == true ? stay : nil
    }

    func enqueue(_ stay: AccountStay) {
        guard pending == nil else { return }
        pending = stay
    }

    func flush(signedIn: @MainActor () -> Int?,
               send: @MainActor (AccountStay) async throws -> AccountStay) async throws {
        guard let change = pending else { return }
        guard signedIn() == owner else { throw CancellationError() }
        let saved: AccountStay
        do {
            saved = try await send(change)
        } catch let failure as MobileAPI.Failure where [400, 409].contains(failure.status) {
            guard signedIn() == owner else { throw CancellationError() }
            pending = nil
            throw failure
        }
        guard signedIn() == owner else { throw CancellationError() }
        guard saved.client_id == change.client_id else { throw URLError(.badServerResponse) }
        reconcile(saved)
        pending = nil
    }

    /// Also clear copies made by development builds when the account is deleted.
    static func erase(owner: Int, root: URL = .applicationSupportDirectory) throws {
        let url = root.appending(path: "AccountParking/\(owner)", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
