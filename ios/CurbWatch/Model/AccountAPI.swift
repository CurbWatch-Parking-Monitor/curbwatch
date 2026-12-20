import Foundation

struct AccountUser: Codable, Equatable, Sendable {
    let id: Int
    let firstName: String
    let lastName: String
    let email: String

    enum CodingKeys: String, CodingKey {
        case id, email
        case firstName = "first_name"
        case lastName = "last_name"
    }
}

struct AccountGrant: Codable, Sendable {
    let token: String
    let expiresAt: Date
    var user: AccountUser

    enum CodingKeys: String, CodingKey {
        case token, user
        case expiresAt = "expires_at"
    }
}

struct AccountForm {
    var registering = false
    var first = ""
    var last = ""
    var email = ""
    var password = ""
    var verificationCode = ""
    var acceptedPrivacy = false
    var acceptedTerms = false

    var hasAgreed: Bool { acceptedPrivacy && acceptedTerms }

    static func validatedEmail(_ email: String) throws -> String {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, address.count <= 254, DriverProfile(email: address).validEmail else {
            throw AccountError.invalid("Enter a valid email address.")
        }
        return address
    }

    func fields() throws -> [String: String] {
        guard hasAgreed else {
            throw AccountError.invalid("Please check both the Privacy Policy and Terms and Conditions.")
        }
        var result = ["password": password]
        if registering {
            let firstName = first.trimmingCharacters(in: .whitespacesAndNewlines)
            let lastName = last.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !firstName.isEmpty, !lastName.isEmpty else {
                throw AccountError.invalid("Enter your first and last name.")
            }
            guard max(firstName.count, lastName.count) <= 150 else {
                throw AccountError.invalid("Use up to 150 characters for each name.")
            }
            result["first_name"] = firstName
            result["last_name"] = lastName
        }
        result["email"] = try Self.validatedEmail(email)
        guard !password.isEmpty else { throw AccountError.invalid("Enter your password.") }
        guard !registering || password.count >= 8 else {
            throw AccountError.invalid("Use at least 8 characters for your password.")
        }
        guard password.count <= 512 else { throw AccountError.invalid("Your password is too long.") }
        return result
    }
}

enum AccountError: LocalizedError {
    case invalid(String), unauthorized, unavailable, storage

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .unauthorized: "Check your email and password and try again."
        case .unavailable: "Couldn’t reach CurbWatch. Check your connection and try again."
        case .storage: "Couldn’t access Keychain. Unlock your iPhone and try again."
        }
    }
}

/// Account authentication and session management.
struct AccountAPI: Sendable {
    private static let base = URL(string: "https://api.curbwatch.io/api/v1/auth/")!
    private static let client: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let send: Transport

    init(send: @escaping Transport = { try await Monitoring.send($0, using: client, delegate: NoRedirects()) }) {
        self.send = send
    }

    private func authenticationFields(_ form: AccountForm) throws -> [String: String] {
        guard let documents = AccountDocuments.bundled else { throw AccountError.unavailable }
        var fields = try form.fields()
        fields["privacy_version"] = documents.privacy.version
        fields["terms_version"] = documents.terms.version
        return fields
    }

    func requestSignupCode(_ form: AccountForm) async throws {
        guard form.registering else { throw AccountError.invalid("Choose Create account first.") }
        _ = try await request("signup/code", fields: authenticationFields(form), expected: 202)
    }

    func authenticate(_ form: AccountForm) async throws -> AccountGrant {
        var fields = try authenticationFields(form)
        if form.registering {
            let code = form.verificationCode
            guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw AccountError.invalid("Enter the six-digit code from your email.")
            }
            fields["code"] = code
        }
        let data = try await request(form.registering ? "signup" : "login", fields: fields,
                                     expected: form.registering ? 201 : 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return date }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        guard let grant = try? decoder.decode(AccountGrant.self, from: data),
              !grant.token.isEmpty, grant.expiresAt > .now else { throw AccountError.unavailable }
        return grant
    }

    func currentUser(token: String) async throws -> AccountUser {
        let data = try await request("me", token: token)
        return try JSONDecoder().decode(AccountUser.self, from: data)
    }

    func deleteAccount(token: String, password: String) async throws {
        guard !password.isEmpty, password.count <= 512 else {
            throw AccountError.invalid("Enter your current password.")
        }
        _ = try await request("delete-account", fields: ["current_password": password],
                              token: token, expected: 204)
    }

    func revoke(token: String) async throws {
        _ = try await request("logout", token: token)
    }

    func requestReset(email: String) async throws {
        _ = try await request("password-reset", fields: ["email": AccountForm.validatedEmail(email)], expected: 202)
    }

    func confirmReset(email: String, code: String, newPassword: String) async throws {
        let digits = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.utf8.count == 8, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw AccountError.invalid("Enter the 8-digit code from your email.")
        }
        guard newPassword.count >= 8 else { throw AccountError.invalid("Use at least 8 characters for your password.") }
        guard newPassword.count <= 512 else { throw AccountError.invalid("Your password is too long.") }
        _ = try await request("password-reset/confirm", fields: [
            "email": AccountForm.validatedEmail(email), "code": digits, "new_password": newPassword
        ], expected: 204)
    }

    private func request(_ action: String, fields: [String: String]? = nil, token: String? = nil,
                         expected: Int? = nil) async throws -> Data {
        var request = URLRequest(url: Self.base.appendingPathComponent(action, isDirectory: true))
        request.httpMethod = action == "me" ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let fields {
            request.httpBody = try JSONEncoder().encode(fields)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await send(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw AccountError.unavailable }
        switch status {
        case 200...299:
            guard expected.map({ $0 == status }) ?? [200, 201, 204].contains(status) else { throw AccountError.unavailable }
            return data
        case 404, 405, 503:
            if action == "signup/code" {
                throw AccountError.invalid("Email verification is unavailable right now. Please try again later.")
            }
            if action == "delete-account" {
                throw AccountError.invalid("Account deletion is unavailable right now. Try again later.")
            }
            guard action == "password-reset", status == 503 else { throw AccountError.unavailable }
            throw AccountError.invalid("Password recovery is temporarily unavailable. Please try again later.")
        case 401: throw AccountError.unauthorized
        case 429: throw AccountError.invalid("Too many attempts. Wait a minute and try again.")
        case 400:
            let errors = try? JSONDecoder().decode([String: [String]].self, from: data)
            for key in ["first_name", "last_name", "email", "password", "new_password", "current_password", "code", "non_field_errors"] {
                if let message = errors?[key]?.first { throw AccountError.invalid(message) }
            }
            if action == "password-reset/confirm" {
                throw AccountError.invalid("That code is invalid or expired. Check your email or request a new code.")
            }
            throw AccountError.invalid("Check your details and try again.")
        default: throw AccountError.unavailable
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
