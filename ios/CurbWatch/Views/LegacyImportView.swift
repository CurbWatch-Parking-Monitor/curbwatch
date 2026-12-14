import SwiftUI

struct LegacyImportView: View {
    @Bindable var review: LegacyImport
    let model: RiskModel
    @Environment(AccountSession.self) private var account

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Earlier versions saved data on this iPhone. Select only your records to move into the account below.")
                    Text(verbatim: account.user?.email ?? "").font(.headline)
                }
                ForEach($review.cars) { $item in
                    Section {
                        Toggle(isOn: $item.selected) {
                            Text(verbatim: item.entry.vehicle.plate)
                            if let name = item.entry.vehicle.nickname { Text(verbatim: name) }
                        }
                        if item.selected {
                            Picker("Plate state", selection: $item.state) {
                                Text("Choose state").tag(PlateState?.none)
                                ForEach(PlateState.byName) { state in
                                    Text(verbatim: state.name).tag(Optional(state))
                                }
                            }
                            Picker("NYC license type", selection: $item.license) {
                                ForEach(NYCTicketServices.types, id: \.self) { code in
                                    Text(code == "PAS" ? "PAS · Passenger" : code).tag(code)
                                }
                            }
                        }
                    }
                }
                Section {
                    if review.stayCount > 0 {
                        Toggle("Import parking history (\(review.stayCount)), including locations and times", isOn: $review.includeHistory)
                    }
                    if review.oldProfile != nil {
                        Toggle("Replace my account profile with the earlier profile", isOn: $review.includeProfile)
                    }
                    if review.hasPreferences {
                        Toggle("Use earlier settings", isOn: $review.includePreferences)
                    }
                }
                Section {
                    if let error = review.error { Text(error).foregroundStyle(.red) }
                    if review.importing {
                        ProgressView("Saving to your account")
                    } else {
                        Button("Import and monitor") { finish(importing: true) }.disabled(!review.canImport)
                        Button("Skip for now") { finish(importing: false) }
                    }
                } header: {
                    Text("Confirm your vehicles")
                } footer: {
                    Text("Importing saves your selected plates and tickets and starts recurring checks in Syracuse, New York City and Washington, DC. Verify each state and license type. Confirmed records leave the old shared storage. Imported parking stays also have a copy on this iPhone under your account.")
                }
            }
            .disabled(review.importing)
            .navigationTitle("Review earlier data")
        }
    }

    private func finish(importing: Bool) {
        Task {
            if importing {
                guard await review.transfer() else { return }
            }
            guard model.review === review else { return }
            model.review = nil
            await model.reloadAccount()
        }
    }
}
