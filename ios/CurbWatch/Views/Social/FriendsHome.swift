import SwiftUI
import CoreImage.CIFilterBuiltins

struct FriendsHome: View {
    let api: SocialAPI
    let parking: ParkingStore
    @State private var action = CommunityAction()

    private struct ProfileResponse: Decodable { let profile: FriendProfile? }
    private struct Home {
        let profile: FriendProfile?
        var connections = [FriendConnection]()
        var pending = [FriendConnection]()
    }

    private func load() async throws -> Home {
        let response: ProfileResponse = try await api.get("friends/profile/")
        guard let profile = response.profile else { return Home(profile: nil) }
        return try await Home(profile: profile, connections: api.list("friends/"),
                              pending: api.list("friends/requests/"))
    }

    var body: some View {
        AccountContent(poll: true, load: load) { home in
            List {
                if let profile = home.profile {
                    Section {
                        NavigationLink { FriendEditor(api: api, profile: profile) } label: {
                            FriendLabel(peer: .init(handle: profile.handle, display_name: profile.display_name))
                        }
                    }
                    FriendShortcut(title: "Add friends") {
                        FriendCards()
                    } destination: {
                        InviteFriends(api: api, me: profile.handle)
                    }
                    if !home.pending.isEmpty {
                        Section("Requests") {
                            ForEach(home.pending) { item in
                                PendingFriend(api: api, item: item, action: action)
                            }
                        }
                    }
                    Section {
                        NavigationLink { FriendStandings(api: api) } label: {
                            Label("Friend rankings", systemImage: "trophy.fill")
                        }
                        NavigationLink { ChallengeHub(api: api) } label: {
                            Label("Challenges & groups", systemImage: "flag.checkered")
                        }
                        NavigationLink { FriendActivity(api: api) } label: {
                            Label("Activity", systemImage: "bubble.left.and.bubble.right.fill")
                        }
                        NavigationLink { BuddyPage(api: api, parking: parking) } label: {
                            Label("Parking Buddy", systemImage: "timer")
                        }
                    }
                    Section("Your friends") {
                        if home.connections.isEmpty {
                            Text("Invite someone by link, QR code or handle. Both of you choose what to share.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(home.connections) { item in
                            NavigationLink { FriendDetail(api: api, item: item) } label: { FriendLabel(peer: item.peer) }
                        }
                    }
                    Section {
                        NavigationLink { SourceSelection(api: api) } label: {
                            Label("Vehicles for stats", systemImage: "car.fill")
                        }
                        NavigationLink { BlockList(api: api) } label: {
                            Label("Blocked accounts", systemImage: "hand.raised.fill")
                        }
                    } footer: { Text("Your plates, tickets and parking locations stay private. Open a friend to share selected totals.") }
                } else {
                    CommunityBanner(symbol: "person.2.fill", title: String(localized: "Park together"),
                                    subtitle: String(localized: "Compare streaks, try a challenge or help a friend remember their timer."))
                    Section {
                        FriendShortcut(title: "Choose your handle") {
                            FriendCards()
                        } destination: {
                            FriendEditor(api: api, profile: FriendProfile())
                        }
                        FriendShortcut(title: "Preview an invitation") {
                            Image(systemName: "envelope.open.fill")
                                .font(.title3)
                                .foregroundStyle(.teal.gradient, .indigo.gradient)
                        } destination: {
                            InviteFriends(api: api, me: nil)
                        }
                    } footer: { Text("Friends see your handle and chosen name. Sharing stats is a separate choice.") }
                }
            }
            .refreshable { action.version += 1 }
        }
        .id(action.version)
        .handling(action)
        .navigationTitle("Friends")
    }
}

private struct FriendShortcut<Artwork: View, Destination: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var artwork: Artwork
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            CommunityCapsule(title: title) { artwork }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
    }
}

