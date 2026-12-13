import Foundation

// MARK: - Portal JSON

/// Any JSON value, as the portal's mixed fields need: amounts come as strings, numbers or
/// `{"$numberDecimal": "25.00"}`, dates as `{"$date": {"$numberLong": "…"}}`, and so on.
enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    /// The number's text: the JSON literal exactly as sent ("0.1", "25", "1730730600000",
    /// "1e2"), so amounts never pass through a binary double. Python's json module also
    /// reads the bare words NaN, Infinity and -Infinity; they arrive here as that text.
    case number(String)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Parses any JSON text, top-level fragments included (a bare string or number parses,
    /// so the caller can report "unexpected response" rather than "page instead of data").
    /// Throws when the body isn't JSON.
    ///
    /// A small reader of its own rather than `JSONSerialization`, so that it reads exactly what
    /// the backend's `json.loads` reads: number literals are kept as text (no `NSNumber` or
    /// binary double in between, no boolean/number confusion), NaN and Infinity parse,
    /// duplicate keys keep the last value, control characters inside strings are refused, and
    /// a UTF-8 byte order mark is skipped.
    init(jsonData data: Data) throws {
        var reader = JSONReader(bytes: [UInt8](data))
        self = try reader.document()
    }

    /// An object's member, or nil (also nil when this isn't an object).
    subscript(key: String) -> JSONValue? {
        if case .object(let members) = self { members[key] } else { nil }
    }

    /// Python truthiness, for porting `raw.get(x) or fallback`: null, false, 0, "", [] and {}
    /// are falsy.
    var isTruthy: Bool {
        switch self {
        case .null: false
        case .bool(let value): value
        case .number(let text): (Decimal(string: text) ?? 1) != 0
        case .string(let text): !text.isEmpty
        case .array(let items): !items.isEmpty
        case .object(let members): !members.isEmpty
        }
    }

    /// Self when truthy, else nil: `raw["violations"]?.truthy ?? …`.
    var truthy: JSONValue? { isTruthy ? self : nil }

    /// Python's `str(value)` for the cases the portal sends: a string as is, a number's text
    /// (an integer as written, a float the way Python prints it: `25.0`, `1e+16`), "True"/"False",
    /// "None" for null. Arrays and objects get a Python-style repr with sorted keys (Python
    /// keeps the sender's key order, which the portal never relies on).
    var pythonString: String {
        switch self {
        case .null: "None"
        case .bool(let value): value ? "True" : "False"
        case .number(let text): Self.pythonNumber(text)
        case .string(let text): text
        case .array, .object: pythonRepr
        }
    }

    /// Python's `repr`, used inside containers.
    private var pythonRepr: String {
        switch self {
        case .string(let text): Self.pythonQuoted(text)
        case .array(let items): "[" + items.map(\.pythonRepr).joined(separator: ", ") + "]"
        case .object(let members):
            "{" + members.keys.sorted().map { "\(Self.pythonQuoted($0)): \(members[$0]!.pythonRepr)" }.joined(separator: ", ") + "}"
        default: pythonString
        }
    }

    private static func pythonQuoted(_ text: String) -> String {
        let quote: Character = text.contains("'") && !text.contains("\"") ? "\"" : "'"
        var result = String(quote)
        for character in text {
            switch character {
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case quote: result += "\\\(quote)"
            default: result.append(character)
            }
        }
        result.append(quote)
        return result
    }

    /// `str()` of the number Python's json module makes from this literal: an `int` prints as
    /// written, a `float` as its shortest round-trip repr.
    static func pythonNumber(_ literal: String) -> String {
        switch literal {
        case "NaN": return "nan"
        case "Infinity": return "inf"
        case "-Infinity": return "-inf"
        default: break
        }
        let isInteger = !literal.contains(where: { $0 == "." || $0 == "e" || $0 == "E" })
        if isInteger {
            return literal == "-0" ? "0" : literal
        }
        guard let value = Double(literal) else { return literal }
        return pythonFloat(value)
    }

    /// Python's `repr(float)`: the shortest digits that read back as the same double, in fixed
    /// notation when the decimal point lands between 10^-4 and 10^16, else as `1e+16`.
    static func pythonFloat(_ value: Double) -> String {
        if value.isNaN { return "nan" }
        if value.isInfinite { return value < 0 ? "-inf" : "inf" }
        // Swift's description also prints the shortest round-trip digits; only the layout differs.
        var text = value.description
        let negative = text.hasPrefix("-")
        if negative { text.removeFirst() }
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            text = String(text[..<e])
        }
        let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let whole = parts.first.map(String.init) ?? ""
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        var digits = Array(whole + fraction)
        // The value is 0.DIGITS × 10^point.
        var point = whole.count + exponent
        while digits.first == "0" {
            digits.removeFirst()
            point -= 1
        }
        while digits.last == "0" { digits.removeLast() }
        let sign = negative ? "-" : ""
        guard !digits.isEmpty else { return sign + "0.0" }
        if point > -4 && point <= 16 {
            if point <= 0 {
                return sign + "0." + String(repeating: "0", count: -point) + String(digits)
            }
            if point >= digits.count {
                return sign + String(digits) + String(repeating: "0", count: point - digits.count) + ".0"
            }
            return sign + String(digits[..<point]) + "." + String(digits[point...])
        }
        let mantissa = digits.count > 1 ? "\(digits[0])." + String(digits[1...]) : String(digits[0])
        let power = point - 1
        let powerText = abs(power) < 10 ? "0\(abs(power))" : "\(abs(power))"
        return sign + mantissa + "e" + (power < 0 ? "-" : "+") + powerText
    }
}

