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

    let code: String
    let name: String
    let startsOn: String?
    let endsOn: String?
    let most: [Entry]
    let fewest: [Entry]
    var id: String { code }

    var period: String? {
        let iso = Date.ISO8601FormatStyle().year().month().day()
        guard let startsOn, let endsOn,
              let start = try? iso.parse(startsOn), let end = try? iso.parse(endsOn),
              end.timeIntervalSince(start) == 6 * 86400 else { return nil }
        return (start..<end).formatted(Date.IntervalFormatStyle(timeZone: .gmt).month(.abbreviated).day().year())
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

/// Show dated public counts immediately while fetching the published board.
/// Never derive ticket counts from the map's binary hourly activity masks.
@MainActor @Observable final class StreetLeaderboard {
    private static let snapshot: [CityStreetWeek] = {
        guard let url = Bundle.main.url(forResource: "weekly-streets", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let weeks = try? MobileAPI.decodeWeeks(data) else { return [] }
        return weeks.filter { !$0.most.isEmpty }
    }()

    private(set) var cities: [CityStreetWeek] = []
    private(set) var usingSnapshot = false
    private(set) var loading = false
    private(set) var failed = false
    var order: TicketOrder = .most
    var cityCode: String?
    private var fetchedAt: Date?

    func load(force: Bool = false, fetch: () async throws -> [CityStreetWeek] = {
        try await MobileAPI.shared.weeklyStreets()
    }) async {
        guard !loading, !Task.isCancelled else { return }
        if !force, let fetchedAt, Date.now.timeIntervalSince(fetchedAt) < 300 { return }
        if cities.isEmpty, !Self.snapshot.isEmpty {
            cities = Self.snapshot
            usingSnapshot = true
        }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let result = try await fetch()
            try Task.checkCancellation()
            // During an initial import the API may have city names but no
            // published weeks. Keep the dated counts until a week is ready.
            if result.contains(where: { !$0.most.isEmpty }) {
                cities = result
                usingSnapshot = false
                if !cities.contains(where: { $0.code == cityCode }) { cityCode = nil }
            } else if !usingSnapshot, !cities.isEmpty {
                failed = true
            }
            fetchedAt = .now
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
