import Foundation
import XCTest
@testable import MeridianCore

final class TextSnapshotTests: XCTestCase {
    func testUTF16LERoundTripPreservesEveryCodeUnit() throws {
        let units: [UInt16] = [0, 0x4E2D, 13, 10, 0xD83D, 0xDE42, 0xD800, 0xDC00, 0xDFFF]
        let snapshot = TextSnapshot(codeUnits: units)
        XCTAssertEqual(try TextSnapshot.decodeUTF16LE(snapshot.utf16LE), units)
        XCTAssertThrowsError(try TextSnapshot.decodeUTF16LE(Data([1])))
    }

    func testRangeAndRevisionFailuresLeaveSnapshotUnchanged() {
        var snapshot = TextSnapshot(text: "中文🙂")
        let original = snapshot
        for range in [NSRange(location: -1, length: 0), NSRange(location: 0, length: -1),
                      NSRange(location: Int.max, length: 1), NSRange(location: 1, length: Int.max)] {
            XCTAssertThrowsError(try snapshot.apply(EditOperation(documentID: snapshot.documentID, revision: 1,
                                                                  range: range, replacement: [])))
            XCTAssertEqual(snapshot, original)
        }
        XCTAssertThrowsError(try snapshot.apply(EditOperation(documentID: snapshot.documentID, revision: 2,
                                                              range: NSRange(location: 0, length: 0), replacement: [])))
        XCTAssertEqual(snapshot, original)
    }

    func testLogicalLinesPreserveCRLFAndTrailingNewline() {
        XCTAssertEqual(TextSnapshot(text: "中\r\n🙂\rx\n").lineStarts, [0, 3, 6, 8])
        XCTAssertEqual(TextSnapshot(text: "").lineStarts, [0])
    }

    func testTenThousandDeterministicUnicodeEdits() throws {
        var state: UInt64 = 20260930
        func random(_ upper: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state % UInt64(upper))
        }
        var snapshot = TextSnapshot(text: "中文🙂e\u{301}\r\n👩‍💻")
        var baseline = snapshot.codeUnits
        let replacements = ["", "中", "🙂", "👩‍💻", "e\u{301}", "\r\n", "abc"].map { Array($0.utf16) }
        for revision in 1...10_000 {
            let start = random(baseline.count + 1)
            let end = start + random(baseline.count - start + 1)
            let inserted = replacements[random(replacements.count)]
            baseline = Array(baseline.prefix(start)) + inserted + Array(baseline.dropFirst(end))
            try snapshot.apply(EditOperation(documentID: snapshot.documentID, revision: Int64(revision),
                                             range: NSRange(location: start, length: end - start), replacement: inserted))
            XCTAssertEqual(snapshot.codeUnits, baseline, "seed=20260930 revision=\(revision)")
            XCTAssertEqual(try TextSnapshot.decodeUTF16LE(snapshot.utf16LE), baseline)
        }
    }
}
