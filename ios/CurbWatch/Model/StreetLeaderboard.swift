import Foundation
import Observation

/// Dates are municipal calendar days. Keep their labels independent of the
/// viewer's time zone when comparing cities with different publication dates.
struct CityStreetWeek: Decodable, Identifiable, Sendable {
    struct Entry: Decodable, Sendable {
        let street: String
        let tickets: Int
        let tiedStreets: Int
    }

    struct Fact: Decodable, Sendable {
        let kind: String
        let tickets: Int
        let street: String
        let streetTickets: Int
    }

    let code: String
    let name: String
    let startsOn: String?
    let endsOn: String?
    let most: [Entry]
    let fewest: [Entry]
    // Older servers publish the same rankings without a category breakdown.
    var facts: [Fact]? = nil
    var id: String { code }

    fileprivate var dates: Range<Date>? {
        let iso = Date.ISO8601FormatStyle().year().month().day()
        guard let startsOn, let endsOn,
              let start = try? iso.parse(startsOn), let end = try? iso.parse(endsOn),
              end.timeIntervalSince(start) == 6 * 86400 else { return nil }
        return start..<end
    }

    var period: String? {
        dates?.formatted(Date.IntervalFormatStyle(timeZone: .gmt).month(.abbreviated).day().year())
    }

    /// A refresh can leave some cities on an earlier published week.
    static func sharedPeriod(_ weeks: [Self]) -> String? {
        guard let first = weeks.first, weeks.allSatisfy({
            $0.startsOn == first.startsOn && $0.endsOn == first.endsOn
        }) else { return nil }
        return first.period
    }
}

enum TicketOrder: String, CaseIterable, Identifiable {
    case most, fewest
    var id: Self { self }
}

struct StreetStanding: Identifiable, Sendable {
    let city: CityStreetWeek
    let entry: CityStreetWeek.Entry
    let rank: Int
    let tieCount: Int
    var id: String { city.code + "/" + entry.street }

    /// A street outside its city's top three can't enter the combined top three.
    /// Round-robin tied counts across cities so one city's zeroes don't crowd out
    /// every other city. Equal counts always get the same competition rank.
    static func leaders(in cities: [CityStreetWeek], order: TicketOrder) -> [Self] {
        struct Candidate {
            let city: CityStreetWeek
            let entry: CityStreetWeek.Entry
            let tieIndex: Int
        }
        var pool = [Candidate]()
        var ties = [Int: Int]()
        for city in cities {
            var occurrences = [Int: Int]()
            for entry in order == .most ? city.most : city.fewest {
                let offset = occurrences[entry.tickets, default: 0]
                if offset == 0 { ties[entry.tickets, default: 0] += entry.tiedStreets }
                occurrences[entry.tickets] = offset + 1
                pool.append(Candidate(city: city, entry: entry, tieIndex: offset))
            }
        }
        pool.sort {
            if $0.entry.tickets != $1.entry.tickets {
                return order == .most ? $0.entry.tickets > $1.entry.tickets : $0.entry.tickets < $1.entry.tickets
            }
            return ($0.tieIndex, $0.city.code) < ($1.tieIndex, $1.city.code)
        }
        var result = [Self]()
        for candidate in pool.prefix(3) {
            let count = candidate.entry.tickets
            let rank = result.first { $0.entry.tickets == count }?.rank ?? (result.count + 1)
            result.append(Self(city: candidate.city, entry: candidate.entry, rank: rank,
                               tieCount: ties[count, default: 1]))
        }
        return result
    }
}

