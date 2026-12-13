import Foundation

// MARK: - Scanner text

/// One line of text the camera or a photo read, with its confidence from 0 to 100.
/// VisionKit's live scanner gives none: use `PlateCandidateFilter.liveConfidence`.
struct RecognizedLine: Hashable, Sendable {
    var text: String
    var confidence: Double
}

struct PlateCandidate: Hashable, Sendable, Identifiable {
    let plate: String
    let confidence: Double
    /// Has a character that's easy to misread (O/0, I/1, B/8, S/5, Z/2).
    let hasLookalikes: Bool
    var id: String { plate }
}

/// The web scanner's `plateCandidates`, ported as is (frontend/src/scanner/candidates.js).
/// For each line: uppercase, anything but A–Z, 0–9, space and "-" to a space, split; the
/// candidates are the words joined, then each word, through `PlateText.normalize`. Kept:
/// 3–10 letters or digits, not a label word, not all letters under 4, confidence ≥ 25.
/// Duplicates keep their best confidence. Ranked by confidence + 12 (letters and digits)
/// + 8 (5–8 long); the top 6.
enum PlateCandidateFilter {
    static let labelWords: Set<String> = [
        "NEWYORK", "NEW", "YORK", "EXCELSIOR", "PARKING", "CHECKER", "LICENSE", "VEHICLE",
        "STATE", "PLATE", "PASSENGER", "REGISTRATION", "AMERICA", "UNITED", "STATES",
    ]
    static let minimumConfidence = 25.0
    static let limit = 6
    /// The confidence given to live-scanner text, which comes without one.
    static let liveConfidence = 50.0

    static func candidates(in lines: [RecognizedLine]) -> [PlateCandidate] {
        // Insertion order breaks rank ties, as the web's stable sort over a Map does.
        var order: [String] = []
        var found: [String: PlateCandidate] = [:]
        for line in lines {
            var cleaned = String.UnicodeScalarView()
            for scalar in line.text.uppercased().unicodeScalars {
                let value = scalar.value
                let keep = (0x41...0x5A).contains(value) || (0x30...0x39).contains(value) || value == 0x20 || value == 0x2D
                cleaned.append(keep ? scalar : " ")
            }
            let words = String(cleaned).split(separator: " ").map(String.init)
            // The web clamps to 0–100; a NaN confidence counts as none.
            let confidence = line.confidence.isNaN ? 0 : min(100, max(0, line.confidence))
            for value in [words.joined()] + words {
                let plate = PlateText.normalize(value)
                guard (3...10).contains(plate.count), plate.allSatisfy(PlateText.isPlateCharacter),
                      !labelWords.contains(plate)
                else { continue }
                if plate.allSatisfy(\.isLetter), plate.count < 4 { continue }
                guard confidence >= minimumConfidence else { continue }
                if let existing = found[plate] {
                    if confidence > existing.confidence {
                        found[plate] = PlateCandidate(plate: plate, confidence: confidence, hasLookalikes: existing.hasLookalikes)
                    }
                } else {
                    order.append(plate)
                    found[plate] = PlateCandidate(plate: plate, confidence: confidence, hasLookalikes: hasLookalikes(plate))
                }
            }
        }
        let ranked = order.enumerated().sorted { lhs, rhs in
            let left = rank(found[lhs.element]!), right = rank(found[rhs.element]!)
            return left != right ? left > right : lhs.offset < rhs.offset
        }
        return ranked.prefix(limit).map { found[$0.element]! }
    }

    static func rank(_ candidate: PlateCandidate) -> Double {
        let hasLetter = candidate.plate.contains(where: \.isLetter)
        let hasDigit = candidate.plate.contains(where: \.isNumber)
        return candidate.confidence
            + (hasLetter && hasDigit ? 12 : 0)
            + ((5...8).contains(candidate.plate.count) ? 8 : 0)
    }

    /// `/[O0I1B8S5Z2]/`
    static func hasLookalikes(_ plate: String) -> Bool {
        plate.contains { "O0I1B8S5Z2".contains($0) }
    }
}

/// The web scanner's `DetectionTracker`: live text only counts once the same plate shows up
/// in two frames. Candidates under 45 are ignored; a sighting within 12 s of the last adds a
/// hit, else starts again at 1; entries unseen for 45 s are dropped; at most 36 are kept.
/// Shows entries with 2+ hits, newest first, at most 12.
struct PlateDetectionTracker: Sendable {
    struct Sighting: Hashable, Sendable, Identifiable {
        let plate: String
        var confidence: Double
        var hasLookalikes: Bool
        var hits: Int
        var lastSeen: Date
        var id: String { plate }
    }

    static let minimumConfidence = 45.0
    static let repeatWindow: TimeInterval = 12
    static let forgetAfter: TimeInterval = 45
    static let capacity = 36
    static let requiredHits = 2
    static let shownLimit = 12

    private(set) var sightings: [String: Sighting] = [:]
    /// Plates in the order first seen, for ties (the web's Map keeps that order).
    private var order: [String] = []

    init() {}

    /// Adds one frame's candidates and returns what to show.
    mutating func observe(_ candidates: [PlateCandidate], at time: Date) -> [Sighting] {
        for candidate in candidates where candidate.confidence >= Self.minimumConfidence {
            let previous = sightings[candidate.plate]
            let recent = previous.map { time.timeIntervalSince($0.lastSeen) < Self.repeatWindow } ?? false
            if previous == nil { order.append(candidate.plate) }
            sightings[candidate.plate] = Sighting(
                plate: candidate.plate, confidence: candidate.confidence, hasLookalikes: candidate.hasLookalikes,
                hits: recent ? previous!.hits + 1 : 1, lastSeen: time
            )
        }
        for (plate, sighting) in sightings where time.timeIntervalSince(sighting.lastSeen) > Self.forgetAfter {
            sightings[plate] = nil
        }
        order.removeAll { sightings[$0] == nil }
        if sightings.count > Self.capacity {
            let oldest = ordered().enumerated()
                .sorted { $0.element.lastSeen != $1.element.lastSeen ? $0.element.lastSeen < $1.element.lastSeen : $0.offset < $1.offset }
                .prefix(sightings.count - Self.capacity)
            for (_, sighting) in oldest { sightings[sighting.plate] = nil }
            order.removeAll { sightings[$0] == nil }
        }
        return Array(
            ordered()
                .filter { $0.hits >= Self.requiredHits }
                .enumerated()
                .sorted { $0.element.lastSeen != $1.element.lastSeen ? $0.element.lastSeen > $1.element.lastSeen : $0.offset < $1.offset }
                .map(\.element)
                .prefix(Self.shownLimit)
        )
    }

    mutating func reset() {
        sightings.removeAll()
        order.removeAll()
    }

    /// The sightings in first-seen order.
    private func ordered() -> [Sighting] {
        order.compactMap { sightings[$0] }
    }
}
