import SwiftUI

enum CommunityPage: String, Identifiable {
    case friends, wrapped, buddy, inbox
    var id: String { rawValue }
}

/// A single presentation for secondary account tools. The same panel and
/// detent are waiting underneath when the driver returns to the map.
struct CommunitySheet: View {
    let page: CommunityPage
    let api: SocialAPI
    let parking: ParkingStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .friends: FriendsHome(api: api, parking: parking)
                case .wrapped: WrappedPage(api: api)
                case .buddy: BuddyPage(api: api, parking: parking)
                case .inbox: TicketInbox(api: api)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

struct CommunityTile: View {
    let title: LocalizedStringKey
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                Text(title).font(.subheadline.bold()).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(tint.opacity(0.09), in: .rect(cornerRadius: 18))
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(PosterPress())
    }
}

struct CommunityBanner: View {
    let symbol: String
    let title: String
    let subtitle: String
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title).font(.system(.title2, design: .rounded, weight: .bold))
                Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.9))
            }
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.mint).accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.08, green: 0.16, blue: 0.28),
                                            Color(red: 0.13, green: 0.32, blue: 0.4)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 22))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}

struct FriendLabel: View {
    let peer: FriendIdentity
    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: String((peer.display_name.isEmpty ? peer.handle : peer.display_name).prefix(1)).uppercased())
                .font(.headline).foregroundStyle(.teal).frame(width: 38, height: 38)
                .background(.teal.opacity(0.12), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if !peer.display_name.isEmpty { Text(verbatim: peer.display_name).font(.headline) }
                // Let a long handle break at an underscore before the system
                // inserts a hyphen that could be mistaken for part of the name.
                Text(verbatim: "@" + peer.handle.replacingOccurrences(of: "_", with: "_\u{200B}"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(verbatim: "@" + peer.handle))
            }
        }.accessibilityElement(children: .combine)
    }
}

/// Values live only while this screen is mounted. Loads are cancelled when
/// navigating away. A refresh never leaves stale grants visible on failure.
struct AccountContent<Value, Content: View>: View {
    let poll: Bool
    let load: @MainActor () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @Environment(\.scenePhase) private var phase
    @State private var value: Value?
    @State private var error: String?
    @State private var generation = 0

    init(poll: Bool = false, load: @escaping @MainActor () async throws -> Value,
         @ViewBuilder content: @escaping (Value) -> Content) {
        self.poll = poll
        self.load = load
        self.content = content
    }

    var body: some View {
        Group {
            if let value { content(value) }
            else if let error {
                ContentUnavailableView {
                    Label("Couldn’t load", systemImage: "arrow.triangle.2.circlepath")
                } description: { Text(verbatim: error) } actions: {
                    Button("Try again") { generation += 1 }.buttonStyle(.glass)
                }
            } else { ProgressView() }
        }
        .task(id: phase == .active ? generation : nil) {
            guard phase == .active else { return }
            repeat {
                do {
                    let updated = try await load()
                    try Task.checkCancellation()
                    value = updated
                    error = nil
                    if !poll { return }
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled else { return }
                    value = nil
                    self.error = socialFailure(error)
                    return
                }
            } while !Task.isCancelled
        }
    }
}

func socialFailure(_ error: Error) -> String {
    if let failure = error as? MobileAPI.Failure {
        switch failure.status {
        case 404: return String(localized: "This item is no longer available.")
        case 409: return String(localized: "Something changed. Refresh and review the latest details before trying again.")
        case 429:
            let seconds = Int(max(1, min(86_400, failure.retryAfter ?? 60)).rounded(.up))
            return String(localized: "Please wait \(seconds) seconds before trying again.")
        default: break
        }
    }
    return error.localizedDescription
}

/// Prevent repeated taps from sending duplicate approvals or invitations.
@MainActor @Observable
final class CommunityAction {
    private(set) var busy = false
    var error: String?
    var version = 0

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await work() }
            catch is CancellationError { }
            catch {
                if let failure = error as? MobileAPI.Failure, [404, 409].contains(failure.status) {
                    version += 1
                }
                self.error = socialFailure(error)
            }
        }
    }
}

extension View {
    func handling(_ action: CommunityAction) -> some View {
        disabled(action.busy)
            .overlay { if action.busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
            .alert("Couldn’t finish", isPresented: Binding(get: { action.error != nil }, set: {
                if !$0 { action.error = nil }
            })) { Button("OK", role: .cancel) {} } message: { Text(verbatim: action.error ?? "") }
    }
}
