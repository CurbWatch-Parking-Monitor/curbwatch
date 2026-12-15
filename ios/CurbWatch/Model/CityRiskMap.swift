import CoreLocation
import Foundation

/// The bundled file written by `ios/Tools/build_risk_snapshot.py`.
struct RiskSnapshot: Decodable, Sendable {
    struct Citywide: Decodable, Sendable {
        let year: Int
        let categories: [String: Int]

        var total: Int { categories.values.reduce(0, +) }
        var mostCommon: [CategoryTotal] {
            categories.map { CategoryTotal(name: $0.key, count: $0.value) }
                .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
                .prefix(3).map { $0 }
        }
    }

    struct Street: Decodable, Sendable {
        let name: String
        let blocks: [Block]
    }

    struct Block: Decodable, Sendable {
        let key: String?
        let block: Int
        let from: String
        let to: String
        /// Each line is flattened as [lng, lat, lng, lat, …].
        let lines: [[Double]]
        let tickets: Int?
        let fine: Int?
        /// [[category index, count], …], most common first.
        let cats: [[Int]]?
        /// [[slot, mask], …]. Slot = weekday (Monday = 0) × 24 + hour. Bit i of the
        /// mask = a ticket on the i-th most recent comparable date for that weekday.
        let slots: [[Int]]?
        /// v2 carries historical counts from Monday through Sunday, without hour masks.
        let weekdays: [Int]?
        let sweeping: String?
    }

    let version: Int
    let city: String
    let timeZone: String
    let weeks: Int
    let coverageStart: String
    let coverageEnd: String
    let attribution: String
    let categories: [String]
    let citywide: Citywide?
    let streets: [Street]
}

/// One block of one street (for example, the 200 block of Marshall St).
struct StreetBlock: Identifiable, Hashable, Sendable {
    let id: Int
    let key: String?
    let streetID: Int
    let streetName: String
    let number: Int
    let from: String
    let to: String
    let lines: [[CLLocationCoordinate2D]]
    let center: CLLocationCoordinate2D
    let ticketCount: Int
    let weekdays: [Int]?
    let sweeping: String?
    let typicalFine: Int?
    let topCategories: [String]
    /// 168 weekday-hour slots, Monday 00:00 first.
    let masks: [UInt64]
    let minLatitude: Double, maxLatitude: Double
    let minLongitude: Double, maxLongitude: Double

    init(
        id: Int, streetID: Int, streetName: String, number: Int, from: String, to: String,
        lines: [[CLLocationCoordinate2D]], ticketCount: Int, typicalFine: Int?,
        topCategories: [String], masks: [UInt64], key: String? = nil, weekdays: [Int]? = nil,
        sweeping: String? = nil
    ) {
        self.id = id
        self.key = key
        self.streetID = streetID
        self.streetName = streetName
        self.number = number
        self.from = from
        self.to = to
        self.lines = lines
        self.ticketCount = ticketCount
        self.weekdays = weekdays
        self.sweeping = sweeping
        self.typicalFine = typicalFine
        self.topCategories = topCategories
        self.masks = masks
        let points = lines.flatMap(\.self)
        minLatitude = points.map(\.latitude).min() ?? 0
        maxLatitude = points.map(\.latitude).max() ?? 0
        minLongitude = points.map(\.longitude).min() ?? 0
        maxLongitude = points.map(\.longitude).max() ?? 0
        let longest = lines.max { $0.count < $1.count } ?? []
        center = longest.isEmpty
            ? CLLocationCoordinate2D(latitude: minLatitude, longitude: minLongitude)
            : CLLocationCoordinate2D(
                latitude: (longest.first!.latitude + longest.last!.latitude) / 2,
                longitude: (longest.first!.longitude + longest.last!.longitude) / 2
            )
    }

    /// "200 block · University to Walnut"
    var detail: String {
        [blockName, span.isEmpty ? nil : span].compactMap(\.self).joined(separator: " · ")
    }

    /// "200 block", or nil for blocks the city numbers 0.
    var blockName: String? { number > 0 ? String(localized: "\(number) block") : nil }

    /// "University to Walnut"
    var span: String { [from, to].filter { !$0.isEmpty }.joined(separator: " to ") }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// How many tickets of one kind the city wrote. Counts come from each block's
/// three most common kinds, so rarer kinds on busy blocks are left out.
struct CategoryTotal: Hashable, Sendable {
    let name: String
    let count: Int
}

struct StreetEntry: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    var blockIDs: [Int]
}

/// Offline ticket history for one city, ready for location matching and risk queries.
struct CityRiskMap: Sendable {
    enum LoadError: Error { case missing, invalid }

    let city: String
    let timeZone: TimeZone
    /// Number of comparable same-weekday dates behind every estimate.
    let weeks: Int
    let coverageStart: Date
    let coverageEnd: Date
    /// Weekday (Monday = 0) of `coverageEnd`, the newest complete day.
    let endWeekday: Int
    let attribution: String
    let blocks: [StreetBlock]
    let streets: [StreetEntry]
    /// Tickets by kind, in the snapshot's category order.
    let categoryTotals: [CategoryTotal]
    let streetsOnly: Bool
    let citywide: RiskSnapshot.Citywide?