/// The JSON text reader behind `JSONValue(jsonData:)`, following Python's `json.loads`.
private struct JSONReader {
    struct Malformed: Error {}

    let bytes: [UInt8]
    var position = 0
    var depth = 0
    static let maximumDepth = 512

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func document() throws -> JSONValue {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { position = 3 }
        // Every string is then cut from bytes already known to be UTF-8.
        guard String(validating: bytes[position...], as: UTF8.self) != nil else { throw Malformed() }
        skipWhitespace()
        let value = try readValue()
        skipWhitespace()
        guard position == bytes.count else { throw Malformed() }
        return value
    }

    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }

    private mutating func skipWhitespace() {
        while let byte = current, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
            position += 1
        }
    }

    private mutating func expect(_ word: String) throws {
        let utf8 = Array(word.utf8)
        guard bytes.count - position >= utf8.count, Array(bytes[position..<position + utf8.count]) == utf8 else {
            throw Malformed()
        }
        position += utf8.count
    }

    private mutating func readValue() throws -> JSONValue {
        guard let byte = current else { throw Malformed() }
        switch byte {
        case UInt8(ascii: "{"): return try readObject()
        case UInt8(ascii: "["): return try readArray()
        case UInt8(ascii: "\""): return .string(try readString())
        case UInt8(ascii: "t"):
            try expect("true")
            return .bool(true)
        case UInt8(ascii: "f"):
            try expect("false")
            return .bool(false)
        case UInt8(ascii: "n"):
            try expect("null")
            return .null
        case UInt8(ascii: "N"):
            try expect("NaN")
            return .number("NaN")
        case UInt8(ascii: "I"):
            try expect("Infinity")
            return .number("Infinity")
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            return .number(try readNumber())
        default:
            throw Malformed()
        }
    }

    private mutating func nest() throws {
        depth += 1
        guard depth <= Self.maximumDepth else { throw Malformed() }
    }

    private mutating func readObject() throws -> JSONValue {
        try nest()
        defer { depth -= 1 }
        position += 1
        var members: [String: JSONValue] = [:]
        skipWhitespace()
        if current == UInt8(ascii: "}") {
            position += 1
            return .object(members)
        }
        while true {
            skipWhitespace()
            guard current == UInt8(ascii: "\"") else { throw Malformed() }
            let key = try readString()
            skipWhitespace()
            guard current == UInt8(ascii: ":") else { throw Malformed() }
            position += 1
            skipWhitespace()
            members[key] = try readValue()
            skipWhitespace()
            switch current {
            case UInt8(ascii: ","): position += 1
            case UInt8(ascii: "}"):
                position += 1
                return .object(members)
            default: throw Malformed()
            }
        }
    }

    private mutating func readArray() throws -> JSONValue {
        try nest()
        defer { depth -= 1 }
        position += 1
        var items: [JSONValue] = []
        skipWhitespace()
        if current == UInt8(ascii: "]") {
            position += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            items.append(try readValue())
            skipWhitespace()
            switch current {
            case UInt8(ascii: ","): position += 1
            case UInt8(ascii: "]"):
                position += 1
                return .array(items)
            default: throw Malformed()
            }
        }
    }

    private mutating func readDigits() -> Int {
        let start = position
        while let byte = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) { position += 1 }
        return position - start
    }

    /// `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]+)?`, or -Infinity.
    private mutating func readNumber() throws -> String {
        let start = position
        if current == UInt8(ascii: "-") {
            position += 1
            if current == UInt8(ascii: "I") {
                try expect("Infinity")
                return "-Infinity"
            }
        }
        if current == UInt8(ascii: "0") {
            position += 1
        } else {
            guard readDigits() > 0 else { throw Malformed() }
        }
        if current == UInt8(ascii: "."), position + 1 < bytes.count,
           (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position + 1]) {
            position += 1
            _ = readDigits()
        }
        if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
            let mark = position
            position += 1
            if current == UInt8(ascii: "+") || current == UInt8(ascii: "-") { position += 1 }
            // Python stops the number before an exponent without digits ("1e" reads as 1, then fails).
            if readDigits() == 0 { position = mark }
        }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }

    private mutating func readHex4() throws -> UInt32 {
        guard bytes.count - position >= 4 else { throw Malformed() }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[position]
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            default: throw Malformed()
            }
            value = value << 4 | UInt32(digit)
            position += 1
        }
        return value
    }

    private mutating func readString() throws -> String {
        position += 1
        var buffer: [UInt8] = []
        while true {
            guard let byte = current else { throw Malformed() }
            position += 1
            switch byte {
            case UInt8(ascii: "\""):
                return String(decoding: buffer, as: UTF8.self)
            case UInt8(ascii: "\\"):
                guard let escape = current else { throw Malformed() }
                position += 1
                switch escape {
                case UInt8(ascii: "\""): buffer.append(UInt8(ascii: "\""))
                case UInt8(ascii: "\\"): buffer.append(UInt8(ascii: "\\"))
                case UInt8(ascii: "/"): buffer.append(UInt8(ascii: "/"))
                case UInt8(ascii: "b"): buffer.append(0x08)
                case UInt8(ascii: "f"): buffer.append(0x0C)
                case UInt8(ascii: "n"): buffer.append(0x0A)
                case UInt8(ascii: "r"): buffer.append(0x0D)
                case UInt8(ascii: "t"): buffer.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try readHex4()
                    if (0xD800...0xDBFF).contains(code), bytes.count - position >= 6,
                       bytes[position] == UInt8(ascii: "\\"), bytes[position + 1] == UInt8(ascii: "u") {
                        let mark = position
                        position += 2
                        let low = try readHex4()
                        if (0xDC00...0xDFFF).contains(low) {
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        } else {
                            position = mark
                        }
                    }
                    // A lone surrogate (Python keeps one; a Swift string can't) becomes U+FFFD.
                    let scalar = Unicode.Scalar(code) ?? "\u{FFFD}"
                    buffer.append(contentsOf: Array(String(Character(scalar)).utf8))
                default:
                    throw Malformed()
                }
            case 0x00..<0x20:
                throw Malformed()
            default:
                buffer.append(byte)
            }
        }
    }
}
