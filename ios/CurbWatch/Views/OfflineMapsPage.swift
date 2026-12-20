import SwiftUI

struct OfflineMapsPage: View {
    let maps: OfflineMaps
    @State private var confirmRemoval = false

    var body: some View {
        List {
            Section {
                Button(maps.requested ? "Check for updates" : "Download all maps") {
                    Task { await maps.sync(manual: true) }
                }.disabled(maps.busy)
                if maps.busy { ProgressView() }
                if !maps.status.isEmpty { Text(maps.status) }
                LabeledContent("Remaining download", value: bytes(maps.remaining))
                if let checked = maps.checked { LabeledContent("Last checked", value: checked.formatted()) }
            } footer: {
                Text("Downloads include street lines, labels and ticket history where available. Updates run automatically when connected, including on cellular. Stay signed in to use saved maps. Apple Maps backgrounds and address search may still require internet.")
            }
            Section("Cities · \(maps.installed.count) of \(maps.cities.count)") {
                ForEach(maps.cities) { city in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(city.header.city).font(.headline)
                        if let copy = maps.installed[city.code], let date = copy.saved {
                            Text("Saved \(date.formatted()) · Data through \(copy.header.coverageEnd)")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("Pending").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if maps.requested {
                Button("Free up map storage", role: .destructive) { confirmRemoval = true }
                    .disabled(maps.busy)
                    .confirmationDialog("Remove all downloaded maps and stop automatic updates? Saved parking records will stay.", isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button("Remove maps", role: .destructive) { Task { await maps.remove() } }
                    }
            }
        }
        .navigationTitle("Offline maps")
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
