import SwiftUI

/// Switches the panel between Risk, Parked and Vehicles, and holds the map's locate and
/// search buttons, in a Liquid Glass capsule. It lives in its own layer above the
/// panel (see `RailLayer`): in the panel's bottom-trailing corner on a narrow screen,
/// where it hides while the panel is collapsed, and in the map's bottom-trailing
/// corner on a wide one.
struct PanelRail: View {
    nonisolated static let width: CGFloat = 48
    /// Five 46-point buttons, the divider and its margins, and the padding at the ends.
    nonisolated static let height: CGFloat = 5 * 46 + 9 + 4

    let model: RiskModel
    let panel: PanelModel
    let onLocate: () -> Void

    var body: some View {
        let isFollowing = model.isFollowingLocation && model.location.authorization == .allowed
        let isParked = model.parking.session != nil
        let hasVehicles = !model.garage.vehicles.isEmpty
        let isOwed = model.garage.totals.balanceCents > 0
        VStack(spacing: 0) {
            sectionButton(.risk, symbol: "gauge.with.dots.needle.33percent", label: "Ticket risk")
            sectionButton(.parked, symbol: isParked ? "car.fill" : "car", label: "Parked")
                .overlay(alignment: .topTrailing) {
                    // A running session shows on the rail from anywhere.
                    if isParked, panel.section != .parked {
                        Circle()
                            .fill(.tint)
                            .frame(width: 8, height: 8)
                            .padding(.top, 9)
                            .padding(.trailing, 9)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            sectionButton(.vehicles, symbol: hasVehicles ? "licenseplate.fill" : "licenseplate", label: "Vehicles")
                .overlay(alignment: .topTrailing) {
                    // Money owed on a saved vehicle shows on the rail from anywhere.
                    if isOwed, panel.section != .vehicles {
                        Circle()
                            .fill(RiskLevel.moderate.color)
                            .frame(width: 8, height: 8)
                            .padding(.top, 9)
                            .padding(.trailing, 9)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .accessibilityValue(isOwed ? Text("Balance owed") : Text(verbatim: ""))
            Divider()
                .frame(width: Self.width - 22)
                .padding(.vertical, 4)
            iconButton(isFollowing ? "location.fill" : "location", label: "Use my location", tinted: isFollowing, action: onLocate)
            iconButton("magnifyingglass", label: "Search streets", tinted: false) { panel.openSearch() }
        }
        .padding(.vertical, 2)
        .frame(width: Self.width)
        .animation(.smooth(duration: 0.3), value: isParked)
        .animation(.smooth(duration: 0.3), value: isOwed)
        // The chosen page's icon lights up; the pages themselves swap at once.
        .animation(.smooth(duration: 0.25), value: panel.section)
        .glassEffect(.regular.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: panel.section)
    }

    private func sectionButton(_ section: PanelModel.Section, symbol: String, label: LocalizedStringKey) -> some View {
        let isSelected = panel.section == section
        return Button {
            panel.showSection(section)
            // Make room to compare saved vehicles as soon as the list opens.
            if section == .vehicles, panel.vehiclePage == .list, model.garage.vehicles.count > 1 {
                panel.size = .full
            }
        } label: {
            // The chosen page's icon lights up in the tint, with a soft glow of it.
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .shadow(color: .accentColor.opacity(isSelected ? 0.55 : 0), radius: 3)
                .shadow(color: .accentColor.opacity(isSelected ? 0.35 : 0), radius: 9)
                .frame(width: Self.width, height: 46)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func iconButton(_ symbol: String, label: LocalizedStringKey, tinted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.width, height: 46)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
