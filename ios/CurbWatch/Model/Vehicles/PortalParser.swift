import Foundation

// MARK: - Portal parsing (pure, unit-tested against research/fixtures)

/// The pure half of the port of `backend/portal.py`. Nothing here touches the network.
enum PortalParser {
    /// What a search answer asks for next.
    enum SearchAnswer: Equatable, Sendable {
        /// The raw tickets; empty means no tickets (`{"tickets": []}` or the
        /// `$("#no_tickets_found").modal();` script).
        case tickets([JSONValue])
        /// A `redirect(...)` to one ticket's detail: GET `cmd=get_ticket_detail&ticketid=…`.
        case detail(ticketID: String)
    }

    static let sessionCookieName = "AW9_CSRF"

    /// The AW9_CSRF cookie's value, percent-decoded (bad escapes left as they are), from the
    /// cookies the session page set. Nil when missing or empty.
    static func sessionToken(from cookies: [HTTPCookie]) -> String? {
        // As the backend: the first AW9_CSRF cookie in the jar, whatever its domain or path.
        guard let cookie = cookies.first(where: { $0.name == sessionCookieName }) else { return nil }
        let token = percentDecoded(cookie.value)
        return token.isEmpty ? nil : token
    }

    /// The search POST body: two parts, `ticket_plate_vin` then `formid=ticket_search_form`,
    /// no filename, no per-part Content-Type, CRLF line endings, closing `--{boundary}--\r\n`.
    /// 247 bytes for TEST123 with a 32-character boundary (backend.md §1).
    static func searchBody(plate: String, boundary: String) -> Data {
        var body = ""
        for (name, value) in [("ticket_plate_vin", plate), ("formid", "ticket_search_form")] {
            body += "--\(boundary)\r\n"
            body += "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n"
            body += "\(value)\r\n"
        }
        body += "--\(boundary)--\r\n"
        return Data(body.utf8)
    }

    /// Reads a search answer by its body, never its Content-Type (backend.md §2):
    /// JSON object with a `tickets` array → `.tickets`; JSON that isn't an object →
    /// `.unexpectedResponse`; text matching `^redirect\s*\(` (after trimming) with `ticketid=`
    /// and a `cmd` that is missing or "detail" → `.detail` (unescape `\/` and HTML entities
    /// first; the JSON form `{"data": "redirect(…)"}` too); exactly
    /// `$("#no_tickets_found").modal()` with an optional `;` and either quote → `.tickets([])`;
    /// other text → `.pageInsteadOfData`; any other object → `.unrecognizedSearchResponse`.
    static func searchAnswer(from body: Data) throws(PortalError) -> SearchAnswer {
        let payload = try payload(from: body)
        if case .array(let tickets)? = payload["tickets"] {
            return .tickets(tickets)
        }
        if case .string(let data)? = payload["data"], data.contains("redirect"), let ticketID = detailTicketID(in: data) {
            return .detail(ticketID: ticketID)
        }
        // Only an explicit empty list or the no-tickets script is an empty result. Error text
        // that says "No tickets found" must not authorize saving an unchecked plate.
        throw .unrecognizedSearchResponse
    }

    /// The `ticket` object of a detail answer, else `.unrecognizedSearchResponse` (or the
    /// same text errors as `searchAnswer`).
    static func detailTicket(from body: Data) throws(PortalError) -> JSONValue {
        let payload = try payload(from: body)
        guard let ticket = payload["ticket"], case .object = ticket else { throw .unrecognizedSearchResponse }
        return ticket
    }

