import MapKit
import SQLite3

/// Read-only map data. Each render worker opens its own connection. No plate,
/// account, parking or location data is written to the index.
final class StreetIndex {
    private let db: OpaquePointer
    private var cities: [String: CityRiskMap] = [:]

    init(url: URL? = Bundle.main.url(forResource: "streets", withExtension: "sqlite")) throws {
        var handle: OpaquePointer?
        guard let url,
              sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle
        else {
            sqlite3_close(handle)
            throw CityRiskMap.LoadError.missing
        }
        db = handle
    }

    deinit { sqlite3_close(db) }

    struct Coverage: Sendable {
        let code: String
        let bounds: MKMapRect
        let bundled: Bool

        static let all: [Coverage] = (try? StreetIndex().coverage()) ?? []

        /// A wide viewport can intersect more than one city. Choose the one
        /// closest to the map center, independently of the user's GPS city.
        static func visible(in rect: MKMapRect) -> Coverage? {
            let point = MKMapPoint(x: rect.midX, y: rect.midY)
            return all.filter { $0.bounds.intersects(rect) }.min {
                $0.distance(to: point) < $1.distance(to: point)
            }
        }

        func distance(to point: MKMapPoint) -> Double {
            hypot(point.x - bounds.midX, point.y - bounds.midY)
        }
    }

    private func coverage() throws -> [Coverage] {
        var result = [Coverage]()
        try query("SELECT city, x0, x1, y0, y1, (SELECT bundled FROM tile WHERE city = coverage.city LIMIT 1) FROM coverage ORDER BY city") { row in
            let rect = MKMapRect(x: Double(row.integer(1)), y: Double(row.integer(3)),
                                 width: Double(row.integer(2) - row.integer(1)),
                                 height: Double(row.integer(4) - row.integer(3)))
            result.append(Coverage(code: row.text(0), bounds: rect, bundled: row.integer(5) != 0))
        }
        return result
    }

    private func metadata(_ code: String) throws -> CityRiskMap {
        if let city = cities[code] { return city }
        try query("SELECT snapshot FROM cities WHERE code = ?", values: [code]) { row in
            let snapshot = try JSONDecoder().decode(RiskSnapshot.self, from: Data(row.text(0).utf8))
            cities[code] = try CityRiskMap(snapshot: snapshot)
        }
        guard let city = cities[code] else { throw CityRiskMap.LoadError.invalid }
        return city
    }

    struct Match: Identifiable, Sendable {
        let code: String
        let city: String
        let name: String
        var id: String { code + "/" + name }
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
        // Bound partial matches per city so a common name never crowds out other cities.
        for area in Coverage.all.sorted(by: { $0.distance(to: point) < $1.distance(to: point) }) {
            let city = try metadata(area.code)
            var key = normalized
            let cityName = city.city.components(separatedBy: ",")[0]
            var suffixes = [Self.searchKey(city.city), Self.searchKey(cityName)]
            if cityName == "New York City" { suffixes += ["NEW YORK NY", "NEW YORK", "NYC"] }
            if let state = city.city.components(separatedBy: ", ").last { suffixes.append(state.uppercased()) }
            for suffix in suffixes where key.hasSuffix(" " + suffix) {
                key.removeLast(suffix.count + 1)
                break
            }
            try query("""
                SELECT street FROM directory
                WHERE city = ? AND instr(label, ?2) > 0
                    AND (?2 NOT GLOB '[0-9]*' OR instr(' ' || label, ' ' || ?2) > 0)
                ORDER BY label = ?2 DESC, instr(label, ?2) = 1 DESC, length(label), street
                LIMIT 24
                """, values: [area.code, key]) { row in
                results.append(Match(code: area.code, city: city.city, name: row.text(0)))
            }
        }
        return results
    }

