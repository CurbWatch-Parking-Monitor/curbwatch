import Foundation

/// City-wide patterns from the current release: when they get written,
/// which streets are busiest at a given hour, and what they are for. Built once,
/// off the main thread, when the city loads.
struct CityInsights: Sendable {
    struct BusyStreet: Identifiable, Sendable {
        let street: StreetEntry
        /// Comparable dates on which any block of the street got a ticket in the hour.
        let ticketedDays: Int
        let comparableDays: Int

        var id: Int { street.id }
        var chance: Double { comparableDays > 0 ? Double(ticketedDays) / Double(comparableDays) : 0 }
        var level: RiskLevel { RiskLevel(chance: chance) }
    }

    struct Category: Identifiable, Sendable {
        let name: String
        let count: Int
        /// Share of all categorised tickets, 0…1.
        let share: Double

        var id: String { name }
    }

    static let streetsPerHour = 5

    let weeks: Int
    /// Ticketed block-days in each weekday-hour slot (Monday = 0) × 24 + hour.
    let slotActivity: [Int]
    let peakActivity: Int
    let categories: [Category]
    /// The busiest streets for every slot, most ticketed first.
    private let busiest: [[BusyStreet]]

    init(city: CityRiskMap) {
        if let summary = city.summary, summary.grid.count == 168, summary.ranking.count == 168 {
            let entries = Dictionary(uniqueKeysWithValues: city.streets.map { ($0.name, $0) })
            let n = summary.categories.values.reduce(0, +)
            weeks = city.weeks
            slotActivity = summary.grid
            peakActivity = summary.grid.max() ?? 0
            categories = summary.categories.filter { $0.value > 0 }
                .map { Category(name: $0.key, count: $0.value, share: Double($0.value) / Double(max(n, 1))) }
                .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
            busiest = summary.ranking.map { ranks in
                ranks.compactMap { rank in
                    guard let street = entries[rank.name] else { return nil }
                    return BusyStreet(street: street, ticketedDays: rank.n, comparableDays: city.weeks)
                }
            }
            return
        }
        let all = city.allDatesMask
        var activity = [Int](repeating: 0, count: 168)
        for block in city.blocks {
            for (slot, mask) in block.masks.enumerated() where mask != 0 {
                activity[slot] += (mask & all).nonzeroBitCount
            }
        }

        var days = [Int](repeating: 0, count: 168)
        var ranked: [[(street: StreetEntry, days: Int)]] = Array(repeating: [], count: 168)
        for street in city.streets {
            for slot in 0..<168 {
                var ticketed: UInt64 = 0
                for id in street.blockIDs where city.blocks[id].masks.indices.contains(slot) { ticketed |= city.blocks[id].masks[slot] }
                days[slot] = (ticketed & all).nonzeroBitCount
            }
            for slot in 0..<168 where days[slot] > 0 {
                ranked[slot].append((street, days[slot]))
            }
        }
        busiest = (0..<168).map { slot in
            ranked[slot]
                .sorted { $0.days != $1.days ? $0.days > $1.days : $0.street.name < $1.street.name }
                .prefix(Self.streetsPerHour)
                .map { BusyStreet(street: $0.street, ticketedDays: $0.days, comparableDays: city.weeks) }
        }

        let counted = city.categoryTotals.reduce(0) { $0 + $1.count }
        weeks = city.weeks
        slotActivity = activity
        peakActivity = activity.max() ?? 0
        categories = city.categoryTotals
            .filter { $0.count > 0 }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
            .map { Category(name: $0.name, count: $0.count, share: counted > 0 ? Double($0.count) / Double(counted) : 0) }
    }

    static func slot(weekday: Int, hour: Int) -> Int { weekday * 24 + hour }

    /// 0…1 on a square-root scale, so quiet hours still show their shape next to
    /// the morning peak.
    func intensity(at slot: Int) -> Double {
        guard peakActivity > 0, slotActivity.indices.contains(slot) else { return 0 }
        return (Double(slotActivity[slot]) / Double(peakActivity)).squareRoot()
    }

    func busiestStreets(at slot: Int) -> [BusyStreet] {
        busiest.indices.contains(slot) ? busiest[slot] : []
    }
}

extension CityRiskMap {
    /// Same Monday-first slots as the city grid, evaluated for one block.
    func hourlyRisk(for block: StreetBlock, at slot: Int) -> RiskResult {
        risk(for: block, in: HourWindow(weekday: slot / 24, startHour: slot % 24, hourCount: 1))
    }
}