private struct FriendEditor: View {
    let api: SocialAPI
    @State var profile: FriendProfile
    var saved: ((String) -> Void)? = nil
    @State private var action = CommunityAction()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("Handle", text: $profile.handle)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Display name (optional)", text: $profile.display_name)
            } footer: {
                Text("Start with a letter. Use 3–24 letters, numbers or underscores. Changing your handle invalidates your invite link.")
            }
            Section {
                Toggle("Requests by exact handle", isOn: $profile.allow_handle_requests)
            } footer: { Text("Leave this off to receive requests only through your invite link or QR code.") }
            Button("Save profile") {
                guard let handle = FriendProfile.normalized(profile.handle) else { return }
                let fields: [String: Any] = ["handle": handle, "display_name": profile.display_name,
                                              "allow_handle_requests": profile.allow_handle_requests]
                action.run {
                    try await api.write("friends/profile/", fields, method: "PUT")
                    saved?(handle)
                    dismiss()
                }
            }.disabled(FriendProfile.normalized(profile.handle) == nil || profile.display_name.count > 50)
        }.handling(action).navigationTitle("Friends profile")
    }
}

private struct InviteFriends: View {
    let api: SocialAPI
    let me: String?
    private struct Current: Decodable {
        struct Link: Decodable { let id: UUID; let expires_at: String }
        let link: Link?
    }
    private struct Preview: Decodable { let owner: FriendIdentity; let expires_at: String }
    @State private var draft = ""
    @State private var scanning = false
    @State private var refreshedHandle: String?
    @State private var preview: Preview?
    @State private var issued: FriendInvitation?
    @State private var confirming = false
    @State private var result: String?
    @State private var action = CommunityAction()
    private var handle: String? { FriendProfile.normalized(draft) }
    private var token: String? { FriendInvitation.token(draft) }

    var body: some View {
        Form {
            Section {
                TextField((refreshedHandle ?? me) == nil ? "Paste invite link" : "Paste link or enter @handle", text: $draft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: draft) {
                        preview = nil
                        if !draft.isEmpty { result = nil }
                    }
                Button("Scan a QR code", systemImage: "qrcode.viewfinder") { scanning = true }
                if let preview {
                    FriendLabel(peer: preview.owner)
                    Text("Expires \(NYCTicketServices.timestamp(preview.expires_at))").font(.caption)
                    if let expiry = accountDate(preview.expires_at) {
                        TimelineView(.explicit([expiry])) { _ in
                            if Date.now >= expiry { Text("Invitation expired. Ask for a new link.").foregroundStyle(.secondary) }
                        }
                    }
                    if refreshedHandle == nil && me == nil {
                        NavigationLink("Set up your profile") {
                            FriendEditor(api: api, profile: FriendProfile()) { refreshedHandle = $0 }
                        }
                    }
                } else if let token {
                    Button("Preview invitation") {
                        action.run {
                            let data = try await api.write("friends/links/preview/", ["token":token])
                            if self.token == token { preview = try JSONDecoder().decode(Preview.self, from: data) }
                        }
                    }
                }
                if let mine = refreshedHandle ?? me, (handle != nil && handle != mine) || preview != nil {
                    Button("Send friend request") {
                        if token != nil, ((preview?.expires_at).flatMap(accountDate) ?? .distantPast) <= .now {
                            preview = nil
                            result = String(localized: "Invitation expired. Ask for a new link.")
                            return
                        }
                        let fields = token.map { ["token":$0] } ?? ["handle":handle ?? ""]
                        action.run {
                            let data = try await api.write("friends/requests/", fields)
                            let contact = try JSONDecoder().decode(FriendConnection.self, from: data)
                            draft = ""
                            result = switch contact.state {
                            case "received": String(localized: "They’ve already invited you. Review their request in Friends.")
                            case "friends": String(localized: "You’re already friends.")
                            default: String(localized: "Request sent to @\(contact.peer.handle).")
                            }
                        }
                    }
                }
                if let result { Text(verbatim: result).foregroundStyle(.secondary) }
            } header: { Text("Connect") } footer: {
                Text("Preview a link or scan before sending. A request shares your handle and display name.")
            }
            if me != nil || refreshedHandle != nil {
                AccountContent(poll: true, load: { try await api.get("friends/links/") as Current }) { current in
                    Section {
                        if let link = current.link {
                            if let issued, issued.id == link.id, FriendInvitation.token(issued.url) != nil,
                               let url = URL(string: issued.url) {
                                InvitationQR(text: issued.url)
                                ShareLink(item: url) { Label("Share invitation", systemImage: "square.and.arrow.up") }
                            }
                            Text("Active until \(NYCTicketServices.timestamp(link.expires_at))").font(.footnote)
                            Button("Manage link", role: .destructive) { confirming = true }
                                .confirmationDialog("Replacing or revoking cancels pending requests from this link.",
                                                    isPresented: $confirming, titleVisibility: .visible) {
                                    Button("Replace link", role: .destructive) { create(replacing: link.id) }
                                    Button("Revoke link", role: .destructive) {
                                        action.run {
                                            try await api.write("friends/links/\(link.id.socialKey)/", method: "DELETE")
                                            issued = nil
                                            action.version += 1
                                        }
                                    }
                                }
                        } else {
                            Button("Create my QR & link", systemImage: "qrcode") { create(replacing: nil) }
                        }
                    } header: { Text("Your invitation") } footer: {
                        Text("The link lasts 24 hours. Accepting one friend closes it. For privacy, you can only copy the link while this screen stays open.")
                    }
                }.id(action.version)
            }
        }.handling(action).navigationTitle("Add friends")
        .sheet(isPresented: $scanning) { InviteScanner(draft: $draft) }
    }

