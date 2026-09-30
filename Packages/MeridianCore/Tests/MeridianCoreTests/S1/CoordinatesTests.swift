import Foundation
import XCTest
@testable import MeridianCore

final class CoordinatesTests: XCTestCase {
    func testParserByteRangesRejectSplitScalarsAndPreserveUTF16() throws {
        let units = Array("A中🙂e\u{301}\r\n".utf16)
        let map = try UTF8Coordinates(units)
        XCTAssertEqual(map.byteCount, 13)
        XCTAssertEqual(try map.utf16Range(forByteRange: NSRange(location: 4, length: 4)), NSRange(location: 2, length: 2))
        XCTAssertEqual(try map.utf16Range(forByteRange: NSRange(location: 8, length: 3)), NSRange(location: 4, length: 2))
        for range in [NSRange(location: 2, length: 1), NSRange(location: 5, length: 1), NSRange(location: 0, length: Int.max), NSRange(location: -1, length: 2)] {
            XCTAssertThrowsError(try map.utf16Range(forByteRange: range))
        }
        XCTAssertThrowsError(try UTF8Coordinates([0xD800]))
        XCTAssertThrowsError(try UTF8Coordinates([0xDC00]))
    }
    func testSparseParserCoordinatesCrossManyCheckpointBoundaries() throws {
        let text = String(repeating: "a中🙂e\u{301}\r\n", count: 1000)
        let map = try UTF8Coordinates(Array(text.utf16))
        var bytes = 0, utf16 = 0
        for scalar in text.unicodeScalars {
            let piece = String(scalar)
            let width = piece.utf8.count, length = (piece as NSString).length
            XCTAssertEqual(try map.utf16Range(forByteRange: NSRange(location: bytes, length: width)), NSRange(location: utf16, length: length))
            bytes += width; utf16 += length
        }
        XCTAssertEqual(bytes, map.byteCount)
        XCTAssertEqual(try map.utf16Range(forByteRange: NSRange(location: bytes, length: 0)).location, utf16)
    }
    func testLogicalLineLookupAndParagraphBudget() throws {
        let index = LogicalLineIndex(Array("中\r\n🙂\rx\n".utf16))
        XCTAssertEqual(index.starts, [0, 3, 6, 8])
        XCTAssertEqual(try (0...8).map(index.line), [0,0,0,1,1,1,2,2,3])
        XCTAssertThrowsError(try index.line(containing: 9))
        try TextLimits.validateParagraphs(Array(repeating: 97, count: 4096))
        XCTAssertThrowsError(try TextLimits.validateParagraphs(Array(repeating: 97, count: 4097)))
        try TextLimits.validateParagraphs(Array(repeating: 97, count: 4096) + [0x2029] + Array(repeating: 97, count: 4096))
        XCTAssertThrowsError(try TextLimits.validateParagraphs(Array(repeating: 97, count: 4096) + [0x2028, 97]))
    }
    func testRevisionOverflowAndSizeBudgetLeaveOriginal() throws {
        var snapshot = TextSnapshot(revision: Int64.max, text: "中")
        XCTAssertThrowsError(try snapshot.apply(EditOperation(documentID: snapshot.documentID, revision: 0, range: NSRange(location: 0, length: 0), replacement: [])))
        snapshot = TextSnapshot(codeUnits: Array(repeating: 10, count: TextLimits.maximumCodeUnits))
        let original = snapshot
        XCTAssertThrowsError(try snapshot.apply(EditOperation(documentID: snapshot.documentID, revision: 1, range: NSRange(location: snapshot.codeUnits.count, length: 0), replacement: [1])))
        XCTAssertEqual(snapshot, original)
        XCTAssertThrowsError(try TextSnapshot.decodeUTF16LE(Data(count: TextLimits.maximumCodeUnits * 2 + 2)))
    }
}
