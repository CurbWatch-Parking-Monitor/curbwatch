import SwiftUI

struct LegalLinks: View {
    var body: some View {
        Section {
            Link("Privacy Policy", destination: MobileAPI.privacyURL)
            Link("Terms and Conditions", destination: MobileAPI.termsURL)
        }
    }
}

struct AccountView: View {
    private enum Mode: String {
        case login = "Sign in"
        case signup = "Create account"
        case request = "Send reset code"
        case confirm = "Reset password"
    }

    var continueAsGuest: (() -> Void)?
    let account = MobileAccount.shared
    @AppStorage("onlineStreets") private var nearby = true
    @State private var mode = Mode.login
    @State private var email = ""
    @State private var password = ""
    @State private var first = ""
    @State private var last = ""
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?
    @State private var note: String?

    var body: some View {
        Form {
            if account.signedIn {
                Section {
                    if let profile = account.user {
                        Text("\(profile.first_name) \(profile.last_name)").font(.headline)
                        Text(profile.email)
                    } else {
                        Button("Reload account") { Task { await account.resume() } }
                    }
                    Button("Sign out", role: .destructive) { submit() }
                }
                Section {
                    Toggle("Ticket notifications", isOn: Binding(
                        get: { account.wantsPush },
                        set: { enabled in Task { await account.updatePush(enabled) } }
                    ))
                    if account.permissionDenied {
                        Link("Allow notifications in Settings", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
                    }
                    if let message = account.pushError {
                        Text(message).foregroundStyle(.red)
                        Button("Retry") { Task { await account.updatePush(account.wantsPush) } }
                    }
                } footer: {
                    Text("Alerts cover vehicles monitored by your account. Plates saved only on this phone aren’t enrolled automatically.")
                }
            } else {
                if let note { Text(note) }
                Section {
                    if mode == .signup {
                        TextField("First name", text: $first).textContentType(.givenName)
                        TextField("Last name", text: $last).textContentType(.familyName)
                    }
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if mode == .confirm {
                        TextField("8-digit code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    }
                    if mode != .request {
                        SecureField(mode == .confirm ? "New password" : "Password", text: $password)
                            .textContentType(mode == .login ? .password : .newPassword)
                    }
                } header: {
                    Text(mode.rawValue)
                } footer: {
                    if mode == .signup || mode == .confirm { Text("Use at least 8 characters.") }
                }
                if mode == .login || mode == .signup {
                    Section {
                        Toggle("Nearby streets", isOn: $nearby)
                    } footer: {
                        Text("With location access, CurbWatch sends rounded coordinates to load streets within 1 km. Turn this off for the offline Syracuse map.")
                    }
                }
                Section {
                    Button(mode.rawValue) { submit() }.disabled(incomplete)
                    if mode == .login {
                        Button("Create an account") { select(.signup) }
                        Button("Forgot password?") { select(.request) }
                    } else {
                        Button("Back to sign in") { select(.login) }
                    }
                    if mode == .request { Button("I already have a code") { select(.confirm) } }
                }
                if let continueAsGuest {
                    Button("Continue offline", action: continueAsGuest)
                }
            }
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            LegalLinks()
        }
        .disabled(busy)
        .navigationTitle(continueAsGuest == nil ? "Account" : "CurbWatch")
        .navigationBarBackButtonHidden(busy)
    }

    private var incomplete: Bool {
        email.isEmpty || (mode != .request && password.isEmpty)
            || (mode == .signup && (first.isEmpty || last.isEmpty))
            || (mode == .confirm && code.count != 8)
    }

    private func select(_ next: Mode) {
        mode = next
        password = ""
        code = ""
        error = nil
        note = nil
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if account.signedIn {
                    try await account.logout()
                    select(.login)
                    return
                }
                var fields = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines)]
                switch mode {
                case .request:
                    try await account.recover(fields, confirm: false)
                    select(.confirm)
                    note = "If this email has an account, a code is on its way. It expires in 15 minutes."
                case .confirm:
                    fields["code"] = code
                    fields["new_password"] = password
                    try await account.recover(fields, confirm: true)
                    select(.login)
                    note = "Password changed. Sign in with your new password."
                case .login, .signup:
                    fields["password"] = password
                    if mode == .signup {
                        fields["first_name"] = first
                        fields["last_name"] = last
                    }
                    UserDefaults.standard.set(nearby, forKey: "onlineStreets")
                    try await account.authenticate(fields, signup: mode == .signup)
                    select(.login)
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
