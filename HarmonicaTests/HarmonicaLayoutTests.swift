import XCTest
@testable import Harmonica

final class HarmonicaLayoutTests: XCTestCase {
    func testHoleLookupReturnsExpectedMapping() {
        let hole = HarmonicaLayout.diatonicC.hole(for: "C5")

        XCTAssertEqual(hole, HarmonicaHole(index: 4, airflow: .blow))
    }

    func testHoleLookupReturnsNilForUnknownNote() {
        XCTAssertNil(HarmonicaLayout.diatonicC.hole(for: "F#4"))
    }

    func testNoteToHoleContainsExpectedNumberOfEntries() {
        XCTAssertEqual(HarmonicaLayout.diatonicC.noteToHole.count, 19)
    }

    func testLeeOskarSharesCurrentMappingSet() {
        XCTAssertEqual(HarmonicaLayout.leeOskarC.noteToHole, HarmonicaLayout.diatonicC.noteToHole)
    }

    func testAllPositionsIncludesBothG4HolesAndResolvedHoleHonorsValidHole() {
        XCTAssertEqual(HarmonicaLayout.standardPositions.count, 20)
        let g4Holes = HarmonicaLayout.diatonicC.holes(for: "G4")
        XCTAssertEqual(g4Holes, [
            HarmonicaHole(index: 2, airflow: .draw),
            HarmonicaHole(index: 3, airflow: .blow)
        ])

        let explicitThreeBlow = HarmonicaNoteEvent(note: "G4", duration: 0.5, hole: "3B")
        XCTAssertEqual(HarmonicaLayout.diatonicC.resolvedHole(for: explicitThreeBlow), HarmonicaHole(index: 3, airflow: .blow))

        let mismatchedHole = HarmonicaNoteEvent(note: "G4", duration: 0.5, hole: "4B")
        XCTAssertEqual(HarmonicaLayout.diatonicC.resolvedHole(for: mismatchedHole), HarmonicaHole(index: 2, airflow: .draw))
    }
}
