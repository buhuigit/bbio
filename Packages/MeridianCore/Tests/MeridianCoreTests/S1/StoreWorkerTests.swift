import Foundation
import XCTest
@testable import MeridianCore

private actor HeldWriter {
    private var waiting: [(SaveBatch, CheckedContinuation<CommitACK, any Error>)] = []
    func commit(_ batch: SaveBatch) async throws -> CommitACK {
        try await withCheckedThrowingContinuation { waiting.append((batch, $0)) }
    }
    var count: Int { waiting.count }
    func release() { let (batch, continuation) = waiting.removeFirst(); continuation.resume(returning: CommitACK(batch.revisions)) }
}
final class StoreWorkerTests: XCTestCase {
    @MainActor func testSaveDeadlineKeepsPendingAndLateACKCanStillComplete() async throws {
        let writer=HeldWriter(), id=UUID()
        let coordinator=SaveCoordinator(clock:{ ProcessInfo.processInfo.systemUptime },writer:{ try await writer.commit($0) })
        try coordinator.register(id,persistedRevision:0)
        try coordinator.enqueue(.init(documentID:id,revision:1,range:NSRange(location:0,length:0),replacement:[97]))
        do { try await coordinator.ensureDurable([id:1],timeout:0.03); XCTFail("blocked save must return to the caller") }
        catch let failure as StoreFailure { XCTAssertEqual(failure.kind,.busy) }
        XCTAssertEqual(coordinator.scheduler.pendingCount,1)
        XCTAssertEqual(coordinator.scheduler.status(id)?.persistedRevision,0)
        XCTAssertThrowsError(try coordinator.forgetSavedDocument(id))
        await writer.release()
        for _ in 0..<100 { if coordinator.scheduler.allSaved() { break }; try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertTrue(coordinator.scheduler.allSaved())
        try coordinator.forgetSavedDocument(id); XCTAssertNil(coordinator.scheduler.status(id))
        try coordinator.register(id,persistedRevision:1)
        XCTAssertEqual(coordinator.scheduler.status(id)?.persistedRevision,1)
    }
    @MainActor func testSlowDiskDoesNotStopNewInputAndACKStaysBehindCurrentRevision() async throws {
        let writer = HeldWriter(), id = UUID()
        let coordinator = SaveCoordinator(clock: { ProcessInfo.processInfo.systemUptime }, writer: { try await writer.commit($0) })
        try coordinator.register(id, persistedRevision: 0)
        try coordinator.enqueue(EditOperation(documentID: id, revision: 1, range: NSRange(location: 0, length: 0), replacement: [97]))
        coordinator.flush()
        for _ in 0..<100 { if await writer.count == 1 { break }; try await Task.sleep(for: .milliseconds(5)) }
        let firstCount = await writer.count
        XCTAssertEqual(firstCount, 1)
        try coordinator.enqueue(EditOperation(documentID: id, revision: 2, range: NSRange(location: 1, length: 0), replacement: [98]))
        XCTAssertEqual(coordinator.scheduler.status(id)?.revision, 2)
        XCTAssertEqual(coordinator.scheduler.status(id)?.persistedRevision, 0)
        await writer.release()
        for _ in 0..<100 { if coordinator.scheduler.status(id)?.persistedRevision == 1 { break }; try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(coordinator.scheduler.status(id)?.persistedRevision, 1)
        XCTAssertFalse(coordinator.scheduler.status(id)!.isSaved)
        coordinator.flush()
        for _ in 0..<100 { if await writer.count == 1 { break }; try await Task.sleep(for: .milliseconds(5)) }
        await writer.release()
        for _ in 0..<100 { if coordinator.scheduler.allSaved() { break }; try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(coordinator.scheduler.allSaved())
    }
    @MainActor func testFIFOStoreWorkerOpenRestoreAndCleanShutdown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S1-Worker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let worker = StoreWorker(), id = UUID()
        let recovery = try await worker.open(WorkspacePaths(root: root))
        XCTAssertTrue(recovery.wasClean)
        _ = try await worker.createDocument(id: id)
        let coordinator = SaveCoordinator(worker: worker)
        try coordinator.register(id, persistedRevision: 0)
        try coordinator.enqueue(EditOperation(documentID: id, revision: 1, range: NSRange(location: 0, length: 0), replacement: Array("中🙂".utf16)))
        coordinator.flush()
        for _ in 0..<200 { if coordinator.scheduler.allSaved() { break }; try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(coordinator.scheduler.allSaved())
        let restored = try await worker.restore(id)
        XCTAssertEqual(restored.snapshot?.text, "中🙂")
        _ = try await worker.maintain(at: Date().timeIntervalSince1970 + 1801)
        let backups = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("backups").path)
        XCTAssertEqual(backups.filter { $0.hasPrefix("backup-") }.count, 1)
        try await worker.shutdown(requiredRevisions: [id: 1])
        let reopened = try WorkspaceStore(paths: WorkspacePaths(root: root))
        XCTAssertTrue(reopened.recovery.wasClean)
    }
}
