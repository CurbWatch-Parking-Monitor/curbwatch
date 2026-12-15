import SwiftUI
import UIKit

/// The Add Vehicle form: a plate typed or scanned
/// (checked as you type and drawn as you type it), an optional name, the plate's state (New
/// York unless you choose another), then a ticket check with Syracuse before it can be saved.
///
/// The draft lives in the page's navigation value, so it survives a trip to the scanner and a
/// switch to another section.
struct AddVehiclePage: View {
    let model: RiskModel
    let panel: PanelModel
    @Bindable var draft: VehicleDraft
    let obstruction: PanelObstruction

    private enum Field { case plate, name }
    @FocusState private var focus: Field?
    @State private var saveError: String?
    @State private var saves = 0
    @State private var saveFailures = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accountSave: Bool {
        #if DEBUG
        if VehiclesDemo.page != nil { return false }
        #endif
        return true
    }

    var body: some View {
        PanelPage(obstruction: obstruction, headerVerticalInset: PanelMetrics.inset) {
            VehicleSubpageHeader(
                title: Text("Add a Vehicle"),
                subtitle: Text("Checked with Syracuse before saving"),
                onBack: { panel.showVehicles(.list) }
            )
        } content: {
            VStack(alignment: .leading, spacing: 18) {
                preview
                fields
                checkResult
                buttons
                if accountSave {
                    if model.garage.vehicles.count >= VehicleStore.garageLimit {
                        VehicleFootnote(Text(verbatim: VehicleStoreError.garageFull.message))
                    } else {
                        VehicleFootnote("Only check vehicles you own or have permission to manage. You can monitor five plates. Add up to three per hour and five in 24 hours. Re-adding a plate after stopping all checks counts again.")
                    }
                } else {
                    VehicleFootnote("Demo vehicles are temporary.")
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3), value: draft.check)
        }
        .disabled(draft.saving)
        .sensoryFeedback(.success, trigger: saves)
        .sensoryFeedback(.error, trigger: saveFailures)
        // Typing needs the room: focusing a field takes the panel to full height, and pulling
        // the panel back down puts the keyboard away.
        .onChange(of: focus) { _, field in
            if field != nil { panel.size = .full }
        }
        .onChange(of: panel.size) { _, size in
            if size != .full { focus = nil }
        }
        .onAppear(perform: tidyPlate)
        // Closed (Back, the back swipe, or saved): a lookup still waiting its turn is dropped
        // before it reaches the city's site. Going to the scanner or another section keeps it.
        .onDisappear {
            if !panel.vehiclePage.holds(draft) { draft.cancelCheck() }
        }
        .onChange(of: draft.plateText) {
            tidyPlate()
            saveError = nil
        }
        // VoiceOver hears how the check went; the button it was on has been replaced.
        .onChange(of: draft.check) { old, new in
            guard old == .checking, let text = Self.announcement(for: new) else { return }
            announceForVoiceOver(text)
        }
        .onChange(of: draft.nickname) { _, name in
            if name.count > Vehicle.maxNicknameLength { draft.nickname = String(name.prefix(Vehicle.maxNicknameLength)) }
        }
    }

    // MARK: Plate preview