    /// The port of `normalize_ticket`: ticket number, then the plate check against
    /// `expectedPlate` (a missing plate passes here), then amounts and issue time. Any
    /// failure rejects the whole search for that plate. Wrong-typed containers throw
    /// `.invalidTicketData`. Fixtures: ticket_*.json → expected/*.normalized.json.
    static func normalize(_ raw: JSONValue, expectedPlate: String) throws(PortalError) -> PortalTicket {
        // Python raises AttributeError/TypeError for these; the collector then reports
        // "Unable to process ticket data".
        guard case .object = raw else { throw .invalidTicketData }

        let number = raw["ticket_number"]?.truthy.map { $0.pythonString.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !number.isEmpty else { throw .missingTicketNumber }

        let actualPlate = ticketPlate(raw)
        if !expectedPlate.isEmpty, !actualPlate.isEmpty, actualPlate != expectedPlate {
            throw .differentPlate
        }

        // `raw.get("violations") or ([raw["violation"]] if raw.get("violation") else [])`
        let violations: [JSONValue]
        if let list = raw["violations"]?.truthy {
            guard case .array(let items) = list else { throw .invalidTicketData }
            violations = items
        } else if let single = raw["violation"]?.truthy {
            violations = [single]
        } else {
            violations = []
        }
        var descriptions: [String] = []
        for violation in violations {
            guard case .object(let fields) = violation else { throw .invalidTicketData }
            if let text = fields["display_text"]?.truthy {
                descriptions.append(text.pythonString)
            } else if let type = fields["type"]?.truthy {
                guard case .object(let typeFields) = type else { throw .invalidTicketData }
                descriptions.append(typeFields["display_text"]?.truthy?.pythonString ?? "")
            } else {
                descriptions.append("")
            }
        }
        var seen = Set<String>()
        let violation = descriptions.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "; ")

        let location: [String: JSONValue]
        if let value = raw["location"]?.truthy {
            guard case .object(let fields) = value else { throw .invalidTicketData }
            location = fields
        } else {
            location = [:]
        }

        // A list or object can't be a dictionary key in Python: TypeError.
        switch raw["tstatusid"] {
        case .array?, .object?: throw .invalidTicketData
        default: break
        }
        let status = status(of: raw)

        let locationName = (location["description"]?.truthy ?? location["display_text"]?.truthy)?.pythonString ?? "Unknown location"
        let issuedAt = try issueTime(raw["issue_date"])
        // The amounts in the backend's order: fines, balance, surcharges, additional fees.
        let fine = try total(violations.map { $0["amount"] })
        let balance = try cents(raw["balance"])
        let surcharges = try total(try amounts(in: raw["surcharges"]))
        let fees = try total(try amounts(in: raw["uplifts"]))

        return PortalTicket(
            number: number,
            issuedAt: issuedAt,
            violation: violation.isEmpty ? "Parking violation" : violation,
            locationName: locationName,
            locationID: location["locationid"]?.truthy?.pythonString ?? "",
            streetKey: streetKey(locationName),
            fineCents: fine,
            surchargeCents: surcharges,
            additionalFeesCents: fees,
            balanceCents: balance,
            statusID: status.id,
            status: status.label
        )
    }

    /// `PlateText.cleaned(str(raw["plate_number"] or ""))`: "" when the ticket names no plate.
    static func ticketPlate(_ raw: JSONValue) -> String {
        raw["plate_number"]?.truthy.map { PlateText.cleaned($0.pythonString) } ?? ""
    }

    /// `cents()`: `$numberDecimal`, else `$numberInt`, strings (trimmed) and numbers, ×100,
    /// banker's rounding to a whole cent. Missing/null/""/0/false/{} → 0, `$numberDouble` → 0
    /// (as the backend). "abc", "$25.00", "1,000.00", "NaN", "Infinity" and `true` throw
    /// `.invalidAmount`. Fixture: derived_cents_cases.json.
    static func cents(_ value: JSONValue?) throws(PortalError) -> Int {
        var value = value
        // `value.get("$numberDecimal", value.get("$numberInt"))`: a present-but-null
        // $numberDecimal wins over $numberInt, as in Python.
        if case .object(let members)? = value {
            value = members["$numberDecimal"] ?? members["$numberInt"]
        }
        // `Decimal(str(value or 0))`
        guard let value, value.isTruthy else { return 0 }
        guard case .finite(let number)? = PythonDecimal(value.pythonString),
              let cents = number.roundedHalfEven(scaledBy: 2)
        else { throw .invalidAmount }
        return cents
    }

