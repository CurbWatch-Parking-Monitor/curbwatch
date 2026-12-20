import MapKit

extension MapRelease.Part {
    var rect: MKMapRect {
        let nw = MKMapPoint(CLLocationCoordinate2D(latitude: bounds[3], longitude: bounds[0]))
        let se = MKMapPoint(CLLocationCoordinate2D(latitude: bounds[1], longitude: bounds[2]))
        return MKMapRect(x: nw.x, y: nw.y, width: max(1, se.x - nw.x), height: max(1, se.y - nw.y))
    }
}

extension MapRelease {
    func map(_ streets: [RiskSnapshot.Street]) throws -> CityRiskMap {
        let h = header
        return try CityRiskMap(snapshot: RiskSnapshot(version: h.version, city: h.city, timeZone: h.timeZone,
            weeks: h.weeks, coverageStart: h.coverageStart, coverageEnd: h.coverageEnd,
            attribution: h.attribution, categories: h.categories, citywide: h.citywide,
            streets: streets, insights: h.insights))
    }
}

/// One immutable catalog per account revision. Only visible chunks are decoded.
/// NSCache synchronizes concurrent MapKit workers and evicts under memory pressure.
final class StreetIndex: Sendable {
    let releases: [String: MapRelease]
    let coverage: [Coverage]
    private let read: @Sendable (MapRelease.Part) throws -> Data
    private final class Chunk {
        let rows: [RiskSnapshot.Street]
        init(_ data: Data) throws {
            rows = try JSONDecoder().decode([RiskSnapshot.Street].self, from: data)
        }
    }
    private nonisolated(unsafe) let cache = NSCache<NSString, Chunk>()

