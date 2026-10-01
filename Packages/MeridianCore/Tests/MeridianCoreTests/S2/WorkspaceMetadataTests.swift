import Foundation
import XCTest
@testable import MeridianCore

final class WorkspaceMetadataTests: XCTestCase {
    func testTabsFileBindingAndPresentationSurviveCleanReopen() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-State-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }; let paths=WorkspacePaths(root:root)
        var first=UUID(),second=UUID(); let binding=FileBinding(url:root.appendingPathComponent("source.txt"),identity:"device:inode",hash:Data(repeating:1,count:32),encoding:.utf16LE,hasBOM:true,newline:"CRLF",writtenRevision:0)
        do {
            let store=try WorkspaceStore(paths:paths); first=try store.createDocument(title:"A"); second=try store.createDocument(title:"B")
            var a=TabState(documentID:first),b=TabState(documentID:second)
            a.selectionStart=12;a.selectionLength=4;a.scrollAnchor=5;a.scrollOffset=234;a.wrapEnabled=false
            b.language="text";var presentation=WorkspacePresentation();presentation.theme="dark";presentation.inspector=false
            try store.saveTabs([b,a],active:first,presentation:presentation)
            try store.saveFileBinding(first,binding:binding);try store.renameDocument(first,title:"Renamed")
            try store.markClean(requiredRevisions:[first:0,second:0])
        }
        let store=try WorkspaceStore(paths:paths)
        XCTAssertEqual(store.recovery.openTabs,[second,first]);XCTAssertEqual(store.recovery.active,first)
        XCTAssertEqual(try store.tabStates()[1].selectionStart,12);XCTAssertFalse(try store.tabStates()[1].wrapEnabled)
        XCTAssertEqual(try store.fileBinding(first),binding);XCTAssertEqual(try store.presentation().theme,"dark")
        XCTAssertTrue(try store.documents().contains { $0.title=="Renamed" })
        XCTAssertThrowsError(try store.saveFileBinding(first,binding:FileBinding(url:binding.url,identity:binding.identity,hash:binding.hash,encoding:.utf8,hasBOM:false,newline:"LF",writtenRevision:1)))
    }
    @MainActor func testDurabilityWaiterAcknowledgesOnlyRequestedRevisionAndResumesOnFailure() async throws {
        let id=UUID();let coordinator=SaveCoordinator(clock:{ProcessInfo.processInfo.systemUptime},writer:{ batch in
            try await Task.sleep(for:.milliseconds(30));return CommitACK(batch.revisions)
        })
        try coordinator.register(id,persistedRevision:0)
        try coordinator.enqueue(EditOperation(documentID:id,revision:1,range:NSRange(location:0,length:0),replacement:[97]))
        let wait=Task { try await coordinator.ensureDurable([id:1]) }
        await Task.yield()
        try coordinator.enqueue(EditOperation(documentID:id,revision:2,range:NSRange(location:1,length:0),replacement:[98]))
        try await wait.value
        XCTAssertGreaterThanOrEqual(coordinator.scheduler.status(id)!.persistedRevision,1)
        try await coordinator.ensureDurable([id:2]);XCTAssertTrue(coordinator.scheduler.allSaved())
        let fail=SaveCoordinator(clock:{0},writer:{ _ in throw StoreFailure(.full,operation:"test") })
        try fail.register(id,persistedRevision:0)
        try fail.enqueue(EditOperation(documentID:id,revision:1,range:NSRange(location:0,length:0),replacement:[1]))
        do { try await fail.ensureDurable([id:1]);XCTFail("acknowledged failure") } catch { XCTAssertEqual((error as? StoreFailure)?.kind,.full) }
        XCTAssertEqual(fail.scheduler.pendingCount,1)
    }
}