    /// The plate as it will be saved, drawn as you type it.
    private var preview: some View {
        let saved = draft.normalizedPlate
        let shown = saved ?? (draft.plateText.isEmpty ? "ABC1234" : String(PlateText.normalize(draft.plateText).prefix(PlateText.maxLength)))
        return PlateCard(plate: shown, state: draft.state)
            .frame(maxWidth: 240)
            .opacity(saved == nil ? 0.45 : 1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .accessibilityHidden(saved == nil)
            .animation(.smooth(duration: 0.2), value: saved == nil)
    }

    // MARK: Fields

    private var fields: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel("License plate")
                HStack(spacing: 8) {
                    TextField("ABC1234", text: $draft.plateText)
                        .font(.title3.monospaced().weight(.semibold))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .submitLabel(.search)
                        .focused($focus, equals: .plate)
                        .onSubmit(runCheck)
                        .accessibilityLabel(Text("License plate"))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(VehicleStyle.field, in: .rect(cornerRadius: 14))
                    CircleIconButton(symbol: "camera.viewfinder", label: "Scan a plate") {
                        focus = nil
                        // The camera needs the room, and only runs at full height.
                        panel.size = .full
                        panel.showVehicles(.scan(draft))
                    }
                }
                plateHint
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel("Name (optional)")
                TextField("e.g. My daily driver", text: $draft.nickname)
                    .textInputAutocapitalization(.sentences)
                    .submitLabel(.done)
                    .focused($focus, equals: .name)
                    .accessibilityLabel(Text("Name, optional"))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(VehicleStyle.field, in: .rect(cornerRadius: 14))
            }
            VStack(alignment: .leading, spacing: 6) {
                registrationRow("Plate state", selection: draft.state?.code ?? "",
                                options: accountSave ? RegistrationMenu.states : RegistrationMenu.optionalStates) {
                    draft.state = PlateState(code: $0)
                }
                Text("Syracuse searches by plate number only.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if accountSave {
                registrationRow("License type", selection: draft.licenseType, options: RegistrationMenu.licenses) {
                    draft.licenseType = $0
                }
                Text("Use the license type on your registration.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color.panelCard, in: .rect(cornerRadius: 22))
    }

    private func registrationRow(_ title: LocalizedStringResource, selection: String,
                                 options: [RegistrationMenu.Option], choose: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            RegistrationMenu(label: String(localized: title), selection: selection, options: options, choose: choose)
                .frame(minHeight: 44)
        }
    }

    /// The plate rule's message once something invalid is typed, a reminder after a scan, or
    /// the usual hint.
    @ViewBuilder
    private var plateHint: some View {
        Group {
            if let problem = draft.plateProblem {
                Label {
                    Text(verbatim: problem)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill")
                }
                .foregroundStyle(VehicleStyle.owedInk)
            } else if draft.filledFromScan {
                Label("Compare this with the plate. Check O and 0, I and 1, B and 8 carefully.", systemImage: "eye")
                    .foregroundStyle(VehicleStyle.warningInk)
            } else {
                Text("Letters and numbers. Spaces and dashes are handled for you.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: Check result

    @ViewBuilder
    private var checkResult: some View {
        switch draft.check {
        case .notChecked:
            EmptyView()
        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking with Syracuse…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        case .checked(let lookup):
            LookupResult(lookup: lookup, confirmed: $draft.confirmedNoTickets)
                .transition(.opacity)
        case .failed(let message):
            ResultCard(symbol: "exclamationmark.triangle.fill", color: VehicleStyle.warningInk) {
                Text(verbatim: message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .transition(.opacity)
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .checked = draft.check {
                if accountSave {
                    Toggle("Monitoring notifications", isOn: $draft.notificationsEnabled)
                        .disabled(draft.saving)
                    if draft.notificationsEnabled { TicketPushControls(showTest: false) }
                    PrimaryButton(title: draft.saving ? "Saving…" : "Save and Monitor", symbol: "checkmark", action: save)
                        .disabled(!draft.canSave || draft.state == nil || AccountSession.shared.user == nil
                                  || model.garage.vehicles.count >= VehicleStore.garageLimit)
                    if AccountSession.shared.user == nil {
                        Text("Reconnect to your account to save and monitor this plate.").font(.footnote)
                    }
                } else {
                    PrimaryButton(title: "Save Vehicle", symbol: "checkmark", action: save)
                        .disabled(!draft.canSave)
                }
                SecondaryButton(title: "Check Again", action: runCheck)
                    .disabled(!draft.canCheck)
            } else if draft.check == .checking {
                PrimaryButton(title: "Checking with Syracuse…", symbol: "magnifyingglass") {}
                    .disabled(true)
            } else {
                PrimaryButton(title: "Check for Tickets", symbol: "magnifyingglass", action: runCheck)
                    .disabled(!draft.canCheck)
            }
            if let saveError {
                Label {
                    Text(verbatim: saveError)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(VehicleStyle.owedInk)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What VoiceOver says when a check finishes: the tickets found, that a plate with none
    /// needs confirming before it can be saved, or why the check failed.
    static func announcement(for check: VehicleDraft.Check) -> String? {
        switch check {
        case .notChecked, .checking:
            return nil
        case .checked(let lookup):
            guard lookup.foundTickets else {
                return String(localized: "No tickets found for \(lookup.plate). To save it, confirm you checked the plate text.")
            }
            let owed = VehicleFormat.money(cents: lookup.summary.balanceCents)
            let found = AttributedString(localized: "^[\(lookup.tickets.count) ticket](inflect: true) found for \(lookup.plate), \(owed) owed.")
            return String(found.characters)
        case .failed(let message):
            return message
        }
    }

    /// Capitals as you type, and no longer than the plate rule reads. Also tidies a plate the
    /// draft arrived with.
    private func tidyPlate() {
        let text = draft.plateText
        let upper = text.uppercased()
        let capped = upper.unicodeScalars.count > PlateText.maxRawLength
            ? String(String.UnicodeScalarView(upper.unicodeScalars.prefix(PlateText.maxRawLength)))
            : upper
        if capped != text { draft.plateText = capped }
    }

    /// Looks the plate up in a task the draft keeps: it ignores an answer for text that has
    /// since changed, and editing the plate or closing the form cancels a lookup still queued.
    private func runCheck() {
        guard draft.canCheck else { return }
        focus = nil
        saveError = nil
        draft.startCheck(in: model.garage)
    }

    private func save() {
        guard !draft.saving else { return }
        saveError = nil
        if accountSave {
            guard let owner = AccountSession.shared.user?.id else { return }
            Task { @MainActor in
                do {
                    let vehicle = try await draft.saveAndMonitor(in: model.garage) { registration in
                        try await AccountSession.shared.monitorGaragePlate(registration, owner: owner)
                    }
                    didSave(vehicle)
                } catch {
                    showFailure(error)
                }
            }
        } else {
            do { didSave(try draft.save(in: model.garage)) }
            catch { showFailure(error) }
        }
    }

    private func didSave(_ vehicle: Vehicle) {
        guard panel.section == .vehicles, panel.vehiclePage.holds(draft) else { return }
        saves += 1
        announceForVoiceOver(String(localized: "\(vehicle.plate) saved."))
        panel.showVehicles(.list)
    }

    private func showFailure(_ error: any Error) {
        saveError = error.localizedDescription
        saveFailures += 1
        announceForVoiceOver(error.localizedDescription)
    }
}

/// A field's label above it.
private struct FieldLabel: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// What the city's site said about a new plate.
private struct LookupResult: View {
    let lookup: PlateLookup
    @Binding var confirmed: Bool

    var body: some View {
        if lookup.foundTickets {
            let summary = lookup.summary
            ResultCard(symbol: "checkmark.circle.fill", color: VehicleStyle.paidInk) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("**^[\(lookup.tickets.count) ticket](inflect: true) found for \(lookup.plate)**")
                        .font(.subheadline)
                    Text("\(VehicleFormat.money(cents: summary.balanceCents)) owed. They'll be saved with this vehicle.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(newestThree, id: \.number) { ticket in
                        Text(verbatim: "\(VehicleText.location(ticket.locationName)) · \(ticket.issuedAt.map(VehicleFormat.day) ?? VehicleFormat.issued(nil))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        } else {
            ResultCard(symbol: "exclamationmark.triangle.fill", color: VehicleStyle.warningInk) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("**No tickets found for \(lookup.plate)**")
                        .font(.subheadline)
                    Text("A plate with no tickets can still be right. A ticket search doesn't verify a registration, so check the text before saving.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle(isOn: $confirmed) {
                        Text("I checked the plate text and want to save it anyway.")
                            .font(.footnote.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .sensoryFeedback(.selection, trigger: confirmed)
                }
            }
        }
    }

    private var newestThree: [PortalTicket] {
        let seen = lookup.checkedAt
        return Array(lookup.tickets.map { SavedTicket($0, seenAt: seen) }.sorted(by: SavedTicket.listOrder).prefix(3).map(\.record))
    }
}

/// An icon beside a short result, on a rounded card.
private struct ResultCard<Content: View>: View {
    let symbol: String
    let color: Color
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 28)
                .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color.panelCard, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
    }
}

/// Keep the attached system menu alive across unrelated SwiftUI updates.
/// Replacing a presented menu would scroll it back to its checked action.
struct RegistrationMenu: UIViewRepresentable {
    struct Option: Equatable {
        let code: String
        let title: String
    }

    static let states = PlateState.byName.map { Option(code: $0.code, title: "\($0.name) (\($0.code))") }
    static let optionalStates = [Option(code: "", title: String(localized: "Not set"))] + states
    static let licenses = NYCTicketServices.types.map {
        Option(code: $0, title: $0 == "PAS" ? "PAS · Passenger" : $0 == "COM" ? "COM · Commercial" : $0)
    }

    let label: String
    let selection: String
    let options: [Option]
    let choose: (String) -> Void

    @MainActor final class Coordinator {
        var selection: String?
        var options: [Option] = []
        var choose: ((String) -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(configuration: .glass())
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.isEnabled = context.environment.isEnabled
        button.accessibilityLabel = label
        configure(button, coordinator: context.coordinator)
    }

    func configure(_ button: UIButton, coordinator: Coordinator) {
        coordinator.choose = choose
        guard coordinator.selection != selection || coordinator.options != options else { return }
        coordinator.selection = selection
        coordinator.options = options
        let title = options.first { $0.code == selection }?.title ?? selection
        var style = UIButton.Configuration.glass()
        style.title = title
        style.titleLineBreakMode = .byTruncatingTail
        style.image = UIImage(systemName: "chevron.up.chevron.down")
        style.preferredSymbolConfigurationForImage = .init(textStyle: .caption1)
        style.imagePlacement = .trailing
        style.imagePadding = 6
        style.buttonSize = .small
        style.cornerStyle = .capsule
        button.configuration = style
        button.accessibilityValue = title
        button.menu = UIMenu(options: .singleSelection, children: options.map { option in
            UIAction(title: option.title, state: selection == option.code ? .on : .off) { [weak coordinator] _ in
                coordinator?.choose?(option.code)
            }
        })
    }
}