/// The numerator is one street's share of the city's tickets for this
/// violation. The two counts always come from the same published week.
struct WeeklySpotlight: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case noParking = "no_parking"
        case doubleParking = "double_parking"
        case sweeping, restricted, meter, alternate, rush, loading, hydrant, registration

        // Broader restricted-zone counts and NYC code 20 share one joke.
        var punchlineKey: Self { self == .restricted ? .noParking : self }
    }

    let city: CityStreetWeek
    let kind: Kind
    let fact: CityStreetWeek.Fact
    var id: String { city.code + "/" + kind.rawValue }
    var match: StreetIndex.Match {
        StreetIndex.Match(code: city.code, city: city.name, name: fact.street)
    }

    // Published facts always cover seven municipal calendar days. This is an
    // average over the whole city, not an observed count on any one day.
    var dailyAverage: Double { Double(fact.tickets) / 7 }
    var streetShare: Double { Double(fact.streetTickets) / Double(fact.tickets) }

    /// Only the weekly rankings supply a street total across all violations.
    /// Require the exact label, including any borough or quadrant.
    var streetTotal: Int? {
        guard let row = (city.most + city.fewest).first(where: { $0.street == fact.street }),
              row.tickets >= fact.streetTickets else { return nil }
        return row.tickets
    }

    /// Take a fact from each selected city before taking another from the same city.
    /// The most/least ranking and its podium never filter this list.
    static func highlights(for cities: [CityStreetWeek]) -> [Self] {
        var choices = cities.map { city in
            var seen = Set<Kind>()
            return (city.facts ?? []).compactMap { fact -> Self? in
                guard let kind = Kind(rawValue: fact.kind),
                      fact.streetTickets > 0, fact.streetTickets <= fact.tickets,
                      !fact.street.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seen.insert(kind).inserted else { return nil }
                return Self(city: city, kind: kind, fact: fact)
            }
        }
        var highlights = [Self]()
        var used = Set<Kind>()
        while highlights.count < 3, choices.contains(where: { !$0.isEmpty }) {
            for i in choices.indices where !choices[i].isEmpty {
                let next = choices[i].firstIndex { !used.contains($0.kind.punchlineKey) } ?? 0
                let choice = choices[i].remove(at: next)
                highlights.append(choice)
                used.insert(choice.kind.punchlineKey)
                if highlights.count == 3 { break }
            }
        }
        return highlights
    }
}

/// One dated story for expanded Discover, drawn from the reports the user can open.
enum DiscoverSpotlight {
    case fact(WeeklySpotlight)
    case ranking(StreetStanding)

    var city: CityStreetWeek {
        switch self {
        case .fact(let item): item.city
        case .ranking(let row): row.city
        }
    }
}

extension MobileAPI {
    func weeklyStreets() async throws -> [CityStreetWeek] {
        let data = try await AccountSession.shared.privateRequest("streets/leaderboards/")
        return try Self.decodeWeeks(data)
    }

    static func decodeWeeks(_ data: Data) throws -> [CityStreetWeek] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let cities = try decoder.decode([CityStreetWeek].self, from: data)
        guard Set(cities.map(\.code)).count == cities.count else { throw URLError(.cannotParseResponse) }
        for city in cities {
            let empty = city.most.isEmpty && city.fewest.isEmpty
            guard !city.code.isEmpty, !city.name.isEmpty, city.most.count == city.fewest.count,
                  city.most.count <= 3, empty || city.period != nil else { throw URLError(.cannotParseResponse) }
            for entries in [city.most, city.fewest] {
                guard Set(entries.map(\.street)).count == entries.count,
                      entries.allSatisfy({ !$0.street.isEmpty && $0.tickets >= 0 && $0.tiedStreets > 0 })
                else { throw URLError(.cannotParseResponse) }
            }
        }
        return cities
    }
}

/// A ranking and a violation breakdown can be published at different times.
/// Keep the entire week together, including the street totals for that week.
struct WeeklyReport {
    private(set) var weeks: [CityStreetWeek]
    private(set) var savedCodes: Set<String>

    init(snapshot: [CityStreetWeek]) {
        weeks = snapshot
        savedCodes = Set(snapshot.map(\.code))
    }

