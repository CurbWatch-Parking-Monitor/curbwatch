import CoreLocation
import Foundation
import Synchronization

// MARK: - Placing a ticket on the map

/// A street key in the snapshot builder's form: "S SALINA ST" → base "SALINA ST",
/// direction "S" (a leading, else trailing, N/S/E/W moves out when there are more than
/// two words).
struct StreetKey: Hashable, Sendable {
    var base: String
    var direction: String?

    /// "SALINA ST|S", or the base alone.
    var text: String { direction.map { "\(base)|\($0)" } ?? base }
}

/// Where a ticket's location text lands on the bundled street map. Never an invented point:
/// a pin only where the text names one (a corner).
enum TicketPlace: Equatable, Sendable {
    /// A house number on a known street: "123 S SALINA ST" → the 100 block of S Salina St.
    case block(StreetBlock)
    /// Two streets: "SALINA ST & E FAYETTE ST" → the S Salina St block that meets E Fayette St
    /// there, and the meeting point.
    case corner(StreetBlock, crossing: StreetEntry, point: CLLocationCoordinate2D)
    /// A street without a usable number ("WAVERLY AVE"): the whole street.
    case street(StreetEntry)
    /// Unknown, or ambiguous ("ADAMS ST", with both E and W Adams St): listed, not mapped.
    case unplaced

    /// The blocks to draw bold.
    var highlightedBlockIDs: [Int] {
        switch self {
        case .block(let block), .corner(let block, _, _): [block.id]
        case .street(let street): street.blockIDs
        case .unplaced: []
        }
    }

    /// A pin, only where the ticket names a point.
    var pin: CLLocationCoordinate2D? {
        if case .corner(_, _, let point) = self { point } else { nil }
    }

    var isMappable: Bool { self != .unplaced }

    /// "On the 100 block of S Salina St", "Near S Salina St and E Fayette St",
    /// "Somewhere on Waverly Ave", "Couldn't place this on the map".
    var caption: String {
        switch self {
        case .block(let block):
            block.number > 0
                ? String(localized: "On the \(block.number) block of \(block.streetName)")
                : String(localized: "On \(block.streetName)")
        case .corner(let block, let crossing, _):
            String(localized: "Near \(block.streetName) and \(crossing.name)")
        case .street(let street):
            String(localized: "Somewhere on \(street.name)")
        case .unplaced:
            String(localized: "Couldn't place this on the map")
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.block(a), .block(b)): a == b
        case let (.corner(a, crossingA, pointA), .corner(b, crossingB, pointB)):
            a == b && crossingA == crossingB && pointA.latitude == pointB.latitude && pointA.longitude == pointB.longitude
        case let (.street(a), .street(b)): a == b
        case (.unplaced, .unplaced): true
        default: false
        }
    }
}


/// Places ticket location text on the bundled city map, with the snapshot builder's rules
/// (`ios/Tools/build_risk_snapshot.py`) rebuilt from `StreetEntry.name`:
///
/// 1. Uppercase; split an intersection on "&", "/", "@" or a whole-word AT / AND.
/// 2. Key each side with `key(_:)`. A side resolves to the exact key if a street has it;
///    else to the one street with that base; else to nothing (two or more is ambiguous:
///    unplaced, never guessed).
/// 3. One side with a leading house number: the block `n / 100 * 100` if the street has it,
///    else its nearest block within 100 (ties to the lower number), else `.street`. No
///    number: `.street`.
/// 4. Two sides: candidates are the directed key if the text gives a direction that exists,
///    else every key with that base. The closest pair of line points between a side-A
///    block and a side-B block within `cornerReach` metres is the corner; side A's block
///    holding that point is the block. Too far apart: side A as a single address.
///
/// Details of this build: "/" between two digits ("123 1/2 MAIN ST") is a house number, not
/// an intersection. Lines are compared segment to segment, so streets that cross between
/// two drawn points still meet; on a tie (a corner point two blocks share) the first block
/// in the street's own order wins, which is the lower-numbered one. When the corner fails,
/// side A is placed as a single address, then side B; with neither, unplaced.
///
/// Built once when the city loads (about 1,000 names) and kept by `RiskModel`. Results are
/// cached by location text; it is safe to use from any thread.
final class TicketLocator: Sendable {
    /// The builder's aliases plus the city data's spellings (TERR, LA, BL, CIRCLE, TPKE).
    /// Keys stay unique for all 1,049 bundled streets with these.
    static let aliases: [String: String] = [
        "STREET": "ST", "AVENUE": "AVE", "AV": "AVE", "BOULEVARD": "BLVD", "BL": "BLVD",
        "ROAD": "RD", "DRIVE": "DR", "LANE": "LN", "LA": "LN", "COURT": "CT", "PLACE": "PL",
        "TERRACE": "TER", "TERR": "TER", "PARKWAY": "PKWY", "CIRCLE": "CIR",
        "TURNPIKE": "TPK", "TPKE": "TPK", "NORTH": "N", "SOUTH": "S", "EAST": "E", "WEST": "W",
    ]
    /// How far apart two streets' lines may be and still meet at a corner.
    static let cornerReach: Double = 30
    /// Location texts remembered; beyond this the cache starts over.
    static let cacheLimit = 512

