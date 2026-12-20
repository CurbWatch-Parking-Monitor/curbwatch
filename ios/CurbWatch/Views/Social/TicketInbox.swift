import SwiftUI

struct TicketInboxLink: View {
    let panel: PanelModel

    var body: some View {
        Button {
            panel.community = .inbox
        } label: {
            CommunityCapsule(title: "Ticket inbox") { TicketTray() }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }
}

/// A miniature version of the gold citation on the risk page.
private struct TicketTray: View {
    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 4)
                .fill(.indigo.gradient)
                .frame(width: 24, height: 15)
            VStack(alignment: .leading, spacing: 2) {
                Capsule().frame(width: 10, height: 2)
                Capsule().frame(width: 7, height: 1)
            }
            .foregroundStyle(.black.opacity(0.65))
            .padding(.top, 4)
            .frame(width: 16, height: 19, alignment: .top)
            .background(.yellow.gradient, in: .rect(cornerRadius: 2))
            .rotationEffect(.degrees(-10))
            .offset(y: -5)
            RoundedRectangle(cornerRadius: 3)
                .subtracting(Capsule().size(width: 10, height: 6).offset(x: 8, y: -3))
                .fill(.blue.gradient)
                .frame(width: 26, height: 11)
        }
        .frame(width: 26, height: 26, alignment: .bottom)
    }
}

struct TicketInbox: View {
    let api: SocialAPI
    @State private var page = 1
    @State private var action = CommunityAction()

    var body: some View {
        AccountContent(load: {
            try await api.get("notifications/", query: [.init(name: "page", value: "\(page)")]) as AccountPage<TicketNotice>
        }) { batch in
            List {
                if batch.results.isEmpty {
                    ContentUnavailableView("No alerts yet", systemImage: "tray",
                                           description: Text("New tickets and changes will appear here after your first check."))
                }
                ForEach(batch.results) { item in
                    NavigationLink {
                        TicketNoticeDetail(api: api, notice: item)
                    } label: {
                        HStack {
                            Circle().fill(.tint).frame(width: 8, height: 8).opacity(item.read_at == nil ? 1 : 0)
                            VStack(alignment: .leading) {
                                Text(item.event == "new" ? "New ticket" : "Ticket updated")
                                    .fontWeight(item.read_at == nil ? .semibold : .regular)
                                Text(verbatim: NYCTicketServices.timestamp(item.created_at))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityValue(item.read_at == nil ? "Unread" : "Read")
                    }
                    .swipeActions {
                        if item.read_at == nil {
                            Button("Mark read", systemImage: "envelope.open") {
                                action.run {
                                    try await api.write("notifications/\(item.id)/read/")
                                    action.version += 1
                                }
                            }.tint(.teal)
                        }
                    }
                }
                if page > 1 || batch.next != nil {
                    HStack {
                        Button("Newer") { page -= 1 }.disabled(page == 1)
                        Spacer()
                        Button("Older") { page += 1 }.disabled(batch.next == nil)
                    }.buttonStyle(.borderless)
                }
            }.refreshable { action.version += 1 }
        }
        .id("\(page)-\(action.version)")
        .handling(action)
        .navigationTitle("Ticket inbox")
    }
}

private struct TicketNoticeDetail: View {
    let api: SocialAPI
    let notice: TicketNotice
    private struct Details {
        let number: String
        let fields: MonitoredTicket.Details
        let vehicle: String?
    }

    private func lookup() async throws -> Details {
        // Resolve the ticket ID, which is internal and isn't a citation number.
        var page = 1
        while true {
            let batch: AccountPage<MonitoredTicket> = try await api.get("tickets/", query: [.init(name: "page", value: "\(page)")])
            if let ticket = batch.results.first(where: { $0.id == notice.ticket }) {
                let vehicles: [MonitoredVehicle] = try await api.list("vehicles/")
                if notice.read_at == nil { try await api.write("notifications/\(notice.id)/read/") }
                return Details(number: ticket.number, fields: ticket.details,
                               vehicle: vehicles.first { $0.id == ticket.vehicle }?.label)
            }
            guard batch.next != nil, !batch.results.isEmpty else { throw URLError(.resourceUnavailable) }
            page += 1
        }
    }

    var body: some View {
        AccountContent(load: lookup) { info in
            List {
                Section {
                    Text(verbatim: info.fields.description).font(.title3.bold())
                    if let vehicle = info.vehicle { Text(verbatim: vehicle).foregroundStyle(.secondary) }
                    LabeledContent("Ticket", value: info.number)
                    LabeledContent("Status", value: info.fields.status)
                    if let date = info.fields.issue_day ?? info.fields.issued_on {
                        LabeledContent("Issued", value: date)
                    }
                    if let cents = info.fields.balance_cents {
                        LabeledContent("Reported balance", value: socialMoney(cents))
                    }
                } footer: { Text("These are the latest details on file. They may have changed since this alert.") }
            }
        }.navigationTitle("Ticket details")
    }
}
