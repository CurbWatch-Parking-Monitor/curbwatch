import PhotosUI
import SwiftUI

struct ProfileEditor: View {
    let store: ProfileStore
    @State private var saving = false
    @State private var draft: DriverProfile
    @State private var item: PhotosPickerItem?
    @State private var photo: ProfilePhoto?
    @State private var error: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var field: Field?
    private enum Field { case name, email }

    init(store: ProfileStore) {
        self.store = store
        _draft = State(initialValue: store.current)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                photoPicker
                icons
                contactInfo
                Text("Your profile is saved to your account.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 490)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard draft.validEmail else {
                        field = .email
                        error = "Enter a valid email address or leave it blank."
                        return
                    }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await store.saveAccount(draft)
                            dismiss()
                        } catch {
                            self.error = "Couldn’t save your profile. Please try again."
                        }
                    }
                }
                .disabled(saving || item != nil || draft.trimmed == store.current)
            }
        }
        .alert("Profile", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            if let error { Text(error) }
        }
        .task(id: item) {
            guard let item else { return }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let photo = await ProfilePhoto.read(data) else { throw CocoaError(.fileReadCorruptFile) }
                try Task.checkCancellation()
                self.photo = photo
            } catch {
                guard !Task.isCancelled else { return }
                self.error = "Couldn’t open that picture. Try another photo."
            }
            self.item = nil
        }
        .sheet(item: $photo) { selected in
            PhotoCropper(photo: selected) { data in
                draft.avatar = .photo(data)
            }
        }
    }

    private var photoPicker: some View {
        let avatar = draft.avatar
        let loading = item != nil
        return PhotosPicker(selection: $item, matching: .images) {
            VStack(spacing: 9) {
                ProfileAvatar(avatar: avatar, size: 96)
                    .background(.blue.opacity(0.1), in: .circle)
                    .padding(4)
                    .background(.background, in: .circle)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "camera.fill")
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.accentColor, in: .circle)
                            .overlay(Circle().stroke(.background, lineWidth: 2))
                    }
                if loading {
                    ProgressView()
                } else {
                    Text("Choose photo").font(.subheadline.weight(.semibold))
                }
            }
        }
        .disabled(loading)
    }

    private var icons: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Parking icons").font(.headline)
                Spacer()
                if draft.avatar != .person {
                    Button("Reset") { draft.avatar = .person }
                        .font(.subheadline)
                        .accessibilityLabel("Reset profile picture")
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 8) {
                ForEach(ParkingIcon.allCases) { icon in
                    let selected = draft.avatar == .icon(icon)
                    Button {
                        field = nil
                        draft.avatar = .icon(icon)
                    } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay {
                                GeometryReader { proxy in
                                    ProfileAvatar(avatar: .icon(icon), size: proxy.size.width)
                                }
                                .padding(4)
                            }
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0))
                            .overlay(alignment: .bottomTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Color.accentColor)
                                        .background(.white, in: .circle)
                                }
                            }
                            .contentShape(.circle)
                    }
                    .accessibilityLabel(Text(icon.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .sensoryFeedback(.selection, trigger: draft.avatar)
        }
        .disabled(saving || item != nil)
    }

    private var contactInfo: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Name", text: $draft.name)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .focused($field, equals: .name)
                .submitLabel(.next)
                .onSubmit { field = .email }
                .padding(.vertical, 15)
            Divider()
            TextField("Email", text: $draft.email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($field, equals: .email)
                .submitLabel(.done)
                .onSubmit { field = nil }
                .padding(.vertical, 15)
        }
        .padding(.horizontal, 18)
        .background(.background, in: .rect(cornerRadius: 20))
    }
}
