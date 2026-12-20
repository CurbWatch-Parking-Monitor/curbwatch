import SwiftUI

/// One native field preserves AutoFill, paste, selection and VoiceOver.
struct SignupVerification: View {
    @Binding var form: AccountForm
    @Binding var resendDate: Date
    let short: Bool
    let submit: () -> Void
    let edit: () -> Void
    @Environment(AccountSession.self) private var account
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: short ? 9 : 16) {
            Text("Check your email")
                .font(short ? .title2.bold() : .largeTitle.bold())
                .fontDesign(.rounded)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 3) {
                Text("We sent a six-digit code to")
                    .foregroundStyle(.secondary)
                Text(verbatim: form.email.trimmingCharacters(in: .whitespacesAndNewlines))
                    .fontWeight(.semibold)
                    .privacySensitive()
            }
            .fixedSize(horizontal: false, vertical: true)
            TextField("000000", text: $form.verificationCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit().tracking(5)
                .focused($focused)
                .accessibilityLabel("Six-digit verification code")
                .accessibilityIdentifier("signup.code")
                .privacySensitive()
                .onChange(of: form.verificationCode) { _, text in
                    form.verificationCode = String(text.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    account.message = nil
                }
                .onSubmit { if form.verificationCode.count == 6 { confirm() } }
                .accountField(short: short, active: focused, icon: "envelope.badge")
            if let message = account.message {
                Text(verbatim: message)
                    .font(.subheadline).foregroundStyle(.red)
                    .onAppear { AccessibilityNotification.Announcement(message).post() }
            } else {
                Text("The code expires after 15 minutes.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(action: confirm) {
                Label("Verify & create account", systemImage: "checkmark")
                    .accountAction(short: short)
            }
            .buttonStyle(.plain)
            .disabled(form.verificationCode.count != 6)
            .opacity(form.verificationCode.count == 6 ? 1 : 0.55)
            .accessibilityIdentifier("signup.verify")
            ViewThatFits(in: .horizontal) {
                HStack { options }
                VStack { options }
            }
            .font(.subheadline.weight(.medium))
        }
        .task {
            try? await Task.sleep(for: .milliseconds(330))
            if !Task.isCancelled { focused = true }
        }
    }

    @ViewBuilder private var options: some View {
        Button("Edit details") {
            focused = false
            edit()
        }
        .frame(minHeight: 44)
        Spacer(minLength: 4)
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(ceil(resendDate.timeIntervalSince(context.date))))
            Button {
                Task {
                    if await account.sendSignupCode(form) {
                        form.verificationCode = ""
                        resendDate = Date.now.addingTimeInterval(60)
                        focused = true
                        AccessibilityNotification.Announcement("New code sent").post()
                    }
                }
            } label: {
                if seconds > 0 { Text("Resend in \(seconds)s").monospacedDigit() }
                else { Text("Resend code") }
            }
            .disabled(seconds > 0)
            .frame(minHeight: 44)
        }
    }

    private func confirm() {
        focused = false
        submit()
    }
}
