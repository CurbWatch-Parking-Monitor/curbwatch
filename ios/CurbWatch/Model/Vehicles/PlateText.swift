import Foundation

// MARK: - Plate text

/// License plate text rules, ported from `backend/plate_validation.py` and the web scanner's
/// `normalizePlate`.
enum PlateText {
    /// Longest raw input accepted, counted before cleanup (the backend's pydantic limit).
    static let maxRawLength = 18
    /// Longest plate once cleaned up.
    static let maxLength = 10

    /// Uppercases and removes whitespace (any Unicode whitespace) and ASCII "-". Nothing
    /// else is removed: "AB.C" stays "AB.C" and an en dash stays. Uppercasing expands "ß"
    /// to "SS", as Python's `str.upper()` does. Used for typed text and scanner text.
    static func normalize(_ raw: String) -> String {
        String(raw.uppercased().filter { !$0.isWhitespace && $0 != "-" })
    }

    /// The saved form of a typed plate, or nil when it isn't one: the raw text must be
    /// 1–18 characters, and once normalized, 1–10 ASCII letters or digits.
    /// "test-123" → "TEST123", "ab c-d\t1" → "ABCD1", "maß1" → "MASS1"; "<bad>", "AB.C",
    /// "abc–123" (en dash), "ABCDEFGHIJK" and "A B C D E F G H I J" (19 raw) → nil.
    /// Fixture: research/fixtures/derived_plate_cases.json.
    static func validated(_ raw: String) -> String? {
        let length = raw.unicodeScalars.count
        guard length >= 1, length <= maxRawLength else { return nil }
        let plate = normalize(raw)
        guard (1...maxLength).contains(plate.count), plate.allSatisfy(isPlateCharacter) else { return nil }
        return plate
    }

    /// The portal's `plate_number`, cleaned for comparison: uppercased, everything but ASCII
    /// A–Z and 0–9 removed ("tst-123 " → "TST123"). No length rule. Empty when missing.
    static func cleaned(_ raw: String) -> String {
        String(raw.uppercased().filter(isPlateCharacter))
    }

    static func isPlateCharacter(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else { return false }
        return (65...90).contains(ascii) || (48...57).contains(ascii)
    }

    /// The message for text that `validated` rejects (the web's wording).
    static let problem = String(localized: "Enter 1–10 letters or numbers for the license plate.")
}