    /// `issue_time()`: epoch milliseconds (true UTC) from `{"$date":{"$numberLong"}}`,
    /// `{"$date": n}`, numbers and all-digit strings; ISO text with an offset as given; ISO
    /// text without one in America/New_York (repeated hour → the first, EDT; skipped hour →
    /// the pre-transition offset). Null/"" → nil. Anything else throws `.invalidIssueDate`.
    /// Fixture: derived_issue_time_cases.json.
    static func issueTime(_ value: JSONValue?) throws(PortalError) -> Date? {
        guard var value else { return nil }
        switch value {
        case .null, .string(""): return nil
        default: break
        }
        if case .object(let members) = value {
            value = members["$date"] ?? value
            if case .object(let inner) = value {
                value = inner["$numberLong"] ?? .null
            }
        }
        switch value {
        case .number(let literal):
            // `int(value) / 1000`: an int as is, a float truncated toward zero.
            if let milliseconds = Int(literal) {
                return try epoch(milliseconds: milliseconds)
            }
            guard let double = Double(literal), double.isFinite,
                  let milliseconds = Int(exactly: double.rounded(.towardZero))
            else { throw .invalidIssueDate }
            return try epoch(milliseconds: milliseconds)
        case .bool(let flag):
            // A Python bool is an int: `int(True) / 1000`.
            return try epoch(milliseconds: flag ? 1 : 0)
        case .string(let text) where !text.isEmpty && text.utf8.allSatisfy({ (0x30...0x39).contains($0) }):
            guard let milliseconds = Int(text) else { throw .invalidIssueDate }
            return try epoch(milliseconds: milliseconds)
        default:
            // `datetime.fromisoformat(str(value).replace("Z", "+00:00"))`
            let text = value.pythonString.replacing("Z", with: "+00:00")
            guard let date = ISODateTime(text)?.date(defaultZone: syracuseTime) else { throw .invalidIssueDate }
            return date
        }
    }

    /// Numeric status codes take precedence over portal text. Pending adjudication
    /// also accepts the string "13". Otherwise `tstatus`, then `status.display_text`, then
    /// `status.description` (or a plain-string `status`), then "Status N", then "Unknown".
    /// Fixture: derived_status_cases.json.
    static func status(of raw: JSONValue) -> (id: Int?, label: String) {
        let statusID = raw["tstatusid"]
        let id = integralID(statusID)
        if id == PortalTicket.pendingStatusID {
            return (id, PortalTicket.pendingLabel)
        }
        if case .number? = statusID, let id, let label = statusLabels[id] {
            return (id, label)
        }
        let statusObject = raw["status"]?.truthy ?? .object([:])
        let supplied: JSONValue?
        if case .object(let fields) = statusObject {
            supplied = fields["display_text"]?.truthy ?? fields["description"]
        } else {
            supplied = .string(statusObject.pythonString)
        }
        if let text = raw["tstatus"]?.truthy ?? supplied?.truthy {
            return (id, text.pythonString)
        }
        if let statusID, statusID != .null {
            return (id, "Status \(statusID.pythonString)")
        }
        return (id, "Unknown")
    }

    /// The backend's `street_key`: house numbers and ranges, BLOCK, BLK and OF removed,
    /// non-alphanumerics to spaces, the backend's aliases (STREET→ST, NORTH→N, …).
    /// "100 BLK OF S SALINA ST" → "S SALINA ST". Fixture: derived_street_key_cases.json.
    static func streetKey(_ location: String) -> String {
        StreetWords.words(in: location, dropping: StreetWords.backendDropped, aliases: backendAliases).joined(separator: " ")
    }