    /// The service includes cities with no week yet. Prefer the newest usable
    /// publication per city, and accept corrections for the same ISO date.
    mutating func refresh(with response: [CityStreetWeek], usable: (CityStreetWeek) -> Bool) {
        // Preserve the server's catalog and ordering. An empty row still
        // represents a covered city, but should never appear as an empty choice.
        let previous = Dictionary(uniqueKeysWithValues: weeks.map { ($0.code, $0) })
        var saved = Set<String>()
        weeks = response.compactMap { week in
            let known = previous[week.code]
            if usable(week), let date = week.endsOn, date >= (known?.endsOn ?? "") {
                return week
            }
            guard let known else { return nil }
            saved.insert(week.code)
            return known
        }
        savedCodes = saved
    }
}

/// Seed both reports before the first frame, including when the view's
/// network task is cancelled during a tab change.
@MainActor @Observable final class StreetLeaderboard {
    private static let snapshot: [CityStreetWeek] = {
        guard let url = Bundle.main.url(forResource: "weekly-streets", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let weeks = try? MobileAPI.decodeWeeks(data) else { return [] }
        return weeks
    }()

    private(set) var rankings: WeeklyReport
    private(set) var facts: WeeklyReport
    private(set) var loading = false
    private(set) var failed = false
    var order: TicketOrder = .most
    var cityCode: String?
    var factsCityCode: String?
    private var fetchedAt: Date?

    init(snapshot: [CityStreetWeek]? = nil) {
        let weeks = snapshot ?? Self.snapshot
        rankings = WeeklyReport(snapshot: weeks.filter(\.hasRankings))
        facts = WeeklyReport(snapshot: weeks.filter(\.hasFacts))
    }

    /// The spotlight belongs to the GPS area. Report filters and newer
    /// publications elsewhere must not substitute a different city.
    func spotlight(for cityCode: String?) -> DiscoverSpotlight? {
        guard let cityCode else { return nil }
        let breakdown = facts.weeks.first { $0.code == cityCode }
        let ranking = rankings.weeks.first { $0.code == cityCode }

        // Rotate once per published week, independent of the device clock,
        // reordering in the response, or how often the panel opens.
        if let breakdown, let end = breakdown.dates?.upperBound,
           (breakdown.endsOn ?? "") >= (ranking?.endsOn ?? "") {
            let choices = WeeklySpotlight.highlights(for: [breakdown]).sorted { $0.kind.rawValue < $1.kind.rawValue }
            if !choices.isEmpty {
                let week = Int(floor(end.timeIntervalSinceReferenceDate / (7 * 86_400)))
                return .fact(choices[abs(week) % choices.count])
            }
        }
        guard let ranking, let row = StreetStanding.leaders(in: [ranking], order: .most).first,
              row.entry.tickets > 0, !row.entry.street.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return .ranking(row)
    }

    func load(force: Bool = false, fetch: () async throws -> [CityStreetWeek] = {
        try await MobileAPI.shared.weeklyStreets()
    }) async {
        guard !loading, !Task.isCancelled else { return }
        if !force, let fetchedAt, Date.now.timeIntervalSince(fetchedAt) < 300 { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let result = try await fetch()
            try Task.checkCancellation()
            guard result.contains(where: { $0.hasRankings || $0.hasFacts }) else {
                failed = fetchedAt != nil
                return
            }
            rankings.refresh(with: result, usable: \.hasRankings)
            facts.refresh(with: result, usable: \.hasFacts)
            if !rankings.weeks.contains(where: { $0.code == cityCode }) { cityCode = nil }
            if !facts.weeks.contains(where: { $0.code == factsCityCode }) { factsCityCode = nil }
            fetchedAt = .now
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private extension CityStreetWeek {
    var hasRankings: Bool { !most.isEmpty && !fewest.isEmpty && period != nil }
    var hasFacts: Bool { period != nil && !WeeklySpotlight.highlights(for: [self]).isEmpty }
}
