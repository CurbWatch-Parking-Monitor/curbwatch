import SwiftUI

struct DeleteAccountView: View {
    let email: String
    @Environment(AccountSession.self) private var account
    @State private var password = ""
    @State private var confirming = false
    @State private var deleting = false
    @State private var error: String?
    @FocusState private var editing: Bool

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.minus")
                        .font(.system(size: 40))
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                    Text(verbatim: email)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                Text("This permanently deletes your account, saved parking history, monitored vehicles and ticket alerts from CurbWatch’s servers. You’ll be signed out on every device.")
            } footer: {
                Text("Your local profile, parking timer, vehicles and reminders stay on this iPhone. Anyone who signs in here can see them. City ticket records and balances won’t change.")
            }
            Section {
                SecureField("Current password", text: $password)
                    .textContentType(.password)
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit { editing = false }
                    .disabled(deleting)
                    .accessibilityIdentifier("account.delete.password")
            } footer: {
                if let error {
                    Text(verbatim: error)
                        .foregroundStyle(.red)
                        .onAppear { AccessibilityNotification.Announcement(error).post() }
                }
            }
            Section {
                Button(role: .destructive) {
                    editing = false
                    confirming = true
                } label: {
                    Text(deleting ? "Deleting account…" : "Delete account")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .disabled(password.isEmpty || deleting || account.busy)
                .accessibilityIdentifier("account.delete.review")
                .alert("Permanently delete your account?", isPresented: $confirming) {
                    Button("Cancel", role: .cancel) {}
                    Button("Delete account", role: .destructive, action: delete)
                } message: {
                    Text("This will permanently delete the CurbWatch account for \(email). This can’t be undone.")
                }
            }
        }
        .navigationTitle("Delete account")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(deleting)
        .interactiveDismissDisabled(deleting)
    }

    private func delete() {
        guard !deleting, !password.isEmpty else { return }
        deleting = true
        error = nil
        Task { @MainActor in
            defer { deleting = false }
            do {
                try await account.deleteAccount(password: password)
            } catch let issue as AccountError {
                error = issue.localizedDescription
            } catch {
                self.error = "Couldn’t confirm deletion. Check your connection and try again."
            }
            password = ""
        }
    }
}
