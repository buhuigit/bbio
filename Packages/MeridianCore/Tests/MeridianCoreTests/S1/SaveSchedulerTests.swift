import Foundation
import XCTest
@testable import MeridianCore

final class SaveSchedulerTests: XCTestCase {
    let id = UUID()
    func edit(_ revision: Int64, units: Int = 1, document: UUID? = nil) -> EditOperation {
        EditOperation(documentID: document ?? id, revision: revision, range: NSRange(location: 0, length: 0), replacement: Array(repeating: 97, count: units))
    }
    func testIdleAndContinuousInputDoNotPostponeFirstDeadline() throws {
        var s = SaveScheduler(); try s.register(id, persistedRevision: 0)
        XCTAssertNil(s.nextDeadline(at: 0))
        for i in 1...10 { try s.enqueue(edit(Int64(i)), at: Double(i - 1) / 10) }
        XCTAssertEqual(s.nextDeadline(at: 0.9), 1)
        XCTAssertNil(s.takeBatch(at: 0.999))
        let batch = try XCTUnwrap(s.takeBatch(at: 1))
        XCTAssertEqual(batch.edits.count, 10)
        XCTAssertNil(s.nextDeadline(at: 1))
        XCTAssertFalse(s.status(id)!.isSaved)
        XCTAssertTrue(s.acknowledge(batchID: batch.id, ack: CommitACK([id: 10]), at: 1.1))
        XCTAssertTrue(s.status(id)!.isSaved)
        XCTAssertNil(s.nextDeadline(at: 2))
        try s.enqueue(edit(11), at: 3)
        XCTAssertEqual(s.nextDeadline(at: 3), 3.25)
    }
    func testThresholdMultiDocumentACKAndLaterEdits() throws {
        let other = UUID(); var s = SaveScheduler()
        try s.register(id, persistedRevision: 0); try s.register(other, persistedRevision: 7)
        try s.enqueue(edit(1, units: 131072), at: 0)
        try s.enqueue(edit(8, document: other), at: 0)
        let batch = try XCTUnwrap(s.takeBatch(at: 0))
        try s.enqueue(edit(2), at: 0.1)
        XCTAssertTrue(s.acknowledge(batchID: batch.id, ack: CommitACK([id: 1, other: 8]), at: 0.2))
        XCTAssertFalse(s.status(id)!.isSaved); XCTAssertTrue(s.status(other)!.isSaved)
        XCTAssertEqual(s.pendingCount, 1)
        XCTAssertEqual(s.status(id)!.persistedRevision, 1)
        XCTAssertFalse(s.acknowledge(batchID: batch.id, ack: CommitACK([id: 100]), at: 0.3))
        XCTAssertEqual(s.status(id)!.persistedRevision, 1)
    }
    func testFailureRetriesExactBatchWithoutLosingTailAndStopsAfterFiniteAttempts() throws {
        for kind in [StoreFailureKind.busy, .full, .permission, .io, .corruption] {
            var s = SaveScheduler(); try s.register(id, persistedRevision: 0)
            try s.enqueue(edit(1), at: 0)
            let first = try XCTUnwrap(s.takeBatch(at: 0, force: true))
            try s.enqueue(edit(2), at: 0.1)
            s.fail(batchID: first.id, error: StoreFailure(kind, operation: "fault"), at: 0.2)
            XCTAssertEqual(s.pendingCount, 2); XCTAssertEqual(s.status(id)!.persistedRevision, 0)
            if kind == .corruption { XCTAssertTrue(s.needsManualRetry) }
            else {
                for attempt in 0..<5 {
                    let deadline = try XCTUnwrap(s.nextDeadline(at: 0.2))
                    let retry = try XCTUnwrap(s.takeBatch(at: deadline))
                    XCTAssertEqual(retry, first)
                    s.fail(batchID: retry.id, error: StoreFailure(kind, operation: "fault"), at: deadline)
                    if attempt == 4 { XCTAssertTrue(s.needsManualRetry) }
                }
            }
            s.retry(at: 20)
            let retry = try XCTUnwrap(s.takeBatch(at: 20))
            XCTAssertEqual(retry, first)
            s.acknowledge(batchID: retry.id, ack: CommitACK([id: 1]), at: 20.1)
            let tail = try XCTUnwrap(s.takeBatch(at: 20.1))
            XCTAssertEqual(tail.edits, [edit(2)])
            s.acknowledge(batchID: tail.id, ack: CommitACK([id: 2]), at: 20.2)
            XCTAssertTrue(s.allSaved())
        }
    }
    func testInvalidACKCannotClaimSavedAndCloseWaitsForExactRevision() throws {
        var s = SaveScheduler(); try s.register(id, persistedRevision: 0)
        try s.enqueue(edit(1), at: 0); s.requestClose(id)
        XCTAssertFalse(s.readyToClose(id))
        XCTAssertThrowsError(try s.enqueue(edit(2), at: 0.1))
        let batch = try XCTUnwrap(s.takeBatch(at: 1))
        XCTAssertFalse(s.acknowledge(batchID: batch.id, ack: CommitACK([id: 2]), at: 1))
        XCTAssertEqual(s.pendingCount, 1)
        s.retry(at: 2)
        let retry = try XCTUnwrap(s.takeBatch(at: 2))
        s.acknowledge(batchID: retry.id, ack: CommitACK([id: 1]), at: 2)
        XCTAssertTrue(s.readyToClose(id))
    }
    func testBacklogAndPreflightRejectWithoutDiscardingPending() throws {
        var s = SaveScheduler(); try s.register(id, persistedRevision: 0)
        for r in 1...3 { try s.enqueue(edit(Int64(r), units: TextLimits.maximumEditCodeUnits), at: 0) }
        XCTAssertTrue(s.isBacklogged(at: 0)); XCTAssertFalse(s.canAccept(replacementCodeUnits: TextLimits.maximumEditCodeUnits))
        let count = s.pendingCount, bytes = s.pendingBytes
        XCTAssertThrowsError(try s.enqueue(edit(4, units: TextLimits.maximumEditCodeUnits), at: 0))
        XCTAssertEqual(s.pendingCount, count); XCTAssertEqual(s.pendingBytes, bytes)
        var small = SaveScheduler(); try small.register(id, persistedRevision: 0)
        try small.enqueue(edit(1), at: 0)
        XCTAssertFalse(small.isBacklogged(at: 2.99)); XCTAssertTrue(small.isBacklogged(at: 3))
    }
}
