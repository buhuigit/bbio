import XCTest
@testable import MeridianCore

final class WorkspaceSearchTests: XCTestCase {
    @MainActor private func finish(_ service: WorkspaceSearch) async throws {
        let deadline = Date().addingTimeInterval(5)
        while service.isSearching && Date() < deadline { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertFalse(service.isSearching)
    }
    @MainActor func testDebounceLatestGenerationAndOnlyEditedDocumentRescans() async throws {
        let a = UUID(), b = UUID()
        var snapshots = [a:TextSnapshot(documentID:a,text:"猫 狗"),b:TextSnapshot(documentID:b,text:"猫 狗")]
        var reads: [UUID:Int] = [:]
        let service = WorkspaceSearch { id in reads[id,default:0] += 1; return snapshots[id]! }
        let docs = [a,b].map { SearchDocument(id:$0,revision:0) }
        service.update(query:"猫",caseSensitive:false,documents:docs,active:b)
        service.update(query:"狗",caseSensitive:false,documents:docs,active:b)
        try await finish(service)
        XCTAssertEqual(service.results.count,2); XCTAssertEqual(reads[a],1); XCTAssertEqual(reads[b],1)
        XCTAssertTrue(service.results.allSatisfy { $0.generation == service.generation && $0.hit.range.location == 2 })
        snapshots[a] = TextSnapshot(documentID:a,revision:1,text:"刚输入狗狗")
        service.update(query:"狗",caseSensitive:false,documents:[SearchDocument(id:a,revision:1),docs[1]],active:a)
        try await finish(service)
        XCTAssertEqual(reads[a],2); XCTAssertEqual(reads[b],1); XCTAssertEqual(service.results.count,3)
        service.update(query:"",caseSensitive:false,documents:docs,active:a)
        XCTAssertTrue(service.results.isEmpty)
    }
    @MainActor func testLateColdReadCannotPublishClosedOrObsoleteResults() async throws {
        let id = UUID(); var waiting = false
        let service = WorkspaceSearch { id in
            waiting = true
            try? await Task.sleep(for:.milliseconds(200)) // Deliberately ignores cancellation.
            return TextSnapshot(documentID:id,text:"旧词 新词")
        }
        service.update(query:"旧词",caseSensitive:false,documents:[SearchDocument(id:id,revision:0)],active:id)
        while !waiting { try await Task.sleep(for:.milliseconds(10)) }
        service.update(query:"新词",caseSensitive:false,documents:[],active:nil)
        try await Task.sleep(for:.milliseconds(300))
        XCTAssertTrue(service.results.isEmpty); XCTAssertFalse(service.isSearching)
    }
    @MainActor func testHundredTabsBoundResultsAndExplicitLoadMore() async throws {
        let ids = (0..<100).map { _ in UUID() }
        var order: [UUID] = []
        let service = WorkspaceSearch { id in order.append(id); return TextSnapshot(documentID:id,text:String(repeating:"字\n",count:500)) }
        let docs = ids.map { SearchDocument(id:$0,revision:0) }
        service.update(query:"字",caseSensitive:false,documents:docs,active:ids[99])
        try await finish(service)
        XCTAssertEqual(order.first,ids[99]); XCTAssertEqual(service.results.count,2000)
        XCTAssertTrue(service.truncated); XCTAssertTrue(service.batches.values.allSatisfy { $0.results.count <= 200 })
        service.loadMore(ids[99]); try await finish(service)
        XCTAssertEqual(service.batches[ids[99]]?.results.count,400); XCTAssertLessThanOrEqual(service.results.count,2200)
        service.loadMore(ids[98]); try await finish(service)
        XCTAssertNotNil(service.batches[ids[98]],"Explicit expansion must prioritize the selected cold document")
        XCTAssertLessThanOrEqual(service.results.count,2400)
    }
    func testScannerMatchesFoundationAndCRLFLogicalLines() async {
        let snapshot = TextSnapshot(text:"🙂\r\n猫 %_[]\rİ e\u{301} ß\n猫")
        let scanner = SearchScanner()
        for query in ["猫","\n","%_[]","İ","e\u{301}","ß","[]\rİ"] {
            let batch = await scanner.scan(snapshot,query:query,sensitive:false,limit:200,generation:9,cancellation:SearchCancellation())
            XCTAssertEqual(batch.results.map(\.hit),LiteralSearch.find(query,in:snapshot))
            for result in batch.results {
                XCTAssertEqual(result.line,try! LogicalLineIndex(snapshot.codeUnits).line(containing:result.hit.range.location)+1)
                XCTAssertEqual(result.generation,9)
            }
        }
    }
    func testReplacementPreservesOriginalRangesAndRejectsOversizeBeforeMutation() throws {
        let snapshot = TextSnapshot(revision:8,text:"🙂猫\r\n猫e\u{301}猫")
        let plan = try ReplacementPlan.make(snapshot:snapshot,query:"猫",replacement:"狗狗",sensitive:true)
        let result = NSMutableString(string:snapshot.text); result.replaceCharacters(in:plan.range,with:plan.replacement)
        XCTAssertEqual(result as String,"🙂狗狗\r\n狗狗e\u{301}狗狗"); XCTAssertEqual(plan.count,3); XCTAssertEqual(plan.baseRevision,8)
        XCTAssertThrowsError(try ReplacementPlan.make(snapshot:snapshot,query:"猫",replacement:String(repeating:"a",count:4097),sensitive:true))
        let many = TextSnapshot(text:String(repeating:"x\n",count:100_001))
        XCTAssertThrowsError(try ReplacementPlan.make(snapshot:many,query:"x",replacement:"y",sensitive:true))
        XCTAssertEqual(try ReplacementPlan.make(snapshot:many,query:"x",replacement:"y",sensitive:true,selectedRange:NSRange(location:0,length:1)).count,1)
    }
}
