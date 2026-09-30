import Foundation
import XCTest
@testable import MeridianCore

final class LiteralSearchTests: XCTestCase {
    func testChineseSymbolsEmojiAndCrossLineUseOriginalRanges() {
        let snapshot = TextSnapshot(revision: 7, text: "🙂保存 %_[]\n草稿 保存")
        let source = snapshot.text as NSString
        for query in ["保", "保存", "%_[]", "🙂", "[]\n草"] {
            let hits = LiteralSearch.find(query, in: snapshot)
            XCTAssertFalse(hits.isEmpty, query)
            for hit in hits {
                XCTAssertEqual(source.substring(with: hit.range), query)
                XCTAssertEqual(hit.revision, 7)
                XCTAssertEqual(hit.documentID, snapshot.documentID)
            }
        }
        XCTAssertEqual(LiteralSearch.find("保存", in: snapshot).map(\.range.location), [2, 13])
    }

    func testCaseSwitchLimitAndCancellation() {
        let snapshot = TextSnapshot(text: "Abc abc ABC")
        XCTAssertEqual(LiteralSearch.find("abc", in: snapshot).count, 3)
        XCTAssertEqual(LiteralSearch.find("abc", in: snapshot, caseSensitive: true).count, 1)
        XCTAssertEqual(LiteralSearch.find("abc", in: snapshot, limit: 2).count, 2)
        XCTAssertTrue(LiteralSearch.find("", in: snapshot).isEmpty)
        XCTAssertTrue(LiteralSearch.find("abc", in: snapshot, isCancelled: { true }).isEmpty)
    }

    func testUnicodeCaseRangesMatchFoundationWithoutLowercasedOffsets() {
        let snapshot = TextSnapshot(text: "İ ß é e\u{301} 🙂 i SS")
        let source = snapshot.text as NSString
        for query in ["i", "ß", "SS", "é", "e\u{301}"] {
            var expected: [NSRange] = []
            var start = 0
            while start < source.length {
                let range = source.range(of: query, options: [.literal, .caseInsensitive],
                                         range: NSRange(location: start, length: source.length - start))
                if range.location == NSNotFound { break }
                expected.append(range)
                start = range.location + range.length
            }
            XCTAssertEqual(LiteralSearch.find(query, in: snapshot).map(\.range), expected)
        }
    }
}
