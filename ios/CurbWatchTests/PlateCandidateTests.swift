import Foundation
import Testing
@testable import CurbWatch

/// The scanner's text filter and two-frame tracker, ported from the web scanner
/// (frontend/src/scanner/candidates.js).
@Suite struct PlateCandidateTests {
    func lines(_ pairs: (String, Double)...) -> [RecognizedLine] {
        pairs.map { RecognizedLine(text: $0.0, confidence: $0.1) }
    }

    @Test func picksThePlateOutOfThePlatesOwnWords() {
        let found = PlateCandidateFilter.candidates(in: lines(("NEW YORK", 90), ("ABC-1234", 80), ("EXCELSIOR", 90)))
        #expect(found.map(\.plate) == ["ABC1234"])
        #expect(found.first?.confidence == 80)
        #expect(found.first?.hasLookalikes == true)
    }

    @Test func triesTheLineJoinedAndEachWord() {
        let found = PlateCandidateFilter.candidates(in: lines(("abc 1234", 70)))
        // "ABC" alone is too short for letters only; "1234" is kept but ranks lower.
        #expect(found.map(\.plate) == ["ABC1234", "1234"])
        #expect(found.map(PlateCandidateFilter.rank) == [90, 70])
    }

    @Test func keepsOnlyPlateShapedText() {
        let found = PlateCandidateFilter.candidates(in: lines(
            ("AB", 90), ("123", 90), ("ABCD", 90), ("ABCDEFGHIJK", 90), ("PLATE", 90), ("ÅBC123", 90), ("X.Y.Z 9", 90)
        ))
        // Too short, too long, a label word, a lone letter or digit: dropped. Accents and
        // punctuation split words as on the web.
        #expect(Set(found.map(\.plate)) == ["123", "ABCD", "BC123", "XYZ9"])
        #expect(found.first?.plate == "BC123")
    }

    @Test func dropsLowConfidenceAndClampsTheRest() {
        let found = PlateCandidateFilter.candidates(in: lines(("LOW1234", 24.9), ("EDGE123", 25), ("HIGH123", 140), ("NAN1234", .nan)))
        #expect(found.map(\.plate) == ["HIGH123", "EDGE123"])
        #expect(found.first?.confidence == 100)
    }

    @Test func keepsTheBestConfidenceOfARepeat() {
        let found = PlateCandidateFilter.candidates(in: lines(("KDX4417", 40), ("KDX 4417", 85)))
        #expect(found.map(\.plate) == ["KDX4417", "4417"])
        #expect(found.first?.confidence == 85)
    }

    @Test func ranksMixedPlatesOfUsualLengthFirstAndKeepsSix() {
        let found = PlateCandidateFilter.candidates(in: lines(
            ("ABCDEFGHIJ", 95), ("HKMN", 90), ("TQ7723", 75), ("XR5512", 75), ("AA11", 70), ("1234567890", 60), ("9999", 30)
        ))
        // 95, 95 (75 + 12 + 8), 95, 90, 82, 60; equal ranks keep the order read.
        #expect(found.map(\.plate) == ["ABCDEFGHIJ", "TQ7723", "XR5512", "HKMN", "AA11", "1234567890"])
        #expect(found.map(PlateCandidateFilter.rank) == [95, 95, 95, 90, 82, 60])
        #expect(!PlateCandidateFilter.hasLookalikes("HKMN"))
        #expect(PlateCandidateFilter.hasLookalikes("TQ7723"))
    }

    // MARK: Tracker

    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func candidate(_ plate: String, _ confidence: Double = 80) -> PlateCandidate {
        PlateCandidate(plate: plate, confidence: confidence, hasLookalikes: PlateCandidateFilter.hasLookalikes(plate))
    }

    @Test func showsAPlateOnceItIsSeenTwice() {
        var tracker = PlateDetectionTracker()
        #expect(tracker.observe([candidate("KDX4417")], at: start).isEmpty)
        let shown = tracker.observe([candidate("KDX4417")], at: start.addingTimeInterval(1))
        #expect(shown.map(\.plate) == ["KDX4417"])
        #expect(shown.first?.hits == 2)
    }

    @Test func ignoresWeakReadings() {
        var tracker = PlateDetectionTracker()
        _ = tracker.observe([candidate("KDX4417", 44)], at: start)
        #expect(tracker.observe([candidate("KDX4417", 44)], at: start.addingTimeInterval(1)).isEmpty)
        #expect(tracker.sightings.isEmpty)
    }

    @Test func startsOverAfterTwelveSeconds() {
        var tracker = PlateDetectionTracker()
        _ = tracker.observe([candidate("KDX4417")], at: start)
        #expect(tracker.observe([candidate("KDX4417")], at: start.addingTimeInterval(12)).isEmpty)
        #expect(tracker.observe([candidate("KDX4417")], at: start.addingTimeInterval(23.9)).first?.hits == 2)
    }

    @Test func forgetsPlatesUnseenForFortyFiveSeconds() {
        var tracker = PlateDetectionTracker()
        _ = tracker.observe([candidate("OLD1234")], at: start)
        _ = tracker.observe([candidate("NEW1234")], at: start.addingTimeInterval(45))
        #expect(tracker.sightings["OLD1234"] != nil)
        _ = tracker.observe([candidate("NEW1234")], at: start.addingTimeInterval(45.5))
        #expect(tracker.sightings["OLD1234"] == nil)
        tracker.reset()
        #expect(tracker.sightings.isEmpty)
    }

    @Test func keepsThirtySixAndShowsTheNewestTwelve() {
        var tracker = PlateDetectionTracker()
        var shown: [PlateDetectionTracker.Sighting] = []
        for index in 0..<40 {
            let plate = candidate("CAR\(1000 + index)")
            let time = start.addingTimeInterval(Double(index) * 0.1)
            _ = tracker.observe([plate], at: time)
            shown = tracker.observe([plate], at: time.addingTimeInterval(0.01))
        }
        #expect(tracker.sightings.count == PlateDetectionTracker.capacity)
        #expect(tracker.sightings["CAR1000"] == nil)
        #expect(tracker.sightings["CAR1039"] != nil)
        #expect(shown.count == PlateDetectionTracker.shownLimit)
        #expect(shown.first?.plate == "CAR1039")
        #expect(shown.map(\.lastSeen) == shown.map(\.lastSeen).sorted(by: >))
    }
}