    init(cities: [MapRelease], read: @escaping @Sendable (MapRelease.Part) throws -> Data) {
        releases = Dictionary(uniqueKeysWithValues: cities.map { ($0.code, $0) })
        self.read = read
        coverage = cities.map { city in
            Coverage(code: city.code, bounds: city.files.reduce(MKMapRect.null) { $0.union($1.rect) })
        }
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    struct Coverage: Sendable {
        let code: String
        let bounds: MKMapRect

        func distance(to point: MKMapPoint) -> Double {
            hypot(point.x - bounds.midX, point.y - bounds.midY)
        }
    }

    func visible(in rect: MKMapRect, focus: MKMapPoint? = nil) -> Coverage? {
        let point = focus ?? MKMapPoint(x: rect.midX, y: rect.midY)
        // A county's bounding box may include another city or a gap in its streets.
        let candidates = coverage.filter { $0.bounds.intersects(rect) }.sorted {
            if $0.bounds.contains(point) != $1.bounds.contains(point) { return $0.bounds.contains(point) }
            return $0.distance(to: point) < $1.distance(to: point)
        }
        return candidates.first { area in
            releases[area.code]?.files.contains { $0.rect.intersects(rect) } == true
        }
    }

    struct Match: Identifiable, Sendable {
        let code: String
        let city: String
        let name: String
        var id: String { code + "/" + name }
    }

    private final class Directory {
        let entries: [(name: String, key: String)]
        init(_ city: MapRelease) {
            entries = Set(city.files.flatMap(\.streets)).map { ($0, StreetIndex.searchKey($0)) }
        }
    }
    private nonisolated(unsafe) let directories = NSCache<NSString, Directory>()

    /// A few recognizable starting points, independent of the user's GPS city.
    /// Check the tiny directory entries once. Only a tap loads street geometry.
    struct Example: Identifiable, Sendable {
        let match: Match
        let title: String
        var id: String { match.id }

        static let broadway = Example(
            match: Match(code: NYCTicketServices.code, city: "New York City, NY", name: "BROADWAY · Manhattan"),
            title: "Broadway · Manhattan"
        )

        static func suggestions(near origin: CLLocationCoordinate2D?, index: StreetIndex?) -> [Example] {
            guard let index else { return [] }
            let picks = [
                Example(match: Match(code: ColoradoParking.denver, city: "Denver, CO", name: "N TEJON ST"), title: "North Tejon St"),
                Example(match: Match(code: ColoradoParking.boulder, city: "Boulder, CO", name: "Pearl St"), title: "Pearl St"),
                Example(match: Match(code: ColoradoParking.springs, city: "Colorado Springs, CO", name: "N Tejon St"), title: "North Tejon St"),
                Example(match: Match(code: BuffaloTicketServices.code, city: "Buffalo, NY", name: "Main St"), title: "Main St"),
                Example(match: Match(code: DCTicketServices.code, city: "Washington, DC", name: "M ST NW"), title: "M St NW"),
                Example(match: Match(code: MontgomeryTicketServices.code, city: "Bethesda, MD", name: "Bethesda Ave"), title: "Bethesda Ave"),
                Example(match: Match(code: NYCTicketServices.code, city: "New York City, NY", name: "W 42 ST · Manhattan"), title: "West 42nd St"),
                Example(match: Match(code: "us-ny-syracuse", city: "Syracuse, NY", name: "E Genesee St"), title: "E Genesee St")
            ]
            var rows: [(Example, Coverage)] = index.coverage.compactMap { area in
                guard let city = index.releases[area.code] else { return nil }
                if let favorite = picks.first(where: { $0.match.code == area.code }),
                   city.files.contains(where: { $0.streets.contains(favorite.match.name) }) {
                    return (favorite, area)
                }
                guard let name = city.files.first?.streets.first else { return nil }
                let match = Match(code: area.code, city: city.header.city, name: name)
                return (Example(match: match, title: name), area)
            }
            if let origin {
                let point = MKMapPoint(origin)
                rows.sort { $0.1.distance(to: point) < $1.1.distance(to: point) }
            } else {
                rows.sort { $0.0.match.city < $1.0.match.city }
            }
            return rows.map(\.0)
        }
    }

    private static let aliases = ["FIRST": "1", "SECOND": "2", "THIRD": "3", "FOURTH": "4", "FIFTH": "5",
                       "SIXTH": "6", "SEVENTH": "7", "EIGHTH": "8", "NINTH": "9", "TENTH": "10",
                       "ELEVENTH": "11", "TWELFTH": "12", "AVENUE": "AVE", "STREET": "ST",
                       "BOULEVARD": "BLVD", "ROAD": "RD", "DRIVE": "DR", "PLACE": "PL",
                       "NORTH": "N", "SOUTH": "S", "WEST": "W", "EAST": "E"]

    static func searchKey(_ text: String) -> String {
        text.uppercased().split { !$0.isLetter && !$0.isNumber }.map { word in
            if let mapped = aliases[String(word)] { return mapped }
            if word.count > 2, ["ST", "ND", "RD", "TH"].contains(String(word.suffix(2))),
               word.dropLast(2).allSatisfy(\.isNumber) { return String(word.dropLast(2)) }
            return String(word)
        }.joined(separator: " ")
    }

    func search(_ text: String, near origin: CLLocationCoordinate2D) throws -> [Match] {
        let normalized = Self.searchKey(text)
        guard !normalized.isEmpty else { return [] }
        let point = MKMapPoint(origin)
        var results = [Match]()
        for area in coverage.sorted(by: { $0.distance(to: point) < $1.distance(to: point) }) {
            try Task.checkCancellation()
            guard let city = releases[area.code] else { continue }
            let name = city.header.city
            let cityName = name.components(separatedBy: ",")[0]
            var suffixes = [Self.searchKey(name), Self.searchKey(cityName)]
            if cityName == "New York City" { suffixes += ["NEW YORK NY", "NEW YORK", "NYC"] }
            if let state = name.components(separatedBy: ", ").last { suffixes.append(state.uppercased()) }
            var key = normalized
            for suffix in suffixes where key.hasSuffix(" " + suffix) {
                key.removeLast(suffix.count + 1)
                break
            }
            let numeric = key.first?.isNumber == true
            var hits = [(Int, Int, String)]()
            let directory: Directory
            if let cached = directories.object(forKey: area.code as NSString) {
                directory = cached
            } else {
                directory = Directory(city)
                directories.setObject(directory, forKey: area.code as NSString)
            }
            for (street, label) in directory.entries {
                guard numeric ? (" " + label).contains(" " + key) : label.contains(key) else { continue }
                hits.append((label == key ? 0 : label.hasPrefix(key) ? 1 : 2, label.count, street))
            }
            for hit in hits.sorted(by: <).prefix(24) {
                results.append(Match(code: area.code, city: name, name: hit.2))
            }
        }
        return results
    }

    func tiles(code: String, in rect: MKMapRect? = nil, street: String? = nil) throws -> [MapRelease.Part] {
        guard let release = releases[code] else { throw CityRiskMap.LoadError.missing }
        return release.files.filter { file in
            if let rect, !file.rect.intersects(rect) { return false }
            if let street, !file.streets.contains(street) { return false }
            return true
        }
    }

    static func region(at point: CLLocationCoordinate2D, radius: Double = 600) -> MKMapRect {
        let center = MKMapPoint(point)
        let pad = radius * MKMapPointsPerMeterAtLatitude(point.latitude)
        return MKMapRect(x: center.x - pad, y: center.y - pad, width: 2 * pad, height: 2 * pad)
    }

    func neighborhood(at point: CLLocationCoordinate2D, radius: Double = 600) throws -> (String, CityRiskMap)? {
        let rect = Self.region(at: point, radius: radius)
        guard let area = visible(in: rect), let map = try readMap(code: area.code, rect: rect) else { return nil }
        return (area.code, map)
    }

    func street(_ match: Match) throws -> CityRiskMap? {
        try readMap(code: match.code, street: match.name)
    }

    private func rows(_ part: MapRelease.Part) throws -> [RiskSnapshot.Street] {
        if let chunk = cache.object(forKey: part.hash as NSString) { return chunk.rows }
        let chunk = try Chunk(read(part))
        cache.setObject(chunk, forKey: part.hash as NSString, cost: part.length * 3)
        return chunk.rows
    }

    private func intersects(_ block: RiskSnapshot.Block, _ rect: MKMapRect) -> Bool {
        block.lines.contains { line in
            var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
            for i in stride(from: 0, to: line.count - 1, by: 2) {
                let point = MKMapPoint(CLLocationCoordinate2D(latitude: line[i+1], longitude: line[i]))
                x0 = min(x0, point.x); x1 = max(x1, point.x)
                y0 = min(y0, point.y); y1 = max(y1, point.y)
            }
            return x0 <= rect.maxX && y0 <= rect.maxY && x1 >= rect.minX && y1 >= rect.minY
        }
    }

    func readMap(code: String, rect: MKMapRect? = nil, street: String? = nil) throws -> CityRiskMap? {
        guard let release = releases[code] else { return nil }
        var selected = [String: [RiskSnapshot.Block]]()
        for part in try tiles(code: code, in: rect, street: street) {
            try Task.checkCancellation()
            for row in try rows(part) where street == nil || row.name == street {
                let blocks = rect.map { view in row.blocks.filter { intersects($0, view) } } ?? row.blocks
                if !blocks.isEmpty { selected[row.name, default: []] += blocks }
            }
        }
        guard !selected.isEmpty else { return nil }
        let streets = selected.keys.sorted().map { name in
            RiskSnapshot.Street(name: name, blocks: (selected[name] ?? []).sorted { $0.block < $1.block })
        }
        return try release.map(streets)
    }

    func draw(in rect: MKMapRect, activeCity: String? = nil, window: HourWindow, overrides: [String: Int],
              line: (Int, [[Double]]) -> Void) throws {
        guard let code = activeCity ?? visible(in: rect)?.code, let release = releases[code] else { return }
        for part in try tiles(code: code, in: rect) {
            // Missing files are fetched by the camera task, never on a rendering thread.
            guard let streets = try? rows(part) else { continue }
            for street in streets {
                for raw in street.blocks where intersects(raw, rect) {
                    var level = -1
                    if let key = raw.key, let override = overrides[key] {
                        level = override
                    } else if release.header.weeks >= 4, (raw.tickets ?? 0) > 0,
                              let value = raw.windows?.activityByte(for: window) {
                        level = Int(value >> 6)
                    }
                    line(level, raw.lines)
                }
            }
        }
    }

    static func readLines(_ lines: [[Double]], draw: ([MKMapPoint]) -> Void) {
        for line in lines where line.count >= 4 {
            draw(stride(from: 0, to: line.count - 1, by: 2).map { i in
                MKMapPoint(CLLocationCoordinate2D(latitude: line[i+1], longitude: line[i]))
            })
        }
    }
}