    private func create(replacing id: UUID?) {
        action.run {
            let data = try await api.write("friends/links/", id.map { ["replace_id":$0.socialKey] } ?? [:])
            let link = try JSONDecoder().decode(FriendInvitation.self, from: data)
            guard FriendInvitation.token(link.url) != nil else { throw URLError(.badServerResponse) }
            issued = link
            action.version += 1
        }
    }
}

private struct InvitationQR: View {
    let text: String
    @State private var image: CGImage?
    var body: some View {
        HStack {
            Spacer()
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable()
                    .scaledToFit().frame(maxWidth: 210)
                    .padding(20).background(.white, in: .rect(cornerRadius: 18))
            }
            Spacer()
        }.task(id: text) {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(text.utf8)
            if let output = filter.outputImage {
                image = CIContext().createCGImage(output, from: output.extent)
            }
        }
    }
}

private struct PendingFriend: View {
    let api: SocialAPI
    let item: FriendConnection
    let action: CommunityAction
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FriendLabel(peer: item.peer)
            if let phrase = item.phrase, !phrase.isEmpty {
                Text("Compare this phrase with your friend").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: phrase).font(.body.monospaced())
            }
            HStack {
                if item.state == "received" {
                    Button("Accept") { respond("accept") }.buttonStyle(.glassProminent)
                    Button("Decline") { respond("decline") }
                } else { Button("Cancel request") { respond("cancel") } }
                Spacer()
                BlockButton(api: api, item: item, action: action) { action.version += 1 }
            }.buttonStyle(.glass).controlSize(.small)
        }
    }

    private func respond(_ verb: String) {
        action.run {
            try await api.write("friends/requests/\(item.id.socialKey)/\(verb)/")
            action.version += 1
        }
    }
}

struct BlockButton: View {
    let api: SocialAPI
    let item: FriendConnection
    let action: CommunityAction
    let done: () -> Void
    @State private var confirm = false
    var body: some View {
        Button("Block", role: .destructive) { confirm = true }
            .confirmationDialog("Remove @\(item.peer.handle) and prevent requests in both directions?",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button("Block", role: .destructive) {
                    action.run {
                        try await api.write("friends/blocks/", ["connection_id":item.id.socialKey])
                        done()
                    }
                }
            }
    }
}

private struct BlockList: View {
    let api: SocialAPI
    private struct Block: Decodable, Identifiable { let id: UUID; let target: FriendIdentity }
    @State private var action = CommunityAction()
    var body: some View {
        AccountContent(load: { try await api.list("friends/blocks/") as [Block] }) { blocks in
            List {
                if blocks.isEmpty { Text("No blocked accounts") }
                ForEach(blocks) { row in
                    HStack {
                        FriendLabel(peer: row.target)
                        Spacer()
                        Button("Unblock") {
                            action.run {
                                try await api.write("friends/blocks/\(row.id.socialKey)/", method: "DELETE")
                                action.version += 1
                            }
                        }.buttonStyle(.glass)
                    }
                }
            }
        }.id(action.version).handling(action).navigationTitle("Blocked")
    }
}