    private static let directions: Set<String> = ["N", "S", "E", "W"]
    private static let metresPerDegree = 111_195.0

    private let city: CityRiskMap
    private let cache = Mutex<[String: TicketPlace]>([:])
    /// Street index in `city.streets` by `key(name).text`.
    private let streetByKey: [String: Int]
    /// Street indexes by key base, in city order.
    private let streetsByBase: [String: [Int]]
    private let blocksByID: [Int: StreetBlock]

    init(city: CityRiskMap) {
        self.city = city
        var byKey: [String: Int] = [:]
        var byBase: [String: [Int]] = [:]
        for (index, street) in city.streets.enumerated() {
            let key = Self.key(street.name)
            guard !key.base.isEmpty else { continue }
            if byKey[key.text] == nil { byKey[key.text] = index }
            byBase[key.base, default: []].append(index)
        }
        streetByKey = byKey
        streetsByBase = byBase
        blocksByID = Dictionary(city.blocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func place(for location: String) -> TicketPlace {
        if let known = cache.withLock({ $0[location] }) { return known }
        let place = resolve(location)
        cache.withLock { cache in
            if cache.count >= Self.cacheLimit { cache.removeAll() }
            cache[location] = place
        }
        return place
    }

    /// The snapshot builder's `street_key` with `aliases`: house numbers and ranges, BLOCK,
    /// BLK, OF and REAR removed; non-alphanumerics to spaces; then the direction split.
    static func key(_ text: String) -> StreetKey {
        var words = StreetWords.words(in: text, dropping: StreetWords.snapshotDropped, aliases: aliases)
        var direction: String?
        if words.count > 2, directions.contains(words[0]) {
            direction = words.removeFirst()
        } else if words.count > 2, let last = words.last, directions.contains(last) {
            direction = words.removeLast()
        }
        return StreetKey(base: words.joined(separator: " "), direction: direction)
    }

    /// The leading house number (`^\s*(\d+)`), not rounded; nil when the text starts otherwise.
    static func houseNumber(in text: String) -> Int? {
        let digits = text.drop(while: \.isWhitespace).prefix(while: { $0.isASCII && $0.isNumber })
        return digits.isEmpty ? nil : Int(digits)
    }

    /// One part, or the two sides of an intersection, trimmed.
    static func sides(of text: String) -> [String] {
        let upper = text.uppercased()
        let range = NSRange(upper.startIndex..., in: upper)
        var parts: [String] = []
        var start = upper.startIndex
        for match in separator.matches(in: upper, range: range) {
            guard let found = Range(match.range, in: upper) else { continue }
            parts.append(String(upper[start..<found.lowerBound]))
            start = found.upperBound
        }
        parts.append(String(upper[start...]))
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// "&", "@", "/" (unless between two digits) and the whole words AT and AND.
    private static let separator = try! NSRegularExpression(pattern: #"&|@|(?<!\d)/|/(?!\d)|\bAT\b|\bAND\b"#)

    // MARK: Resolving

    private func resolve(_ location: String) -> TicketPlace {
        let parts = Self.sides(of: location)
        guard let first = parts.first else { return .unplaced }
        if parts.count >= 2 {
            if let corner = corner(parts[0], parts[1]) { return corner }
            for part in parts.prefix(2) {
                let place = address(part)
                if place != .unplaced { return place }
            }
            return .unplaced
        }
        return address(first)
    }

    /// The street a single address names: its exact key, else the only street with its base.
    private func street(for text: String) -> Int? {
        let key = Self.key(text)
        guard !key.base.isEmpty else { return nil }
        if let exact = streetByKey[key.text] { return exact }
        let sameBase = streetsByBase[key.base] ?? []
        return sameBase.count == 1 ? sameBase[0] : nil
    }

    /// A corner's candidate streets for one side: the directed key when the text gives one
    /// that exists, else every street sharing the base.
    private func cornerStreets(for text: String) -> [Int] {
        let key = Self.key(text)
        guard !key.base.isEmpty else { return [] }
        if key.direction != nil, let exact = streetByKey[key.text] { return [exact] }
        return streetsByBase[key.base] ?? []
    }

    private func blocks(of streetIndex: Int) -> [StreetBlock] {
        city.streets[streetIndex].blockIDs.compactMap { blocksByID[$0] }
    }

    private func address(_ text: String) -> TicketPlace {
        guard let streetIndex = street(for: text) else { return .unplaced }
        let street = city.streets[streetIndex]
        guard let number = Self.houseNumber(in: text) else { return .street(street) }
        let target = number / 100 * 100
        let blocks = blocks(of: streetIndex)
        if let exact = blocks.first(where: { $0.number == target }) { return .block(exact) }
        let nearest = blocks.min { lhs, rhs in
            let left = abs(lhs.number - target), right = abs(rhs.number - target)
            return left != right ? left < right : lhs.number < rhs.number
        }
        if let nearest, abs(nearest.number - target) <= 100 { return .block(nearest) }
        return .street(street)
    }

    private func corner(_ sideA: String, _ sideB: String) -> TicketPlace? {
        let streetsA = cornerStreets(for: sideA)
        let streetsB = cornerStreets(for: sideB).filter { !streetsA.contains($0) }
        guard !streetsA.isEmpty, !streetsB.isEmpty else { return nil }
        let blocksB = streetsB.map { (street: city.streets[$0], blocks: blocks(of: $0)) }
        let reach = Self.cornerReach
        var best: (distance: Double, block: StreetBlock, crossing: StreetEntry, point: CLLocationCoordinate2D)?
        for streetA in streetsA {
            for blockA in blocks(of: streetA) {
                for (streetB, candidates) in blocksB {
                    for blockB in candidates where Self.boxes(blockA, blockB, within: reach) {
                        guard let meeting = Self.closest(blockA, blockB) else { continue }
                        if meeting.distance <= reach, meeting.distance < (best?.distance ?? .infinity) - 1e-9 {
                            best = (meeting.distance, blockA, streetB, meeting.point)
                        }
                    }
                }
            }
        }
        guard let best else { return nil }
        return .corner(best.block, crossing: best.crossing, point: best.point)
    }

    // MARK: Geometry (flat-earth metres, as `CityRiskMap.candidates`)

    private static func boxes(_ a: StreetBlock, _ b: StreetBlock, within metres: Double) -> Bool {
        let latitudePad = metres / metresPerDegree
        let longitudePad = metres / max(metresPerDegree * cos(a.minLatitude * .pi / 180), 1)
        return a.minLatitude - latitudePad <= b.maxLatitude && b.minLatitude - latitudePad <= a.maxLatitude
            && a.minLongitude - longitudePad <= b.maxLongitude && b.minLongitude - longitudePad <= a.maxLongitude
    }

    /// The closest approach between two blocks' lines, and the point on block A where it is.
    private static func closest(_ a: StreetBlock, _ b: StreetBlock) -> (distance: Double, point: CLLocationCoordinate2D)? {
        let origin = a.lines.first?.first ?? a.center
        let scale = metresPerDegree * cos(origin.latitude * .pi / 180)
        func local(_ point: CLLocationCoordinate2D) -> SIMD2<Double> {
            SIMD2((point.longitude - origin.longitude) * scale, (point.latitude - origin.latitude) * metresPerDegree)
        }
        func coordinate(_ point: SIMD2<Double>) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: origin.latitude + point.y / metresPerDegree, longitude: origin.longitude + point.x / scale)
        }
        var best: (distance: Double, point: SIMD2<Double>, exact: CLLocationCoordinate2D?)?
        for lineA in a.lines {
            for lineB in b.lines {
                for i in 1..<max(lineA.count, 1) where lineA.count >= 2 {
                    let p0 = local(lineA[i - 1]), p1 = local(lineA[i])
                    for j in 1..<max(lineB.count, 1) where lineB.count >= 2 {
                        let q0 = local(lineB[j - 1]), q1 = local(lineB[j])
                        let (s, pointA, pointB) = segmentClosest(p0, p1, q0, q1)
                        let distance = ((pointA - pointB) * (pointA - pointB)).sum().squareRoot()
                        if distance < (best?.distance ?? .infinity) - 1e-9 {
                            // A shared drawn point is reported exactly, not through the projection.
                            let exact: CLLocationCoordinate2D? = s == 0 ? lineA[i - 1] : s == 1 ? lineA[i] : nil
                            best = (distance, pointA, exact)
                        }
                    }
                }
            }
        }
        guard let best else { return nil }
        return (best.distance, best.exact ?? coordinate(best.point))
    }

    /// Closest points between segments p0–p1 and q0–q1 (Ericson, Real-Time Collision
    /// Detection 5.1.9): the parameter along p, and both points.
    private static func segmentClosest(
        _ p0: SIMD2<Double>, _ p1: SIMD2<Double>, _ q0: SIMD2<Double>, _ q1: SIMD2<Double>
    ) -> (Double, SIMD2<Double>, SIMD2<Double>) {
        func dot(_ u: SIMD2<Double>, _ v: SIMD2<Double>) -> Double { (u * v).sum() }
        let d1 = p1 - p0, d2 = q1 - q0, r = p0 - q0
        let a = dot(d1, d1), e = dot(d2, d2), f = dot(d2, r)
        let epsilon = 1e-12
        var s = 0.0, t = 0.0
        if a <= epsilon && e <= epsilon {
            return (0, p0, q0)
        }
        if a <= epsilon {
            t = min(max(f / e, 0), 1)
        } else {
            let c = dot(d1, r)
            if e <= epsilon {
                s = min(max(-c / a, 0), 1)
            } else {
                let b = dot(d1, d2)
                let denominator = a * e - b * b
                s = denominator > epsilon ? min(max((b * f - c * e) / denominator, 0), 1) : 0
                t = (b * s + f) / e
                if t < 0 {
                    t = 0
                    s = min(max(-c / a, 0), 1)
                } else if t > 1 {
                    t = 1
                    s = min(max((b - c) / a, 0), 1)
                }
            }
        }
        return (s, p0 + d1 * s, q0 + d2 * t)
    }
}
