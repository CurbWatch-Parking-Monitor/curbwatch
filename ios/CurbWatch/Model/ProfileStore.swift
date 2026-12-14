import Foundation
import Observation

struct DriverProfile: Codable, Equatable, Sendable {
    enum Avatar: Codable, Equatable, Sendable {
        case person
        case icon(ParkingIcon)
        case photo(Data)
    }

    var name = ""
    var email = ""
    var avatar: Avatar = .person

    var trimmed: Self {
        Self(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
             email: email.trimmingCharacters(in: .whitespacesAndNewlines), avatar: avatar)
    }

    // Both fields are optional. Catch common typos without imposing a list of domains.
    var validEmail: Bool {
        let address = trimmed.email
        guard !address.isEmpty else { return true }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !address.contains(where: \.isWhitespace)
            && parts[1].contains(".") && !parts[1].split(separator: ".", omittingEmptySubsequences: false).contains("")
    }
}

enum ParkingIcon: String, CaseIterable, Identifiable, Codable, Sendable {
    case coupe, meter, cone, sign, compact, ticket, garage, suv, keys, barrier
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .coupe: "Striped coupe"
        case .meter: "Parking meter"
        case .cone: "Traffic cone"
        case .sign: "Parking sign"
        case .compact: "City compact"
        case .ticket: "Parking pass"
        case .garage: "Garage"
        case .suv: "Roof rack"
        case .keys: "Car keys"
        case .barrier: "Parking gate"
        }
    }
}

/// The production store publishes only account-confirmed changes.
@Observable @MainActor
final class ProfileStore {
    private(set) var current = DriverProfile()
    private let file: URL?

    init(file: URL? = nil) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let profile = try? PropertyListDecoder().decode(DriverProfile.self, from: data) {
            current = profile
        }
    }

    func restore(_ profile: DriverProfile) { current = profile }

    func saveAccount(_ draft: DriverProfile) async throws {
        try await DriverPreferences.contact(draft.trimmed).save()
        current = draft.trimmed
    }

    func save(_ draft: DriverProfile) throws {
        guard let file else { throw CocoaError(.fileWriteNoPermission) }
        let profile = draft.trimmed
        let data = try PropertyListEncoder().encode(profile)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        current = profile
    }
}