    static let backendAliases: [String: String] = [
        "STREET": "ST", "AVENUE": "AVE", "AV": "AVE", "BOULEVARD": "BLVD", "ROAD": "RD", "DRIVE": "DR",
        "LANE": "LN", "COURT": "CT", "PLACE": "PL", "TERRACE": "TER", "PARKWAY": "PKWY",
        "NORTH": "N", "SOUTH": "S", "EAST": "E", "WEST": "W",
    ]

    static let statusLabels: [Int: String] = [
        PortalTicket.paidStatusID: "Paid in full",
        PortalTicket.dismissedStatusID: "Adjudication dismissed",
        PortalTicket.pendingStatusID: PortalTicket.pendingLabel,
        PortalTicket.sustainedStatusID: "Adjudication sustained",
    ]

    // MARK: Helpers

    /// Syracuse time, for issue times sent without an offset (`config.TIMEZONE`).
    static let syracuseTime = TimeZone(identifier: "America/New_York")!

    /// The backend's `payload()`: JSON first, then the two script answers, else an error.
    private static func payload(from body: Data) throws(PortalError) -> [String: JSONValue] {
        if let json = try? JSONValue(jsonData: body) {
            guard case .object(let members) = json else { throw .unexpectedResponse }
            return members
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if isRedirectScript(text) {
            return ["data": .string(text.replacing("\\/", with: "/"))]
        }
        if isNoTicketsScript(text) {
            return ["tickets": .array([])]
        }
        throw .pageInsteadOfData
    }

    /// `re.match(r"^redirect\s*\(", text)`
    private static func isRedirectScript(_ text: String) -> Bool {
        guard text.hasPrefix("redirect") else { return false }
        return text.dropFirst("redirect".count).drop(while: \.isWhitespace).first == "("
    }

    /// `re.fullmatch(r"""\$\(["']#no_tickets_found["']\)\.modal\(\);?""", text)`
    private static func isNoTicketsScript(_ text: String) -> Bool {
        var rest = Substring(text)
        func take(_ prefix: String) -> Bool {
            guard rest.hasPrefix(prefix) else { return false }
            rest = rest.dropFirst(prefix.count)
            return true
        }
        func takeQuote() -> Bool { take("\"") || take("'") }
        guard take("$("), takeQuote(), take("#no_tickets_found"), takeQuote(), take(").modal()") else { return false }
        _ = take(";")
        return rest.isEmpty
    }

    /// The ticket id a `redirect(...)` names, when its `cmd` is missing or "detail" (any other
    /// command, a payment page for one, is never followed).
    private static func detailTicketID(in data: String) -> String? {
        let text = htmlUnescaped(data)
        // `u.split("?", 1)[-1].split("'", 1)[0].split('"', 1)[0]`
        var query = Substring(text)
        if let mark = query.firstIndex(of: "?") { query = query[query.index(after: mark)...] }
        if let quote = query.firstIndex(of: "'") { query = query[..<quote] }
        if let quote = query.firstIndex(of: "\"") { query = query[..<quote] }
        let command = queryValues(String(query))["cmd"]?.first ?? "detail"
        guard command == "detail", let match = text.firstMatch(of: /ticketid=([0-9]+)/) else { return nil }
        return String(match.output.1)
    }

    /// Python's `parse_qs` with its defaults: `&`-separated, blank values and fields without
    /// "=" dropped, `+` and percent escapes decoded.
    static func queryValues(_ query: String) -> [String: [String]] {
        var values: [String: [String]] = [:]
        for field in query.split(separator: "&", omittingEmptySubsequences: true) {
            guard let equals = field.firstIndex(of: "=") else { continue }
            let value = field[field.index(after: equals)...]
            guard !value.isEmpty else { continue }
            let name = percentDecoded(field[..<equals].replacing("+", with: " "))
            values[name, default: []].append(percentDecoded(value.replacing("+", with: " ")))
        }
        return values
    }

    /// Python's `urllib.parse.unquote`: each valid `%XX` becomes its byte, anything else is
    /// kept as is, and the bytes are read as UTF-8 with U+FFFD for bad sequences.
    static func percentDecoded(_ text: some StringProtocol) -> String {
        let utf8 = Array(text.utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(utf8.count)
        var index = 0
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: byte - 0x30
            case 0x41...0x46: byte - 0x41 + 10
            case 0x61...0x66: byte - 0x61 + 10
            default: nil
            }
        }
        while index < utf8.count {
            if utf8[index] == UInt8(ascii: "%"), index + 2 < utf8.count,
               let high = hex(utf8[index + 1]), let low = hex(utf8[index + 2]) {
                bytes.append(high << 4 | low)
                index += 3
            } else {
                bytes.append(utf8[index])
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Python's `html.unescape` for what a redirect can carry: numeric references, and the
    /// named ones a URL or script uses (`&amp;`, `&quot;`, `&#39;`, …; the legacy forms of
    /// amp, lt, gt and quot without the semicolon too).
    static func htmlUnescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}"]
        let legacy = ["amp", "quot", "lt", "gt"]
        var result = ""
        var rest = Substring(text)
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            rest = rest[rest.index(after: ampersand)...]
            if rest.first == "#" {
                var digits = rest.dropFirst()
                let isHex = digits.first == "x" || digits.first == "X"
                if isHex { digits = digits.dropFirst() }
                let run = digits.prefix(while: { isHex ? $0.isHexDigit : ("0"..."9").contains($0) })
                if !run.isEmpty, let code = UInt32(run, radix: isHex ? 16 : 10) {
                    let scalar = Unicode.Scalar(code).flatMap { $0.value == 0 ? nil : $0 } ?? "\u{FFFD}"
                    result.unicodeScalars.append(scalar)
                    rest = digits[run.endIndex...]
                    if rest.first == ";" { rest = rest.dropFirst() }
                    continue
                }
            } else if let semicolon = rest.prefix(8).firstIndex(of: ";"), let value = named[String(rest[..<semicolon])] {
                result += value
                rest = rest[rest.index(after: semicolon)...]
                continue
            } else if let name = legacy.first(where: { rest.hasPrefix($0) }) {
                result += named[name]!
                rest = rest.dropFirst(name.count)
                continue
            }
            result += "&"
        }
        result += rest
        return result
    }

