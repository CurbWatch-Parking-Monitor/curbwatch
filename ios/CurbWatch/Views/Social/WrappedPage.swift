import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ParkingReceipt: Decodable {
    struct Totals: Decodable {
        let tickets, fines_cents, payments_cents, longest_streak_days, worst_month: Int?
        let partial: Bool
        let common_category: String?
        let awards: [String]?
    }
    let year: Int
    let summary: Totals
    let start, end, version, svg: String
    let approvals, required: Int?
    let approved_by_me, show_handle, show_percentage: Bool?

    var canExportGroup: Bool {
        guard let required, required > 0 else { return false }
        return approved_by_me == true && approvals == required
    }

    var aspectRatio: CGFloat {
        guard let match = svg.firstMatch(of: /viewBox="0 0 ([0-9]+) ([0-9]+)"/),
              let width = Double(match.1), let height = Double(match.2),
              width > 0, height > 0 else { return 1 }
        return max(0.2, min(3, width / height))
    }
}

struct WrappedPage: View {
    let api: SocialAPI
    var group: FriendGroup? = nil
    private static var currentYear: Int { FriendChallenge.eastern.component(.year, from: .now) }
    @State private var year = Self.currentYear
    @State private var action = CommunityAction()
    @State private var share: ReceiptExport?

    private var path: String { (group?.path ?? "friends/") + "wrapped/\(year)/" }

    var body: some View {
        List {
            Section {
                Picker("Parking year", selection: $year) {
                    ForEach((1900...Self.currentYear).reversed(), id: \.self) { value in
                        Text(verbatim: String(value)).tag(value)
                    }
                }
                if group == nil {
                    NavigationLink("Vehicles for stats") { SourceSelection(api: api) }
                }
            }
            AccountContent(load: {
                let receipt: ParkingReceipt = try await api.get(path)
                let roster: FriendGroup? = if let group { try await api.get(group.path) } else { nil }
                return (receipt, roster)
            }) { response in
                let receipt = response.0
                if let roster = response.1 {
                    Section("Group members") {
                        ForEach(roster.members) { member in FriendLabel(peer: member.profile) }
                    }
                }
                Section {
                    ReceiptImage(svg: receipt.svg)
                        .id(receipt.version)
                        .aspectRatio(receipt.aspectRatio, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 18))
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                        .accessibilityHidden(true)
                } footer: {
                    if receipt.summary.partial {
                        Text("Partial records. Missing reports can leave totals incomplete. A zero doesn’t establish a ticket-free year.")
                    }
                }
                ReceiptFigures(receipt: receipt)
                if group != nil {
                    ReceiptConsent(api: api, path: path, receipt: receipt, action: action)
                        .id(receipt.version)
                }
                Section {
                    Button {
                        let endpoint = path
                        action.run {
                            do {
                                let data = try await api.write(endpoint + "export/", ["version":receipt.version])
                                guard data == Data(receipt.svg.utf8), endpoint == path else { throw URLError(.badServerResponse) }
                                share = ReceiptExport(data: data, year: receipt.year)
                            } catch {
                                action.version += 1
                                throw error
                            }
                        }
                    } label: {
                        CommunityCapsule(title: "Share receipt", indicator: "square.and.arrow.up") {
                            WrappedReceipt()
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .disabled(group != nil && !receipt.canExportGroup)
                    .listRowBackground(Color.clear)
                }
            }.id("\(year)-\(action.version)")
        }
        .refreshable { action.version += 1 }
        .handling(action)
        .sheet(item: $share) { ReceiptShareSheet(item: $0) }
        .navigationTitle(group == nil ? "Wrapped" : "Group Wrapped")
    }
}

private struct ReceiptFigures: View {
    let receipt: ParkingReceipt
    var body: some View {
        let figures = receipt.summary
        Section {
            if let count = figures.tickets { LabeledContent("Tickets issued", value: count.formatted()) }
            if let fines = figures.fines_cents { LabeledContent("Base fines", value: socialMoney(fines)) }
            if let paid = figures.payments_cents { LabeledContent("Reported payments", value: socialMoney(paid)) }
            if let days = figures.longest_streak_days { LabeledContent("Longest streak", value: String(localized: "\(days) days")) }
            if let month = figures.worst_month, (1...12).contains(month) {
                LabeledContent("Most tickets", value: FriendChallenge.eastern.monthSymbols[month - 1])
            }
            if let category = figures.common_category {
                LabeledContent("Top category", value: category.replacingOccurrences(of: "_", with: " ").capitalized)
            }
            ForEach(figures.awards ?? [], id: \.self) { award in
                Label(award.replacingOccurrences(of: "_", with: " ").capitalized, systemImage: "medal.fill")
            }
        } header: { Text(verbatim: "\(receipt.start) – \(receipt.end)") }
    }
}

private struct ReceiptConsent: View {
    let api: SocialAPI
    let path: String
    let receipt: ParkingReceipt
    let action: CommunityAction

    var body: some View {
        Section {
            Button(receipt.show_handle == true ? "Hide my handle" : "Include my handle") {
                update(handle: receipt.show_handle != true, percentage: receipt.show_percentage == true)
            }
            Button(receipt.show_percentage == true ? "Hide my percentage" : "Include my percentage") {
                update(handle: receipt.show_handle == true, percentage: receipt.show_percentage != true)
            }
            if receipt.approved_by_me == true {
                Button("Withdraw approval", role: .destructive) { change("approval/", method: "DELETE", fields: [:]) }
            } else {
                Button("Approve this image for sharing") { change("approval/", method: "POST", fields: ["version":receipt.version]) }
            }
        } header: { Text("\(receipt.approvals ?? 0) of \(receipt.required ?? 0) approved") }
        footer: { Text("Anyone in this group can export after everyone approves this exact image. Changes reset approvals. Pull down to refresh.") }
    }

    private func update(handle: Bool, percentage: Bool) {
        change("attribution/", method: "PUT", fields: ["version":receipt.version, "show_handle":handle, "show_percentage":percentage])
    }

    private func change(_ route: String, method: String, fields: [String:Any]) {
        action.run {
            defer { action.version += 1 }
            try await api.write(path + route, fields, method: method)
        }
    }
}

/// Render the exact preview as a passive image. No remote resources, script,
/// active SVG document, persistent website data or custom URL schemes.
private struct ReceiptImage: UIViewRepresentable {
    let svg: String
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isUserInteractionEnabled = false
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        let encoded = Data(svg.utf8).base64EncodedString()
        view.loadHTMLString("""
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <style>body{margin:0}img{width:100%;display:block}</style><img src="data:image/svg+xml;base64,\(encoded)">
            """, baseURL: nil)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

private final class ReceiptExport: NSObject, Identifiable, UIActivityItemSource {
    let data: Data
    let year: Int
    init(data: Data, year: Int) { self.data = data; self.year = year }
    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { data }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { data }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String { UTType.svg.identifier }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String { "CurbWatch Wrapped \(year)" }
}

private struct ReceiptShareSheet: UIViewControllerRepresentable {
    let item: ReceiptExport
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
