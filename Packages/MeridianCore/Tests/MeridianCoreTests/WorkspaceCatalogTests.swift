import XCTest
@testable import MeridianCore

final class WorkspaceCatalogTests: XCTestCase, @unchecked Sendable {
    private func paths() -> WorkspacePaths { .init(root:FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Catalog-\(UUID().uuidString)")) }
    func testTrashRequiresDurableCloseRestoresAndBackupRetainsDeletedText() throws {
        let paths=paths(); defer { try? FileManager.default.removeItem(at:paths.root) }
        let store=try WorkspaceStore(paths:paths), id=try store.createDocument(codeUnits:Array("中🙂\r\n草稿".utf16))
        XCTAssertThrowsError(try store.trashDocument(id))
        let edit=EditOperation(documentID:id,revision:1,range:NSRange(location:0,length:0),replacement:Array("已保存 ".utf16))
        try store.commit([edit]); try store.closeDocument(id,requiredRevision:1)
        let original=try XCTUnwrap(store.restore(id).snapshot)
        let backup=try store.backup()
        try store.trashDocument(id)
        XCTAssertTrue(try store.documents().isEmpty)
        XCTAssertThrowsError(try store.activate(id))
        XCTAssertEqual(try store.draftPage(.trash).entries.map(\.id),[id])
        XCTAssertEqual(try store.restore(id).snapshot,original)
        try store.restoreTrash(id); try store.activate(id)
        XCTAssertEqual(try store.restore(id).snapshot,original)
        try store.closeDocument(id,requiredRevision:1); try store.trashDocument(id)
        try store.emptyTrash([id])
        XCTAssertTrue(try store.draftPage(.trash).entries.isEmpty)
        XCTAssertThrowsError(try store.restore(id))
        let recovered=WorkspacePaths(root:paths.root.appendingPathComponent("from-backup"))
        try WorkspaceStore.recoverBackup(backup,into:recovered)
        XCTAssertEqual(try WorkspaceStore(paths:recovered).restore(id).snapshot,original)
    }
    func testPaginationAndExplicitIDsDoNotDeleteNewerTrashOrRetainedDrafts() throws {
        let paths=paths(); defer { try? FileManager.default.removeItem(at:paths.root) }
        let store=try WorkspaceStore(paths:paths); var ids:[UUID]=[]
        for n in 0..<56 {
            let id=try store.createDocument(title:"草稿 \(n)"); try store.closeDocument(id,requiredRevision:0); try store.trashDocument(id,time:Double(n)); ids.append(id)
        }
        let page=try store.draftPage(.trash)
        XCTAssertEqual(page.entries.count,50); XCTAssertTrue(page.hasMore)
        let last=try store.draftPage(.trash,offset:50)
        XCTAssertEqual(last.entries.count,6); XCTAssertFalse(last.hasMore)
        XCTAssertEqual(Set(page.entries.map(\.id)+last.entries.map(\.id)),Set(ids))
        let retained=try store.createDocument(); try store.closeDocument(retained,requiredRevision:0)
        let newer=try store.createDocument(); try store.closeDocument(newer,requiredRevision:0); try store.trashDocument(newer,time:100)
        try store.emptyTrash(page.entries.map(\.id))
        XCTAssertEqual(try store.draftPage(.trash).entries.count,7)
        XCTAssertEqual(try store.draftPage(.retained).entries.map(\.id),[retained])
        XCTAssertThrowsError(try store.emptyTrash([retained]))
        XCTAssertThrowsError(try store.draftPage(.trash,offset:-1))
        XCTAssertThrowsError(try store.draftPage(.trash,limit:101))
    }
    func testPurgeRollbackUsageAndExplicitVacuumPreserveRetainedContent() throws {
        let paths=paths(); defer { try? FileManager.default.removeItem(at:paths.root) }
        let store=try WorkspaceStore(paths:paths)
        let source=Array(String(repeating:"中🙂\n",count:20_000).utf16)
        let keep=try store.createDocument(codeUnits:source), deleted=try store.createDocument(codeUnits:source)
        try store.closeDocument(deleted,requiredRevision:0); try store.trashDocument(deleted)
        XCTAssertThrowsError(try store.emptyTrash([deleted],beforeCommit:{ throw StoreFailure(.full,operation:"injected purge") }))
        XCTAssertEqual(try store.restore(deleted).snapshot?.codeUnits,source)
        let before=try store.usage(); XCTAssertEqual(before.trashCount,1); XCTAssertGreaterThan(before.databaseBytes+before.walBytes,0)
        try store.emptyTrash([deleted]); XCTAssertGreaterThan(try store.usage().reclaimableBytes,0)
        try store.reclaimSpace()
        XCTAssertEqual(try store.usage().reclaimableBytes,0)
        XCTAssertEqual(try store.restore(keep).snapshot?.codeUnits,source)
    }
    func testLegacyPresentationDefaultsAndPreferencePersistence() throws {
        let old=Data(#"{"width":1200,"height":800,"theme":"dark","sidebar":false,"inspector":true}"#.utf8)
        let restored=try JSONDecoder().decode(WorkspacePresentation.self,from:old)
        XCTAssertEqual(restored.fontSize,14); XCTAssertEqual(restored.backupBudgetMiB,512); XCTAssertEqual(restored.theme,"dark")
        let paths=paths(); defer { try? FileManager.default.removeItem(at:paths.root) }
        let store=try WorkspaceStore(paths:paths); var preferences=restored
        preferences.fontSize=18; preferences.indentWidth=2; preferences.defaultWrap=false; preferences.typesEnabled=false; preferences.backupBudgetMiB=256
        try store.saveTabs([],active:nil,presentation:preferences)
        let value=try store.presentation()
        XCTAssertEqual(value.fontSize,18); XCTAssertEqual(value.indentWidth,2); XCTAssertFalse(value.defaultWrap); XCTAssertFalse(value.typesEnabled); XCTAssertEqual(value.backupBudgetMiB,256)
    }
}