    /// An integer id from an integral number or numeric text ("19", " 19 ", 19.0); nil otherwise.
    private static func integralID(_ value: JSONValue?) -> Int? {
        let text: String
        switch value {
        case .number(let literal)?: text = literal
        case .string(let string)?: text = string
        default: return nil
        }
        guard case .finite(let number)? = PythonDecimal(text) else { return nil }
        return number.exactInteger
    }

    /// The items' `amount`s from `raw.get(key) or []`; a non-list or a non-object item is
    /// invalid ticket data (Python's AttributeError/TypeError).
    private static func amounts(in value: JSONValue?) throws(PortalError) -> [JSONValue?] {
        guard let list = value?.truthy else { return [] }
        guard case .array(let items) = list else { throw .invalidTicketData }
        var amounts: [JSONValue?] = []
        for item in items {
            guard case .object(let fields) = item else { throw .invalidTicketData }
            amounts.append(fields["amount"])
        }
        return amounts
    }

    private static func total(_ values: [JSONValue?]) throws(PortalError) -> Int {
        var sum = 0
        for value in values {
            let (next, overflow) = sum.addingReportingOverflow(try cents(value))
            guard !overflow else { throw .invalidAmount }
            sum = next
        }
        return sum
    }

    /// `datetime.fromtimestamp(ms / 1000, UTC)`, within the years 1 to 9999 as Python's datetime.
    private static func epoch(milliseconds: Int) throws(PortalError) -> Date {
        guard (-62_135_596_800_000...253_402_300_799_999).contains(milliseconds) else { throw .invalidIssueDate }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}

// MARK: - Street words

/// The word cleanup the backend's `street_key` and the snapshot builder's `street_key` share.
enum StreetWords {
    /// `\b(?:\d+[-–]?\d*|BLOCK|BLK|OF)\b`: house numbers and ranges, and block words.
    static let backendDropped = expression(#"\b(?:\d+[-–]?\d*|BLOCK|BLK|OF)\b"#)
    /// The snapshot builder's pattern, which also drops REAR.
    static let snapshotDropped = expression(#"\b(?:\d+[-–]?\d*|BLOCK|BLK|OF|REAR)\b"#)

    private static func expression(_ pattern: String) -> NSRegularExpression {
        // ICU's default word boundaries and \d (Unicode digits) behave as Python's re does here.
        try! NSRegularExpression(pattern: pattern)
    }

    /// Uppercase, drop what `dropping` matches, turn everything but A–Z, 0–9 and space into a
    /// space, split, and apply `aliases` word by word.
    static func words(in text: String, dropping pattern: NSRegularExpression, aliases: [String: String]) -> [String] {
        let upper = text.uppercased()
        let stripped = pattern.stringByReplacingMatches(
            in: upper, range: NSRange(upper.startIndex..., in: upper), withTemplate: " "
        )
        var cleaned = String.UnicodeScalarView()
        for scalar in stripped.unicodeScalars {
            let value = scalar.value
            let keep = (0x41...0x5A).contains(value) || (0x30...0x39).contains(value) || value == 0x20
            cleaned.append(keep ? scalar : " ")
        }
        return String(cleaned).split(separator: " ").map { aliases[String($0)] ?? String($0) }
    }
}

// MARK: - Python's Decimal, as far as the portal needs it

/// A number read with Python's `Decimal(str)` grammar (surrounding whitespace allowed;
/// `1.`, `.5`, `+5`, `1e2`, `1E-3`; `Inf`, `Infinity` and `NaN` in any case).
enum PythonDecimal: Equatable {
    /// ± digits × 10^exponent, exactly.
    struct Finite: Equatable {
        var negative: Bool
        /// ASCII digit values 0–9, leading zeros removed (empty for zero).
        var digits: [UInt8]
        var exponent: Int

        /// `int((self * 10^places).quantize(Decimal("1")))` with ROUND_HALF_EVEN; nil when it
        /// doesn't fit an Int.
        func roundedHalfEven(scaledBy places: Int) -> Int? {
            guard !digits.isEmpty else { return 0 }
            let (shift, overflow) = exponent.addingReportingOverflow(places)
            guard !overflow else { return exponent < 0 ? 0 : nil }
            var whole: [UInt8]
            var roundUp = false
            if shift >= 0 {
                guard digits.count + shift <= 19 else { return nil }
                whole = digits + Array(repeating: 0, count: shift)
            } else {
                let dropped = -shift
                if dropped > digits.count {
                    // Below 0.1 of a unit: rounds to zero.
                    whole = []
                } else {
                    whole = Array(digits[..<(digits.count - dropped)])
                    let fraction = digits[(digits.count - dropped)...]
                    let first = fraction.first ?? 0
                    let restIsZero = fraction.dropFirst().allSatisfy { $0 == 0 }
                    if first > 5 || (first == 5 && !restIsZero) {
                        roundUp = true
                    } else if first == 5 {
                        roundUp = (whole.last ?? 0) % 2 == 1
                    }
                }
            }
            var magnitude = 0
            for digit in whole {
                let (times, overflowA) = magnitude.multipliedReportingOverflow(by: 10)
                let (plus, overflowB) = times.addingReportingOverflow(Int(digit))
                guard !overflowA, !overflowB else { return nil }
                magnitude = plus
            }
            if roundUp {
                let (plus, overflow) = magnitude.addingReportingOverflow(1)
                guard !overflow else { return nil }
                magnitude = plus
            }
            return negative ? -magnitude : magnitude
        }

        /// The value when it is a whole number that fits an Int.
        var exactInteger: Int? {
            guard !digits.isEmpty else { return 0 }
            if exponent < 0 {
                let dropped = -exponent
                guard dropped <= digits.count, digits.suffix(dropped).allSatisfy({ $0 == 0 }) else { return nil }
            }
            return roundedHalfEven(scaledBy: 0)
        }
    }

    case finite(Finite)
    /// Infinity or NaN: never an amount.
    case special

    init?(_ raw: String) {
        let bytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        var index = 0
        func isDigit(_ at: Int) -> Bool { at < bytes.count && (0x30...0x39).contains(bytes[at]) }
        func digitRun() -> ArraySlice<UInt8> {
            let start = index
            while isDigit(index) { index += 1 }
            return bytes[start..<index]
        }
        var negative = false
        if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
            negative = bytes[index] == UInt8(ascii: "-")
            index += 1
        }
        let word = String(decoding: bytes[index...], as: UTF8.self).lowercased()
        if word == "inf" || word == "infinity" {
            self = .special
            return
        }
        for prefix in ["nan", "snan"] where word.hasPrefix(prefix) {
            guard word.dropFirst(prefix.count).allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            self = .special
            return
        }
        let integerPart = digitRun()
        var fractionPart: ArraySlice<UInt8> = []
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            fractionPart = digitRun()
        }
        guard !integerPart.isEmpty || !fractionPart.isEmpty else { return nil }
        var exponent = 0
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            var exponentNegative = false
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                exponentNegative = bytes[index] == UInt8(ascii: "-")
                index += 1
            }
            let exponentDigits = digitRun()
            guard !exponentDigits.isEmpty else { return nil }
            // Far beyond any amount either way; clamp instead of overflowing.
            let magnitude = exponentDigits.count > 12 ? 999_999_999_999 : Int(String(decoding: exponentDigits, as: UTF8.self))!
            exponent = exponentNegative ? -magnitude : magnitude
        }
        guard index == bytes.count else { return nil }
        var digits = (integerPart + fractionPart).map { $0 - 0x30 }
        exponent -= fractionPart.count
        while digits.first == 0 { digits.removeFirst() }
        self = .finite(Finite(negative: negative, digits: digits, exponent: exponent))
    }
}

