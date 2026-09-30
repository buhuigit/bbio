import Foundation
import XCTest
import CSQLite
@testable import MeridianCore

final class WorkspaceStoreTests: XCTestCase {
    private var roots: [URL] = []
    func paths() -> WorkspacePaths {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S1-Test-\(UUID().uuidString)")
        roots.append(root); return WorkspacePaths(root: root)
    }
    override func tearDownWithError() throws { for root in roots where FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) } }
    func operation(_ id: UUID, _ revision: Int64, _ location: Int, _ text: String, length: Int = 0) -> EditOperation {
        EditOperation(documentID: id, revision: revision, range: NSRange(location: location, length: length), replacement: Array(text.utf16))
    }
    func testCreateReopenCleanFlagAndActiveFirstRecovery() throws {
        let p = paths(); var id = UUID(), other = UUID()
        do {
            let store = try WorkspaceStore(paths: p)
            XCTAssertTrue(store.recovery.wasClean)
            id = try store.createDocument(title: "secret body", codeUnits: Array("中🙂\r\n".utf16))
            other = try store.createDocument(title: "other")
            try store.activate(id, selection: NSRange(location: Int.max, length: Int.max), scrollAnchor: Int.max)
            try store.commit([operation(id, 1, 5, "e\u{301}")])
            try store.markClean(requiredRevisions: [id: 1, other: 0])
        }
        do {
            let store = try WorkspaceStore(paths: p)
            XCTAssertTrue(store.recovery.wasClean)
            XCTAssertEqual(store.recovery.active, id)
            XCTAssertEqual(store.recovery.activeDocument?.snapshot?.text, "中🙂\r\ne\u{301}")
            XCTAssertEqual(store.recovery.openTabs, [id, other])
            XCTAssertEqual(store.recovery.documents.count, 2)
        }
        do { let store = try WorkspaceStore(paths: p); XCTAssertFalse(store.recovery.wasClean) }
        do { let store = try WorkspaceStore(paths: p); XCTAssertFalse(store.recovery.wasClean) }
    }
    func testLockUnknownVersionAndMigrationFailPreserveDatabase() throws {
        let p = paths()
        do {
            let store = try WorkspaceStore(paths: p)
            XCTAssertThrowsError(try WorkspaceStore(paths: p)) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .workspaceLocked) }
            _ = try store.createDocument()
        }
        do { let db = try StoreDatabase(p.database); try db.execute("PRAGMA user_version=99") }
        let before = try Data(contentsOf: p.database)
        XCTAssertThrowsError(try WorkspaceStore(paths: p)) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .incompatibleVersion) }
        XCTAssertEqual(try Data(contentsOf: p.database), before)
        let legacy = paths(); try legacy.prepare()
        do { let db = try StoreDatabase(legacy.database); try db.execute(WorkspaceStore.schemaV1); try db.execute("PRAGMA user_version=1") }
        XCTAssertThrowsError(try WorkspaceStore(paths: legacy, migrationFailure: true))
        do {
            let db = try StoreDatabase(legacy.database, readOnly: true)
            XCTAssertEqual(try db.query("PRAGMA user_version")[0][0].integer, 1)
            XCTAssertFalse(try db.query("PRAGMA table_info(documents)").contains { $0[1].text == "durable_sha256" })
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: legacy.backups.path).count, 1)
        do { let store = try WorkspaceStore(paths: legacy); XCTAssertTrue(store.recovery.wasClean) }
    }
    func testMigrationPopulatesRealLegacySnapshotAndEditHashes() throws {
        let p = paths(); try p.prepare(); let id = UUID()
        do {
            let db = try StoreDatabase(p.database)
            try db.execute(WorkspaceStore.schemaV1); try db.execute("PRAGMA user_version=1")
            let data = TextSnapshot(text: "中").utf16LE
            try db.write("INSERT INTO documents(id,title,language_id,created_at,updated_at,snapshot_utf16,snapshot_sha256,file_encoding,bom_policy,newline_policy,durable_revision) VALUES(?,'legacy','text',0,0,?,?,'UTF-8','none','preserve',1)", [.text(id.uuidString), .blob(data), .blob(WorkspaceStore.hash(data))])
            try db.write("INSERT INTO edits VALUES(?,1,1,0,?,0)", [.text(id.uuidString), .blob(TextSnapshot(text: "🙂").utf16LE)])
        }
        let store = try WorkspaceStore(paths: p)
        XCTAssertEqual(try store.restore(id).snapshot?.text, "中🙂")
        XCTAssertEqual(try store.commit([operation(id, 2, 3, "!")]).revisions[id], 2)
    }
    func testAtomicBatchFailureRetryAndUnknownCommitAcrossReconnection() throws {
        let p = paths(); let store = try WorkspaceStore(paths: p)
        let id = try store.createDocument(), other = try store.createDocument()
        let batch = [operation(id, 1, 0, "中"), operation(other, 1, 0, "🙂")], batchID = UUID()
        for code in [SQLITE_FULL, SQLITE_READONLY, SQLITE_BUSY, SQLITE_IOERR] {
            XCTAssertThrowsError(try store.commit(batch, batchID: batchID, fault: .beforeCommit(code)))
            XCTAssertEqual(try store.restore(id).snapshot?.revision, 0)
            XCTAssertEqual(try store.restore(other).snapshot?.revision, 0)
        }
        XCTAssertThrowsError(try store.commit(batch, batchID: batchID, fault: .afterCommit(SQLITE_IOERR))) { XCTAssertTrue(($0 as? StoreFailure)?.ambiguousCommit == true) }
        XCTAssertEqual(try store.commit(batch, batchID: batchID).revisions, [id: 1, other: 1])
        XCTAssertEqual(try store.restore(id).snapshot?.text, "中")
        XCTAssertThrowsError(try store.commit([operation(id, 1, 0, "altered")], batchID: batchID)) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .revisionConflict) }
        XCTAssertThrowsError(try store.commit([operation(id, 1, 0, "different")]))
        try store.compact(id)
        XCTAssertEqual(try store.commit(batch, batchID: batchID).revisions[id], 1)
        XCTAssertThrowsError(try store.markClean(requiredRevisions: [id: 2]))
    }
    func testCompactionRollbackAndLaterRevisionsRemain() throws {
        let store = try WorkspaceStore(paths: paths()); let id = try store.createDocument()
        let edits = (1...20).map { operation(id, Int64($0), $0 - 1, "中") }
        try store.commit(edits)
        let before = try store.restore(id).snapshot
        XCTAssertThrowsError(try store.compact(id, through: 10, fault: .compactionBeforeCommit))
        XCTAssertEqual(try store.restore(id).snapshot, before)
        try store.compact(id, through: 10)
        XCTAssertEqual(try store.maintenanceCandidates().first?.logCount, 10)
        XCTAssertEqual(try store.restore(id).snapshot, before)
        try store.compact(id)
        XCTAssertTrue(try store.maintenanceCandidates().isEmpty)
        XCTAssertEqual(try store.restore(id).snapshot, before)
        let cp = try store.checkpoint(truncateWhenIdle: true)
        XCTAssertFalse(cp.busy)
    }
    func testBadRecordStopsAtLastVerifiedRevisionAndDoesNotRewriteSource() throws {
        let p = paths(); let store = try WorkspaceStore(paths: p); let id = try store.createDocument()
        try store.commit([operation(id, 1, 0, "A"), operation(id, 2, 1, "中"), operation(id, 3, 2, "🙂")])
        do {
            let db = try StoreDatabase(p.database)
            try db.write("UPDATE edits SET inserted_utf16=? WHERE doc_id=? AND revision=2", [.blob(TextSnapshot(text: "X").utf16LE), .text(id.uuidString)])
        }
        XCTAssertThrowsError(try store.commit([operation(id, 4, 4, "!")]))
        XCTAssertTrue(store.isRecoveryOnly)
        XCTAssertThrowsError(try store.createDocument())
        let restored = try store.restore(id)
        XCTAssertFalse(restored.isComplete); XCTAssertEqual(restored.snapshot?.revision, 1); XCTAssertEqual(restored.snapshot?.text, "A")
        XCTAssertThrowsError(try store.commit([operation(id, 4, 4, "!")]))
        XCTAssertThrowsError(try store.backup())
        do {
            let db = try StoreDatabase(p.database)
            XCTAssertEqual(try db.query("SELECT COUNT(*) FROM edits")[0][0].integer, 3)
            try db.write("UPDATE documents SET snapshot_sha256=? WHERE id=?", [.blob(Data(repeating: 0, count: 32)), .text(id.uuidString)])
        }
        XCTAssertNil(try store.restore(id).snapshot)
    }
    func testDamagedActiveDocumentReopensInReadOnlyRecoveryMode() throws {
        let p = paths(); var id = UUID()
        do {
            let store = try WorkspaceStore(paths: p); id = try store.createDocument()
            try store.commit([operation(id, 1, 0, "A"), operation(id, 2, 1, "B")])
        }
        do { let db = try StoreDatabase(p.database); try db.execute("DELETE FROM edits WHERE revision=2") }
        let before = try Data(contentsOf: p.database)
        do {
            let recovered = try WorkspaceStore(paths: p)
            XCTAssertTrue(recovered.isRecoveryOnly)
            XCTAssertEqual(recovered.recovery.activeDocument?.snapshot?.revision, 1)
            XCTAssertThrowsError(try recovered.createDocument())
            XCTAssertThrowsError(try recovered.markClean(requiredRevisions: [:]))
            XCTAssertEqual(try recovered.restore(id).snapshot?.text, "A")
        }
        XCTAssertEqual(try Data(contentsOf: p.database), before)
    }
    func testMissingRevisionOddBlobAndInvalidRangeAreRejectedWithoutSkipping() throws {
        for corruption in 0..<3 {
            let p = paths(); let store = try WorkspaceStore(paths: p); let id = try store.createDocument()
            try store.commit([operation(id, 1, 0, "A"), operation(id, 2, 1, "B"), operation(id, 3, 2, "C")])
            do {
                let db = try StoreDatabase(p.database)
                if corruption == 0 { try db.execute("DELETE FROM edits WHERE revision=2") }
                if corruption == 1 { try db.execute("PRAGMA ignore_check_constraints=ON; UPDATE edits SET inserted_utf16=X'01' WHERE revision=2") }
                if corruption == 2 { try db.execute("UPDATE edits SET location_utf16=99999 WHERE revision=2") }
            }
            XCTAssertEqual(try store.restore(id).snapshot?.revision, 1)
            XCTAssertFalse(try store.restore(id).isComplete)
        }
    }
    func testBackupPublicationBudgetRetentionAndRecoveryToNewLocation() throws {
        let p = paths(); let store = try WorkspaceStore(paths: p); let id = try store.createDocument(codeUnits: Array("草稿🙂".utf16))
        let expected = try store.restore(id).snapshot
        let first = try store.backup()
        try WorkspaceStore.validateBackup(first)
        XCTAssertThrowsError(try store.backup(fault: .backupBeforePublish))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: p.backups.path).contains { $0.hasPrefix(".pending") })
        XCTAssertThrowsError(try store.backup(budgetBytes: 1)) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .backupBudget) }
        for _ in 0..<3 { _ = try store.backup() }
        let files = try FileManager.default.contentsOfDirectory(at: p.backups, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 3, files.map(\.lastPathComponent).description)
        let destination = paths()
        try WorkspaceStore.recoverBackup(files[0], into: destination)
        let recovered = try WorkspaceStore(paths: destination)
        XCTAssertEqual(try recovered.restore(id).snapshot, expected)
        XCTAssertThrowsError(try WorkspaceStore.recoverBackup(files[0], into: p))
        let corrupt = paths(); try corrupt.prepare(); let bad = corrupt.root.appendingPathComponent("bad.sqlite")
        try Data("invalid".utf8).write(to: bad)
        XCTAssertThrowsError(try WorkspaceStore.validateBackup(bad))
    }
    func testBadNewerBackupIsSkippedAndCorruptSourceNeverReplacesGoodBackup() throws {
        let p = paths(); let store = try WorkspaceStore(paths: p)
        let id = try store.createDocument(codeUnits: Array("retained".utf16))
        let good = try store.backup()
        let bad = p.backups.appendingPathComponent("backup-invalid.sqlite")
        try Data("invalid".utf8).write(to: bad)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: bad.path)
        let candidate = try XCTUnwrap(try WorkspaceStore.newestValidBackup(in: p.backups))
        XCTAssertEqual(candidate.url.resolvingSymlinksInPath(), good.resolvingSymlinksInPath()); XCTAssertEqual(candidate.rejectedBackupCount, 1)
        do {
            let db = try StoreDatabase(p.database)
            try db.write("UPDATE documents SET snapshot_sha256=? WHERE id=?", [.blob(Data(repeating: 0, count: 32)), .text(id.uuidString)])
        }
        XCTAssertThrowsError(try store.backup())
        try WorkspaceStore.validateBackup(good)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bad.path))
    }
    func testCloseIsOnlyHiddenAndPermissionsDiagnosticsContainNoContentOrPath() throws {
        let p = paths(), secret = "secret draft text"; let store = try WorkspaceStore(paths: p)
        let id = try store.createDocument(title: secret, codeUnits: Array(secret.utf16))
        XCTAssertThrowsError(try store.closeDocument(id, requiredRevision: 1))
        try store.closeDocument(id, requiredRevision: 0)
        XCTAssertTrue(try store.documents()[0].closed)
        XCTAssertEqual(try store.restore(id).snapshot?.text, secret)
        try store.activate(id)
        XCTAssertFalse(try store.documents()[0].closed)
        let diagnostics = String(decoding: try store.diagnostics(), as: UTF8.self)
        XCTAssertFalse(diagnostics.contains(secret)); XCTAssertFalse(diagnostics.contains(p.root.path)); XCTAssertFalse(diagnostics.contains(id.uuidString))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: p.root.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: p.database.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    func testDatabaseSymlinkCannotModifyOutsideWorkspace() throws {
        let outside = paths(), linked = paths()
        do { let store = try WorkspaceStore(paths: outside); _ = try store.createDocument() }
        try linked.prepare()
        try FileManager.default.createSymbolicLink(at: linked.database, withDestinationURL: outside.database)
        let before = try Data(contentsOf: outside.database)
        XCTAssertThrowsError(try WorkspaceStore(paths: linked))
        XCTAssertEqual(try Data(contentsOf: outside.database), before)
    }
    func testActualSQLiteReadonlyBusyAndFullErrorsClassified() throws {
        let p = paths(); let store = try WorkspaceStore(paths: p); _ = try store.createDocument()
        do {
            let db = try StoreDatabase(p.database, readOnly: true)
            XCTAssertThrowsError(try db.execute("UPDATE workspace_state SET last_clean_shutdown=1")) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .permission) }
        }
        do {
            let blocker = try StoreDatabase(p.database); try blocker.execute("BEGIN IMMEDIATE")
            XCTAssertThrowsError(try store.createDocument()) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .busy) }
            try blocker.execute("ROLLBACK")
        }
        let limited = paths(); try limited.prepare()
        do {
            let db = try StoreDatabase(limited.database)
            try db.execute("CREATE TABLE filler(data BLOB); PRAGMA max_page_count=2;")
            XCTAssertThrowsError(try db.execute("INSERT INTO filler VALUES(zeroblob(100000))")) { XCTAssertEqual(($0 as? StoreFailure)?.kind, .full) }
        }
    }
    func testSQLConstraintsAndThresholdEligibility() throws {
        let p = paths(); let store = try WorkspaceStore(paths: p); let id = try store.createDocument()
        do {
            let db = try StoreDatabase(p.database)
            XCTAssertThrowsError(try db.write("INSERT INTO edits(doc_id,revision,location_utf16,removed_length_utf16,inserted_utf16,created_at) VALUES(?,1,-1,0,X'',0)", [.text(id.uuidString)]))
            XCTAssertThrowsError(try db.write("INSERT INTO tabs VALUES(?,0,0,0,0,0,1,'none')", [.text(UUID().uuidString)]))
        }
        let edits = (1...1000).map { operation(id, Int64($0), $0 - 1, "\n", length: 0) }
        try store.commit(edits, time: 10)
        let candidate = try XCTUnwrap(try store.maintenanceCandidates().first)
        XCTAssertFalse(candidate.shouldCompact(at: 11)); XCTAssertTrue(candidate.shouldCompact(at: 12))
    }
}
