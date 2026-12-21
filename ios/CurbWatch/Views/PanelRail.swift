import SwiftUI
import UIKit

/// Search uses the existing street stack, including its back gesture.
enum PanelTab: Int, CaseIterable {
    case risk, parked, vehicles, discover, search

    @MainActor init(panel: PanelModel) {
        switch panel.section {
        case .risk: self = panel.page == .home ? .risk : .search
        case .parked: self = .parked
        case .vehicles: self = .vehicles
        case .discover: self = .discover
        }
    }

    @MainActor func open(in panel: PanelModel, carCount: Int) {
        if panel.size == .peek { panel.size = .summary }
        switch self {
        case .risk:
            panel.returnHome()
            panel.tour.pickedBlock()
        case .parked: panel.showSection(.parked)
        case .vehicles:
            panel.showSection(.vehicles)
            if panel.vehiclePage == .list, carCount > 1 { panel.size = .full }
        case .discover: panel.showSection(.discover)
        case .search: panel.openSearch()
        }
    }

    var label: String {
        switch self {
        case .risk: String(localized: "Risk")
        case .parked: String(localized: "Parked")
        case .vehicles: String(localized: "Vehicles")
        case .discover: String(localized: "Discover")
        case .search: String(localized: "Search")
        }
    }

    func symbol(parked: Bool, hasCars: Bool) -> String {
        switch self {
        case .risk: "gauge.with.dots.needle.33percent"
        case .parked: parked ? "parkingsign.square.fill" : "parkingsign.square"
        case .vehicles: hasCars ? "car.fill" : "car"
        case .discover: "sparkles"
        case .search: "magnifyingglass"
        }
    }
}

/// One tab bar for all five destinations. Only the Duo turns it on its side.
struct PanelRail: View {
    nonisolated static let width: CGFloat = 52
    nonisolated static let height: CGFloat = 246
    nonisolated static let bottomHeight: CGFloat = 62
    nonisolated static let bottomGap: CGFloat = 16

    let model: RiskModel
    let panel: PanelModel

    var body: some View {
        let selection = PanelTab(panel: panel)
        let count = model.garage.vehicles.count
        SectionTabs(selection: selection, vertical: panel.verticalTabs, guiding: panel.tour.isSpotlit,
                    overLeaderboard: selection == .discover && panel.isBottomPanel
                        && panel.discoverPage == .leaderboard && panel.rankedStreet == nil,
                    parked: model.parking.session != nil, hasCars: count > 0,
                    balanceDue: model.garage.totals.balanceCents > 0) { tab in
            tab.open(in: panel, carCount: count)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

private struct SectionTabs: UIViewRepresentable {
    let selection: PanelTab
    let vertical: Bool
    let guiding: Bool
    let overLeaderboard: Bool
    let parked: Bool
    let hasCars: Bool
    let balanceDue: Bool
    let select: (PanelTab) -> Void

    func makeUIView(context: Context) -> NavigationTabBar { NavigationTabBar() }

    func updateUIView(_ view: NavigationTabBar, context: Context) {
        view.onSelection = select
        // The tab bar lives outside the sheet and doesn't inherit its night
        // appearance. Keep the selected star legible against both sides of the sky.
        let appearance: UIUserInterfaceStyle = overLeaderboard ? .dark : .unspecified
        if view.bar.overrideUserInterfaceStyle != appearance {
            view.bar.overrideUserInterfaceStyle = appearance
            view.bar.tintColor = overLeaderboard ? UIColor(LeaderboardPalette.gold.tint) : nil
        }
        view.update(selection: selection, vertical: vertical, parked: parked,
                    hasCars: hasCars, balanceDue: balanceDue)
        // A native sliding selection can end on a different tab from the
        // one it began on. Keep that path and VoiceOver on the same action.
        for item in view.bar.items ?? [] {
            let enabled = !guiding || item.tag == PanelTab.search.rawValue
            if item.isEnabled != enabled { item.isEnabled = enabled }
        }
    }
}

/// Leave the UITabBar horizontal in its own coordinate space. UIKit owns
/// the glass, sliding lens, touch tracking and accessibility for both layouts.
final class NavigationTabBar: UIView, UITabBarDelegate {
    let bar = UITabBar()
    var onSelection: ((PanelTab) -> Void)?
    private let carrier = UIView()
    private var vertical = false
    private var parked = false
    private var hasCars = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(carrier)
        carrier.addSubview(bar)
        bar.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // UIKit leaves 21 points of clear space on either end of the glass.
        let scale = (vertical ? bounds.width : bounds.height) / PanelRail.bottomHeight
        guard scale > 0, !bounds.isEmpty else { return }
        let length = (vertical ? bounds.height : bounds.width) / scale + 42
        carrier.bounds = CGRect(x: 0, y: 0, width: length, height: PanelRail.bottomHeight)
        carrier.center = CGPoint(x: bounds.midX, y: bounds.midY)
        carrier.transform = vertical
            ? CGAffineTransform(rotationAngle: .pi / 2).scaledBy(x: scale, y: scale)
            : CGAffineTransform(scaleX: scale, y: scale)
        bar.frame = CGRect(x: 0, y: 0, width: length, height: 83)
    }

    func update(selection: PanelTab, vertical: Bool, parked: Bool, hasCars: Bool, balanceDue: Bool) {
        if bar.items?.count != PanelTab.allCases.count || self.vertical != vertical {
            self.vertical = vertical
            bar.semanticContentAttribute = vertical ? .forceLeftToRight : .unspecified
            bar.items = PanelTab.allCases.map { tab in
                let item = UITabBarItem(title: vertical ? nil : tab.label, image: icon(tab), tag: tab.rawValue)
                item.accessibilityLabel = tab.label
                return item
            }
            setNeedsLayout()
        }
        guard let items = bar.items else { return }
        let parking = items[PanelTab.parked.rawValue]
        let cars = items[PanelTab.vehicles.rawValue]
        if self.parked != parked {
            self.parked = parked
            parking.image = icon(.parked)
        }
        if self.hasCars != hasCars {
            self.hasCars = hasCars
            cars.image = icon(.vehicles)
        }
        parking.accessibilityValue = parked ? String(localized: "Parking in progress") : nil
        cars.accessibilityValue = balanceDue ? String(localized: "Balance owed") : nil
        parking.badgeColor = .systemBlue
        cars.badgeColor = .systemOrange
        parking.badgeValue = parked && selection != .parked ? "" : nil
        cars.badgeValue = balanceDue && selection != .vehicles ? "" : nil
        let selected = items[selection.rawValue]
        if bar.selectedItem !== selected { bar.selectedItem = selected }
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        if let tab = PanelTab(rawValue: item.tag) { onSelection?(tab) }
    }

    private func icon(_ tab: PanelTab) -> UIImage? {
        let symbol = tab.symbol(parked: parked, hasCars: hasCars)
        guard vertical else { return UIImage(systemName: symbol) }
        let config = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
        guard let image = UIImage(systemName: symbol, withConfiguration: config) else { return nil }
        let size = CGSize(width: 32, height: 32)
        return UIGraphicsImageRenderer(size: size).image { context in
            context.cgContext.translateBy(x: size.width / 2, y: size.height / 2)
            context.cgContext.rotate(by: -.pi / 2)
            image.draw(at: CGPoint(x: -image.size.width / 2, y: -image.size.height / 2))
        }.withRenderingMode(.alwaysTemplate)
    }
}
