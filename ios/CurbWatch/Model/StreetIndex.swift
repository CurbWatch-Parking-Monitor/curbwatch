import MapKit
import SQLite3

/// Read-only map data. Each render worker opens its own connection. No plate,
/// account, parking or location data is written to the index.
final class StreetIndex {
    private let db: OpaquePointer
    private var cities: [String: CityRiskMap] = [:]

    init() throws {
        var handle: OpaquePointer?
        guard let url = Bundle.main.url(forResource: "streets", withExtension: "sqlite"),
              sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle
        else {
            sqlite3_close(handle)
            throw CityRiskMap.LoadError.missing
        }
        db = handle
        try query("SELECT code, snapshot FROM cities") { row in
            let data = Data(row.text(1).utf8)
            cities[row.text(0)] = try CityRiskMap(snapshot: JSONDecoder().decode(RiskSnapshot.self, from: data))
        }
    }

    deinit { sqlite3_close(db) }

    /// Slots are sparse, sorted pairs of a weekday-hour byte and a 64-bit history mask.
    /// Only the requested hours are needed to draw the map.
    func draw(in rect: MKMapRect, window: HourWindow, overrides: [String: Int],
              line: (Int, UnsafeRawBufferPointer) -> Void) throws {
        var shifts = [String: [Int]]()
        for (code, city) in cities {
            var table = Array(repeating: -1, count: 168)
            for offset in 0..<window.hourCount {
                let hour = window.startHour + offset
                let slot = ((window.weekday * 24) + hour) % 168
                table[slot] = city.alignmentShift(daysLater: hour / 24, after: window.weekday)
            }
            shifts[code] = table
        }
        try query("""
            SELECT city, key, lines, slots FROM extent JOIN ink USING(id)
            WHERE x0 <= ? AND x1 >= ? AND y0 <= ? AND y1 >= ?
            """, rect: rect) { row in
            let code = row.text(0)
            guard let city = cities[code], let table = shifts[code] else { return }
            let slots = row.bytes(3)
            let level: Int
            if !overrides.isEmpty, let fresh = overrides[row.text(1)] {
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
            line(level, row.bytes(2))
        }
    }

    /// A tap needs the full record, including names and masks. Rebuild just a local
    /// neighbourhood so search and parking can use the same model as a GPS lookup.
    func neighborhood(at point: CLLocationCoordinate2D, radius: Double = 600) throws -> (String, CityRiskMap)? {
        let center = MKMapPoint(point)
        let pad = radius * MKMapPointsPerMeterAtLatitude(point.latitude)
        let rect = MKMapRect(x: center.x - pad, y: center.y - pad, width: 2 * pad, height: 2 * pad)
        var blocks: [StreetBlock] = []
        var streets: [StreetEntry] = []
        var code: String?
        try query("""
            SELECT city, key, lines, slots, street, number, first, last, tickets, fine, categories, weekdays
            FROM extent JOIN ink USING(id) JOIN details USING(id)
            WHERE x0 <= ? AND x1 >= ? AND y0 <= ? AND y1 >= ?
            ORDER BY street, number, id
            """, rect: rect) { row in
            code = row.text(0)
            let name = row.text(4)
            if streets.last?.name != name {
                streets.append(StreetEntry(id: streets.count, name: name, blockIDs: []))
            }
            let streetID = streets.count - 1
            streets[streetID].blockIDs.append(blocks.count)
            var paths: [[CLLocationCoordinate2D]] = []
            Self.readLines(row.bytes(2)) { points in
                paths.append(points.map(\.coordinate))
            }
            let slots = row.bytes(3)
            var masks = Array(repeating: UInt64(0), count: 168)
            for i in stride(from: 0, to: slots.count, by: 9) {
                masks[Int(slots[i])] = slots.loadUnaligned(fromByteOffset: i + 1, as: UInt64.self)
            }
            blocks.append(StreetBlock(
                id: blocks.count, streetID: streetID, streetName: name, number: row.integer(5),
                from: row.text(6), to: row.text(7), lines: paths, ticketCount: row.integer(8),
                typicalFine: sqlite3_column_type(row.statement, 9) == SQLITE_NULL ? nil : row.integer(9),
                topCategories: try JSONDecoder().decode([String].self, from: Data(row.text(10).utf8)),
                masks: masks, key: row.text(1),
                weekdays: sqlite3_column_type(row.statement, 11) == SQLITE_NULL
                    ? nil : try JSONDecoder().decode([Int].self, from: Data(row.text(11).utf8))
            ))
        }
        guard let code, let city = cities[code] else { return nil }
        return (code, CityRiskMap(city: city.city, timeZone: city.timeZone, weeks: city.weeks,
                                  coverageStart: city.coverageStart, coverageEnd: city.coverageEnd,
                                  attribution: city.attribution, blocks: blocks, streets: streets))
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

    private func query(_ sql: String, rect: MKMapRect? = nil, body: (Row) throws -> Void) throws {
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
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try body(Row(statement: statement))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw CityRiskMap.LoadError.invalid }
    }
}