    func tiles(code: String, in rect: MKMapRect? = nil, street: String? = nil) throws -> [StreetTile] {
        var sql = "SELECT id, digest, size, bundled FROM tile WHERE "
        var values = [code]
        if rect != nil { sql += "x0 <= ? AND x1 >= ? AND y0 <= ? AND y1 >= ? AND " }
        sql += "city = ?"
        if let street {
            sql += " AND id IN (SELECT id FROM named WHERE street = ?)"
            values.append(street)
        }
        var result = [StreetTile]()
        try query(sql, rect: rect, values: values) { row in
            result.append(StreetTile(id: row.integer(0), digest: row.text(1), size: row.integer(2),
                                     bundled: row.integer(3) == 1))
        }
        return result
    }

    private func data(for tile: StreetTile) throws -> Data? {
        if let data = tile.cached() { return data }
        guard tile.bundled else { return nil }
        var data: Data?
        try query("SELECT data FROM payload WHERE id = ?", values: [String(tile.id)]) { row in
            data = try tile.decode(Data(row.bytes(0)))
        }
        return data
    }

    func street(_ match: Match) throws -> CityRiskMap? {
        try readMap(code: match.code, street: match.name)
    }

    /// Only the requested weekday/hour masks are needed to draw the map.
    func draw(in rect: MKMapRect, activeCity: String? = nil, window: HourWindow, overrides: [String: Int],
              line: (Int, UnsafeRawBufferPointer) -> Void) throws {
        guard let code = activeCity ?? Coverage.visible(in: rect)?.code else { return }
        let city = try metadata(code)
        var table = Array(repeating: -1, count: 168)
        for offset in 0..<window.hourCount {
            let hour = window.startHour + offset
            let slot = ((window.weekday * 24) + hour) % 168
            table[slot] = city.alignmentShift(daysLater: hour / 24, after: window.weekday)
        }
        for tile in try tiles(code: code, in: rect) {
            guard let data = try data(for: tile) else { continue }
            try tile.read(data, in: rect) { key, lines, slots, _ in
                let level: Int
                if !overrides.isEmpty, let fresh = overrides[StreetTile.key(key)] {
                    level = fresh
                } else if slots.isEmpty || city.weeks < 4 {
                    level = -1
                } else {
                    var dates: UInt64 = 0
                    for i in stride(from: 0, to: slots.count, by: 9) {
                        let shift = table[Int(slots[i])]
                        if shift >= 0 {
                            dates |= slots.loadUnaligned(fromByteOffset: i + 1, as: UInt64.self) << shift
                        }
                    }
                    let days = (dates & city.allDatesMask).nonzeroBitCount
                    level = RiskLevel(chance: Double(days) / Double(city.weeks)).rawValue
                }
                line(level, lines)
            }
        }
    }

    /// A tap needs the full record, including names and masks. Rebuild just a local
    /// neighbourhood so search and parking can use the same model as a GPS lookup.
    func neighborhood(at point: CLLocationCoordinate2D, radius: Double = 600) throws -> (String, CityRiskMap)? {
        let rect = Self.region(at: point, radius: radius)
        guard let area = Coverage.visible(in: rect),
              let map = try readMap(code: area.code, rect: rect) else { return nil }
        return (area.code, map)
    }

    static func region(at point: CLLocationCoordinate2D, radius: Double = 600) -> MKMapRect {
        let center = MKMapPoint(point)
        let pad = radius * MKMapPointsPerMeterAtLatitude(point.latitude)
        return MKMapRect(x: center.x - pad, y: center.y - pad, width: 2 * pad, height: 2 * pad)
    }

    private struct Details: Decodable {
        let name, start, end: String
        let number, tickets: Int
        let fine: Int?
        let categories: [String]
        let weekdays: [Int]?
        let sweeping: String?
    }

