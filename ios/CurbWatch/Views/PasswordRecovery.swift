import SwiftUI

struct PasswordRecovery: View {
    private enum Step { case request, confirm, done }
    private enum Field { case email, code, password }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var email: String
    @State private var step = Step.request
    @State private var code = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var busy = false
    @State private var resendAfter = Date.distantPast
    @FocusState private var focus: Field?
    private let api = AccountAPI()

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let short = geometry.size.height < 460
                ScrollView {
                    VStack(alignment: .leading, spacing: short ? 12 : 20) {
                        if !short || step == .done {
                            Image(systemName: step == .done ? "checkmark.circle.fill" : "key.fill")
                                .font(.system(size: 46))
                                .foregroundStyle(.blue.gradient)
                                .accessibilityHidden(true)
                        }
                        switch step {
                        case .request:
                            Text("Forgot password?")
                                .font(.title.bold())
                            Text("Enter your account email to request an 8-digit reset code.")
                                .foregroundStyle(.secondary)
                            TextField("Email", text: $email)
                                .keyboardType(.emailAddress)
                                .textContentType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($focus, equals: .email)
                                .submitLabel(.send)
                                .onSubmit { sendCode() }
                                .accountField(short: short, active: focus == .email, icon: "envelope")
                        case .confirm:
                            Text("Check your email")
                                .font(.title.bold())
                            Text("If an account exists for \(email), you’ll receive a code. It expires in 15 minutes.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            TextField("Reset code", text: $code)
                                .textContentType(.oneTimeCode)
                                .keyboardType(.numberPad)
                                .focused($focus, equals: .code)
                                .onSubmit { focus = .password }
                                .accountField(short: short, active: focus == .code, icon: "number")
                            SecureField("New password", text: $password)
                                .textContentType(.newPassword)
                                .focused($focus, equals: .password)
                                .submitLabel(.done)
                                .onSubmit { confirm() }
                                .accountField(short: short, active: focus == .password, icon: "lock")
                            Text("Use at least 8 characters.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        case .done:
                            Text("Password updated")
                                .font(.title.bold())
                            Text("You’re signed out on all devices. Sign in again with your new password.")
                                .foregroundStyle(.secondary)
                        }
                        if let errorMessage {
                            Text(verbatim: errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                                .onAppear { AccessibilityNotification.Announcement(errorMessage).post() }
                        }
                        Button {
                            switch step {
                            case .request: sendCode()
                            case .confirm: confirm()
                            case .done: dismiss()
                            }
                        } label: {
                            HStack {
                                if busy { ProgressView().tint(.white) }
                                switch step {
                                case .request: Text("Send code")
                                case .confirm: Text("Reset password")
                                case .done: Text("Back to sign in")
                                }
                            }
                            .accountAction(short: short)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(step == .request ? "recovery.send" : step == .confirm ? "recovery.confirm" : "recovery.done")
                        if step == .confirm {
                            HStack {
                                Button("Change email") {
                                    focus = nil
                                    code = ""
                                    password = ""
                                    errorMessage = nil
                                    step = .request
                                }
                                Spacer()
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    let seconds = max(0, Int(ceil(resendAfter.timeIntervalSince(context.date))))
                                    Button {
                                        sendCode()
                                    } label: {
                                        if seconds > 0 { Text("Resend in \(seconds)s").monospacedDigit() }
                                        else { Text("Resend code") }
                                    }
                                    .disabled(seconds > 0)
                                }
                            }
                            .font(.subheadline)
                            .frame(minHeight: 44)
                        }
                    }
                    .fontDesign(.rounded)
                    .disabled(busy)
                    .frame(maxWidth: 410)
                    .padding(.horizontal, 24)
                    .padding(.vertical, short ? 10 : 24)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
            .background { AccountBackdrop().ignoresSafeArea() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .disabled(busy)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: step)
        }
        .interactiveDismissDisabled(busy)
    }

    private func sendCode() {
        run {
            let address = try AccountForm.validatedEmail(email)
            try await api.requestReset(email: address)
            email = address
            resendAfter = .now.addingTimeInterval(60)
            code = ""
            step = .confirm
        }
    }

    private func confirm() {
        run {
            try await api.confirmReset(email: email, code: code, newPassword: password)
            code = ""
            password = ""
            step = .done
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        focus = nil
        Task {
            defer { busy = false }
            do {
                try await action()
            } catch {
                errorMessage = ((error as? AccountError) ?? .unavailable).localizedDescription
            }
        }
    }
}