// MARK: - Python's datetime.fromisoformat

/// The ISO 8601 forms Python 3.12's `datetime.fromisoformat` reads: `YYYY-MM-DD` or
/// `YYYYMMDD`, then optionally any one separator character and a time `HH[:MM[:SS[.f…]]]`
/// (or `HHMMSS`), then optionally an offset `±HH[:MM[:SS[.f]]]` (or `±HHMM`). ISO week
/// dates (`2024-W45-1`) aren't read.
struct ISODateTime {
    var year, month, day: Int
    var hour = 0, minute = 0, second = 0, microsecond = 0
    /// Seconds east of UTC; nil for a naive time.
    var offset: Int?

    init?(_ text: String) {
        let chars = Array(text.unicodeScalars)
        func number(_ range: Range<Int>) -> Int? {
            guard range.upperBound <= chars.count else { return nil }
            var value = 0
            for index in range {
                guard (0x30...0x39).contains(chars[index].value) else { return nil }
                value = value * 10 + Int(chars[index].value - 0x30)
            }
            return value
        }
        // Date
        let timeStart: Int
        if chars.count >= 10, chars[4] == "-", chars[7] == "-",
           let y = number(0..<4), let m = number(5..<7), let d = number(8..<10) {
            (year, month, day) = (y, m, d)
            timeStart = 10
        } else if chars.count >= 8, let y = number(0..<4), let m = number(4..<6), let d = number(6..<8) {
            (year, month, day) = (y, m, d)
            timeStart = 8
        } else {
            return nil
        }
        guard (1...9999).contains(year), (1...12).contains(month),
              (1...Self.daysIn(month: month, year: year)).contains(day)
        else { return nil }
        // Any single separator, then the time (none, or nothing after the separator: midnight).
        guard timeStart + 1 < chars.count else { return }
        let time = Array(chars[(timeStart + 1)...])
        let offsetStart = time.firstIndex(where: { $0 == "+" || $0 == "-" })
        let clock = Array(time[..<(offsetStart ?? time.count)])
        guard let parts = Self.clock(clock), parts.hour < 24 else { return nil }
        (hour, minute, second, microsecond) = (parts.hour, parts.minute, parts.second, parts.microsecond)
        if let offsetStart {
            let zone = Array(time[(offsetStart + 1)...])
            guard ![0, 1, 3].contains(zone.count), let parts = Self.clock(zone), parts.hour < 24 else { return nil }
            let seconds = parts.hour * 3600 + parts.minute * 60 + parts.second
            offset = time[offsetStart] == "-" ? -seconds : seconds
        }
    }