    private func readMap(code: String, rect: MKMapRect? = nil, street: String? = nil) throws -> CityRiskMap? {
        let decoder = JSONDecoder()
        var records = [(Details, String, [[CLLocationCoordinate2D]], [UInt64])]()
        for tile in try tiles(code: code, in: rect, street: street) {
            guard let data = try data(for: tile) else { continue }
            try tile.read(data, in: rect) { key, lines, slots, info in
                let details = try decoder.decode(Details.self, from: Data(info))
                if let street, details.name != street { return }
                var paths: [[CLLocationCoordinate2D]] = []
                Self.readLines(lines) { paths.append($0.map(\.coordinate)) }
                var masks = Array(repeating: UInt64(0), count: 168)
                for i in stride(from: 0, to: slots.count, by: 9) {
                    masks[Int(slots[i])] = slots.loadUnaligned(fromByteOffset: i + 1, as: UInt64.self)
                }
                records.append((details, StreetTile.key(key), paths, masks))
            }
        }
        guard !records.isEmpty else { return nil }
        records.sort { ($0.0.name, $0.0.number, $0.1) < ($1.0.name, $1.0.number, $1.1) }
        var blocks = [StreetBlock]()
        var streets = [StreetEntry]()
        for (details, key, paths, masks) in records {
            if streets.last?.name != details.name {
                streets.append(StreetEntry(id: streets.count, name: details.name, blockIDs: []))
            }
            let streetID = streets.count - 1
            streets[streetID].blockIDs.append(blocks.count)
            blocks.append(StreetBlock(
                id: blocks.count, streetID: streetID, streetName: details.name, number: details.number,
                from: details.start, to: details.end, lines: paths, ticketCount: details.tickets,
                typicalFine: details.fine, topCategories: details.categories, masks: masks, key: key,
                weekdays: details.weekdays, sweeping: details.sweeping
            ))
        }
        let city = try metadata(code)
        return CityRiskMap(city: city.city, timeZone: city.timeZone, weeks: city.weeks,
                           coverageStart: city.coverageStart, coverageEnd: city.coverageEnd,
                           attribution: city.attribution, blocks: blocks, streets: streets,
                           citywide: city.citywide, streetsOnly: city.streetsOnly)
    }

    /// The build tool stores each path as a count followed by integer MKMapPoint pairs.
    static func readLines(_ bytes: UnsafeRawBufferPointer, _ body: ([MKMapPoint]) -> Void) {
        var offset = 0
        while offset + 4 <= bytes.count {
            let count = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            offset += 4
            guard count >= 2, offset + count * 8 <= bytes.count else { return }
            var points = [MKMapPoint]()
            points.reserveCapacity(count)
            for _ in 0..<count {
                let x = bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)
                let y = bytes.loadUnaligned(fromByteOffset: offset + 4, as: Int32.self)
                points.append(MKMapPoint(x: Double(x), y: Double(y)))
                offset += 8
            }
            body(points)
        }
    }

    private struct Row {
        let statement: OpaquePointer
        func integer(_ column: Int32) -> Int { Int(sqlite3_column_int(statement, column)) }
        func text(_ column: Int32) -> String { String(cString: sqlite3_column_text(statement, column)) }
        func bytes(_ column: Int32) -> UnsafeRawBufferPointer {
            UnsafeRawBufferPointer(start: sqlite3_column_blob(statement, column),
                                   count: Int(sqlite3_column_bytes(statement, column)))
        }
    }

    private func query(_ sql: String, rect: MKMapRect? = nil, values: [String] = [], body: (Row) throws -> Void) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw CityRiskMap.LoadError.invalid
        }
        defer { sqlite3_finalize(statement) }
        if let rect {
            for (i, value) in [rect.maxX, rect.minX, rect.maxY, rect.minY].enumerated() {
                sqlite3_bind_double(statement, Int32(i + 1), value)
            }
        }
        for (i, value) in values.enumerated() {
            let slot = Int32(i + (rect == nil ? 1 : 5))
            sqlite3_bind_text(statement, slot, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try body(Row(statement: statement))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw CityRiskMap.LoadError.invalid }
    }
}