    init(
        city: String, timeZone: TimeZone, weeks: Int, coverageStart: Date, coverageEnd: Date,
        attribution: String, blocks: [StreetBlock], streets: [StreetEntry], categoryTotals: [CategoryTotal] = [],
        citywide: RiskSnapshot.Citywide? = nil, streetsOnly: Bool = false
    ) {
        self.city = city
        self.timeZone = timeZone
        self.weeks = weeks
        self.coverageStart = coverageStart
        self.coverageEnd = coverageEnd
        self.attribution = attribution
        self.blocks = blocks
        self.streets = streets
        self.categoryTotals = categoryTotals
        self.citywide = citywide
        self.streetsOnly = streetsOnly
        endWeekday = CityClock(timeZone: timeZone).weekday(of: coverageEnd)
    }

    init(snapshot: RiskSnapshot) throws {
        guard let timeZone = TimeZone(identifier: snapshot.timeZone) else { throw LoadError.invalid }
        let clock = CityClock(timeZone: timeZone)
        guard let start = clock.day(snapshot.coverageStart), let end = clock.day(snapshot.coverageEnd)
        else { throw LoadError.invalid }
        if snapshot.version == 3 {
            guard let counts = snapshot.citywide, snapshot.weeks == 0, snapshot.categories.isEmpty,
                  counts.year == clock.calendar.component(.year, from: start),
                  counts.year == clock.calendar.component(.year, from: end),
                  !counts.categories.isEmpty,
                  counts.categories.values.allSatisfy({ (0...Int(Int32.max)).contains($0) })
            else { throw LoadError.invalid }
        } else if snapshot.citywide != nil {
            throw LoadError.invalid
        }

        if snapshot.version == 4 && (snapshot.weeks != 0 || !snapshot.categories.isEmpty) {
            throw LoadError.invalid
        }
        var blocks: [StreetBlock] = []
        var streets: [StreetEntry] = []
        var categoryCounts = [Int](repeating: 0, count: snapshot.categories.count)
        for street in snapshot.streets {
            var ids: [Int] = []
            for raw in street.blocks {
                if snapshot.version == 3 || snapshot.version == 4 {
                    guard snapshot.version == 3 || raw.sweeping == nil else { throw LoadError.invalid }
                    guard raw.tickets == nil, raw.slots == nil, raw.weekdays == nil,
                          raw.fine == nil, raw.cats == nil else { throw LoadError.invalid }
                } else if snapshot.version == 2 {
                    guard snapshot.weeks == 0, raw.slots == nil, let days = raw.weekdays,
                          days.count == 7, days.allSatisfy({ (0...Int.max / 7).contains($0) }),
                          days.reduce(0, +) == (raw.tickets ?? 0)
                    else { throw LoadError.invalid }
                } else if raw.weekdays != nil {
                    throw LoadError.invalid
                }
                let lines = raw.lines
                    .map { flat in
                        stride(from: 0, to: flat.count - 1, by: 2).map {
                            CLLocationCoordinate2D(latitude: flat[$0 + 1], longitude: flat[$0])
                        }
                    }
                    .filter { $0.count >= 2 }
                guard !lines.isEmpty else { continue }
                for pair in raw.cats ?? [] where pair.count == 2 && categoryCounts.indices.contains(pair[0]) {
                    categoryCounts[pair[0]] += max(0, pair[1])
                }
                var masks = [UInt64](repeating: 0, count: 7 * 24)
                for pair in raw.slots ?? [] where pair.count == 2 && masks.indices.contains(pair[0]) {
                    masks[pair[0]] = UInt64(clamping: pair[1])
                }
                let categories = (raw.cats ?? []).compactMap { pair in
                    pair.first.flatMap { snapshot.categories.indices.contains($0) ? snapshot.categories[$0] : nil }
                }
                let block = StreetBlock(
                    id: blocks.count, streetID: streets.count, streetName: street.name,
                    number: raw.block, from: raw.from, to: raw.to, lines: lines,
                    ticketCount: raw.tickets ?? 0, typicalFine: raw.fine,
                    topCategories: categories, masks: masks, key: raw.key, weekdays: raw.weekdays,
                    sweeping: raw.sweeping
                )
                ids.append(block.id)
                blocks.append(block)
            }
            if !ids.isEmpty {
                streets.append(StreetEntry(id: streets.count, name: street.name, blockIDs: ids))
            }
        }
        self.init(
            city: snapshot.city, timeZone: timeZone, weeks: snapshot.weeks,
            coverageStart: start, coverageEnd: end, attribution: snapshot.attribution,
            blocks: blocks, streets: streets,
            categoryTotals: zip(snapshot.categories, categoryCounts).map { CategoryTotal(name: $0, count: $1) },
            citywide: snapshot.citywide, streetsOnly: snapshot.version == 4
        )
    }

    static func loadBundled() throws -> CityRiskMap {
        guard let url = Bundle.main.url(forResource: "syracuse-risk", withExtension: "json") else {
            throw LoadError.missing
        }
        let snapshot = try JSONDecoder().decode(RiskSnapshot.self, from: Data(contentsOf: url))
        return try CityRiskMap(snapshot: snapshot)
    }

    /// The block with the most tickets: a lively place to explore from anywhere.
    var busiestBlock: StreetBlock? { blocks.max { $0.ticketCount < $1.ticketCount } }
}
