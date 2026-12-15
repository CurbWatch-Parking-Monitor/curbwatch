import SwiftUI
import UIKit

/// The Add Vehicle form: a plate typed or scanned
/// (checked as you type and drawn as you type it), an optional name, the plate's state (New
/// York unless you choose another), then consent to recurring checks.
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
                subtitle: Text("Save to start automatic ticket checks"),
                onBack: { panel.showVehicles(.list) }
            )
        } content: {
            VStack(alignment: .leading, spacing: 18) {
                preview
                fields
                buttons
                if accountSave {
                    if model.garage.vehicles.count >= VehicleStore.garageLimit {
                        VehicleFootnote(Text(verbatim: VehicleStoreError.garageFull.message))
                    } else {
                        VehicleFootnote("Only monitor vehicles you own or have permission to manage. Saving starts checks in current and future supported locations. Agencies that require separate permission are excluded. When enabled, Montgomery County and BuffaloNYBillPay receive your plate and state. You can monitor five plates. Add up to three per hour and five in 24 hours. Re-adding a plate after stopping all checks counts again.")
                    }
                } else {
                    VehicleFootnote("Demo vehicles are temporary.")
                }
            }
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
        .onChange(of: draft.plateText) {
            tidyPlate()
            saveError = nil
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
                        .submitLabel(.done)
                        .focused($focus, equals: .plate)
                        .onSubmit { focus = nil }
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

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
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
            guard let plate = draft.normalizedPlate else { return }
            do {
                let vehicle = try model.garage.addEnrolled(plate, kind: .car, nickname: draft.nickname, state: draft.state)
                didSave(vehicle)
                Task { _ = await model.garage.refresh(vehicle.id) }
            } catch { showFailure(error) }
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
