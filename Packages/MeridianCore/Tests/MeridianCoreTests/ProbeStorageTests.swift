import Foundation
import XCTest
import MeridianProbeSupport
@testable import MeridianCore

final class ProbeStorageTests: XCTestCase {
    func testIsolatedWriterReplayConfigurationAndPermission() throws {
        let workspace = try ProbeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let db = try SQLiteConnection(url: workspace.database)
        let configuration = try db.configuration()
        for (key,value) in ["foreign_keys":"1", "journal_mode":"wal", "synchronous":"2", "fullfsync":"1", "wal_autocheckpoint":"0"] {
            XCTAssertEqual(configuration[key], value)
        }
        try ProbeWriter.createSchema(db)
        let id = UUID()
        let edit = EditOperation(documentID: id, revision: 1, range: NSRange(location: 0,length: 0), replacement: Array("中文🙂\r\n".utf16))
        try ProbeWriter.append(edit, to: db)
        XCTAssertEqual(try ProbeWriter.recover(documentID: id, from: db).codeUnits, edit.replacement)
        XCTAssertThrowsError(try ProbeWriter.append(edit, to: db))
        XCTAssertEqual(try db.rows("PRAGMA integrity_check"), [["ok"]])
        let attributes = try FileManager.default.attributesOfItem(atPath: workspace.database.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testBusyAndReadonlyErrorsAreReported() throws {
        let workspace = try ProbeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let first = try SQLiteConnection(url: workspace.database)
        try ProbeWriter.createSchema(first)
        let second = try SQLiteConnection(url: workspace.database)
        try second.execute("PRAGMA busy_timeout=20")
        try first.execute("BEGIN IMMEDIATE")
        XCTAssertThrowsError(try second.execute("BEGIN IMMEDIATE")) { error in
            XCTAssertEqual((error as? SQLiteProbeError)?.code, 5)
        }
        try first.execute("ROLLBACK")
        let readonly = try SQLiteConnection(url: workspace.database, readOnly: true)
        XCTAssertThrowsError(try readonly.execute("CREATE TABLE forbidden(id INTEGER)")) { error in
            XCTAssertEqual((error as? SQLiteProbeError)?.code, 8)
        }
    }

    @MainActor
    func testOldGenerationsAndEditedHitRangesAreRejected() async throws {
        let coordinator = SearchProbeCoordinator()
        let snapshot = TextSnapshot(text: "尚未落盘中文🙂")
        let first = coordinator.request("中文", snapshots: [snapshot])
        let second = coordinator.request("🙂", snapshots: [snapshot])
        if let old = await first.value { XCTAssertFalse(coordinator.accepts(old)) }
        let result = await second.value
        XCTAssertNotNil(result)
        XCTAssertTrue(coordinator.accepts(result!))
        let hit = try XCTUnwrap(result?.hits.first)
        XCTAssertEqual(SearchProbeCoordinator.validRange(hit, in: snapshot, query: "🙂"), hit.range)
        var changed = snapshot
        try changed.apply(EditOperation(documentID: snapshot.documentID, revision: 1,
                                        range: NSRange(location: 0,length: 0), replacement: Array("新增".utf16)))
        XCTAssertNil(SearchProbeCoordinator.validRange(hit, in: changed, query: "🙂"))
        coordinator.invalidate()
        XCTAssertFalse(coordinator.accepts(result!))
    }
}