    /// `HH[:MM[:SS[.ffffff]]]` or `HH[MM[SS[.ffffff]]]` (a comma also marks the fraction;
    /// digits past the sixth are dropped), as Python's `_parse_hh_mm_ss_ff`.
    private static func clock(_ chars: [Unicode.Scalar]) -> (hour: Int, minute: Int, second: Int, microsecond: Int)? {
        func digit(_ at: Int) -> Int? {
            at < chars.count && (0x30...0x39).contains(chars[at].value) ? Int(chars[at].value - 0x30) : nil
        }
        var index = 0
        var values: [Int] = []
        var hasSeparator = false
        while values.count < 3 {
            guard let tens = digit(index), let ones = digit(index + 1) else { return nil }
            values.append(tens * 10 + ones)
            index += 2
            if values.count == 1 { hasSeparator = index < chars.count && chars[index] == ":" }
            guard index < chars.count, values.count < 3 else { break }
            if chars[index] == "." || chars[index] == "," { break }
            if hasSeparator {
                guard chars[index] == ":" else { return nil }
                index += 1
            }
        }
        var microsecond = 0
        if index < chars.count {
            guard values.count == 3, chars[index] == "." || chars[index] == "," else { return nil }
            let fraction = chars[(index + 1)...]
            guard !fraction.isEmpty, fraction.allSatisfy({ (0x30...0x39).contains($0.value) }) else { return nil }
            let used = String(String.UnicodeScalarView(fraction.prefix(6)))
            microsecond = Int(used.padding(toLength: 6, withPad: "0", startingAt: 0)) ?? 0
        }
        let minute = values.count > 1 ? values[1] : 0
        let second = values.count > 2 ? values[2] : 0
        guard minute < 60, second < 60 else { return nil }
        return (values[0], minute, second, microsecond)
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Days since 1970-01-01 in the proleptic Gregorian calendar (Howard Hinnant's algorithm).
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The instant, reading a naive time in `defaultZone` with Python's `fold=0`: a repeated
    /// hour is its first occurrence, a skipped hour uses the offset from before the change.
    func date(defaultZone: TimeZone) -> Date? {
        let wall = Self.daysSinceEpoch(year: year, month: month, day: day) * 86_400 + hour * 3600 + minute * 60 + second
        let fraction = Double(microsecond) / 1_000_000
        if let offset {
            return Date(timeIntervalSince1970: Double(wall - offset) + fraction)
        }
        func offsetAt(_ seconds: Int) -> Int { defaultZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(seconds))) }
        // Transitions are months apart, so a day either side sees at most one.
        let before = offsetAt(wall - 86_400)
        let after = offsetAt(wall + 86_400)
        let utc: Int
        if before == after {
            utc = wall - before
        } else {
            let earlier = wall - before
            let later = wall - after
            let earlierFits = offsetAt(earlier) == before
            let laterFits = offsetAt(later) == after
            switch (earlierFits, laterFits) {
            case (true, true): utc = min(earlier, later)
            case (true, false): utc = earlier
            case (false, true): utc = later
            case (false, false): utc = wall - before
            }
        }
        return Date(timeIntervalSince1970: Double(utc) + fraction)
    }
}
