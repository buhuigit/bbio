import AppKit
import XCTest
import MeridianCore
import CryptoKit
@testable import Meridian

final class WorkspaceTests: XCTestCase {
    @MainActor private func runTrackingSlice() { RunLoop.main.run(mode:.eventTracking,before:Date().addingTimeInterval(0.01)) }
    @MainActor func testCloseLastReopenAndRestartPreserveTextAndTabState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-Tabs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceController()
        try await model.start(paths: WorkspacePaths(root: root))
        let session = try XCTUnwrap(model.activeSession)
        session.storage.replaceCharacters(in: NSRange(location: 0,length: 0),with: "中🙂\r\nx")
        model.updateState(session,selection:NSRange(location:2,length:2),scroll:NSPoint(x:0,y:12),anchor:0)
        session.tab.wrapEnabled = false
        try await model.rename(session.id,title:"测试草稿")
        try await model.close(session.id)
        XCTAssertTrue(model.order.isEmpty); XCTAssertNil(model.activeSession)
        try await model.reopen(session.id)
        XCTAssertEqual(model.activeSession?.storage.string,"中🙂\r\nx")
        try await model.prepareShutdown()
        let reopened = WorkspaceController()
        try await reopened.start(paths:WorkspacePaths(root:root))
        XCTAssertEqual(reopened.activeSession?.title,"测试草稿")
        XCTAssertEqual(reopened.activeSession?.storage.string,"中🙂\r\nx")
        try await reopened.prepareShutdown()
    }
    @MainActor func testFormalEditorLimitsUndoIndentThemeAndLayout() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-Editor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController()
        await controller.start(paths:WorkspacePaths(root:root))
        controller.showWindow(nil)
        let session = try XCTUnwrap(controller.model.activeSession), editor = controller.editor
        XCTAssertNotNil(editor.textLayoutManager)
        session.undo.groupsByEvent = false
        session.undo.beginUndoGrouping()
        editor.insertText("a\r\nb",replacementRange:NSRange(location:0,length:0))
        session.undo.endUndoGrouping()
        editor.setSelectedRange(NSRange(location:0,length:session.storage.length))
        editor.indent(remove:false)
        XCTAssertEqual(session.storage.string,"    a\r\n    b")
        session.undo.undo(); XCTAssertEqual(session.storage.string,"a\r\nb")
        session.undo.redo(); XCTAssertEqual(session.storage.string,"    a\r\n    b")
        func labels(_ view: NSView) -> [String] {
            (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(labels)
        }
        // The statistics task has not run yet; the caret is already on line 2.
        // A lagging whole-document line index must not make the column wrong.
        XCTAssertTrue(labels(try XCTUnwrap(controller.window?.contentView)).contains { $0.contains("列 6") })
        let revision = session.storage.revision
        session.storage.setAttributes([.foregroundColor:NSColor.systemBlue],range:NSRange(location:0,length:session.storage.length))
        let theme=NSMenuItem(); theme.representedObject="dark"; controller.selectTheme(theme)
        controller.toggleWrap(nil)
        controller.window?.setContentSize(NSSize(width:800,height:600))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(session.storage.revision,revision)
        XCTAssertGreaterThan(controller.scroll.frame.width,300)
        XCTAssertGreaterThan(controller.scroll.frame.height,250)
        let before = session.storage.string
        session.storage.replaceCharacters(in:NSRange(location:0,length:0),with:String(repeating:"x",count:4097))
        XCTAssertEqual(session.storage.string,before); XCTAssertEqual(session.storage.revision,revision)
        controller.model.totalUnitLimit = session.storage.length
        XCTAssertFalse(editor.shouldChangeText(in:NSRange(location:0,length:0),replacementString:"x"))
        XCTAssertEqual(session.undo.levelsOfUndo,200)
        // Render only this isolated application window for layout review.
        if let view=controller.window?.contentView, let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
            view.cacheDisplay(in:view.bounds,to:bitmap)
            if let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:URL(fileURLWithPath:"/private/tmp/Meridian-S2-window.png")) }
        }
        try await controller.model.prepareShutdown(); controller.close()
    }
    @MainActor func testImportDuplicateFileAndSaveRevisionWhileTyping() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-FileUI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let model=WorkspaceController(),url=root.appendingPathComponent("external.txt")
        try Data("原文\r\n".utf8).write(to:url)
        try await model.start(paths:WorkspacePaths(root:root.appendingPathComponent("workspace")))
        let read=try await model.files.read(url)
        try await model.imported(read,title:"external.txt")
        let session=try XCTUnwrap(model.activeSession), count=model.order.count
        try await model.imported(read,title:"duplicate")
        XCTAssertEqual(model.order.count,count); XCTAssertEqual(model.active,session.id)
        session.storage.replaceCharacters(in:NSRange(location:session.storage.length,length:0),with:"A")
        let revision=session.storage.revision
        let saving=Task { try await model.saveFile(session,to:url,encoding:.utf8,bom:false,saveAs:false) }
        await Task.yield()
        session.storage.replaceCharacters(in:NSRange(location:session.storage.length,length:0),with:"B")
        try await saving.value
        XCTAssertEqual(session.binding?.writtenRevision,revision)
        XCTAssertGreaterThan(session.storage.revision,revision)
        XCTAssertEqual(try String(contentsOf:url,encoding:.utf8),"原文\r\nA")
        try await model.prepareShutdown()
    }
    @MainActor func testWindowShowsNavigationAndAcceptsInputAfterLayout() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-Layout-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller=MainWindowController()
        await controller.start(paths:WorkspacePaths(root:root)); controller.showWindow(nil)
        try await Task.sleep(for:.milliseconds(500))
        let content=try XCTUnwrap(controller.window?.contentView)
        content.layoutSubtreeIfNeeded(); controller.window?.displayIfNeeded()
        XCTAssertGreaterThan(controller.editor.frame.height,100)
        controller.editor.insertText("visible text",replacementRange:NSRange(location:0,length:0))
        XCTAssertEqual(controller.model.activeSession?.storage.string,"visible text")
        try await Task.sleep(for:.milliseconds(500)); controller.window?.displayIfNeeded()
        var bitmap = content.bitmapImageRepForCachingDisplay(in:content.bounds)
        var topInset: CGFloat = 0
        var captureUnavailable = false
        if ProcessInfo.processInfo.environment["MERIDIAN_WINDOW_CAPTURE"] == "1", let window = controller.window {
            // Explicit local-only capture of this test window; never capture the desktop.
            let url = root.appendingPathComponent("window.png")
            let capture = Process(); capture.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
            capture.arguments = ["-x","-o","-l",String(window.windowNumber),url.path]
            try capture.run(); capture.waitUntilExit()
            if capture.terminationStatus == 0 { bitmap = NSBitmapImageRep(data:try Data(contentsOf:url)); topInset = window.frame.height-content.bounds.height }
            else { captureUnavailable = true; bitmap = nil }
        } else if let bitmap { content.cacheDisplay(in:content.bounds,to:bitmap) }
        if let bitmap {
            let scale=CGFloat(bitmap.pixelsWide)/content.bounds.width
            func contrast(_ region: NSRect) -> CGFloat {
                var minimum: CGFloat = 1, maximum: CGFloat = 0
                for y in stride(from:Int((region.minY + topInset)*scale),to:Int((region.maxY + topInset)*scale),by:2) {
                    for x in stride(from:Int(region.minX*scale),to:Int(region.maxX*scale),by:2) {
                        if let color=bitmap.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB) {
                            let value=(color.redComponent+color.greenComponent+color.blueComponent)/3
                            minimum=min(minimum,value); maximum=max(maximum,value)
                        }
                    }
                }
                return maximum-minimum
            }
            // These regions contain navigation labels and typed glyphs. A ruler
            // covering its neighbors made all three regions a single flat color.
            XCTAssertGreaterThan(contrast(NSRect(x:0,y:0,width:100,height:32)),0.35)
            XCTAssertGreaterThan(contrast(NSRect(x:10,y:55,width:190,height:105)),0.35)
            XCTAssertGreaterThan(contrast(NSRect(x:300,y:55,width:140,height:45)),0.35)
            if let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:URL(fileURLWithPath:"/private/tmp/Meridian-S2-full-window.png")) }
        }
        controller.window?.performClose(nil)
        XCTAssertFalse(controller.window?.isVisible ?? true)
        XCTAssertEqual(controller.model.activeSession?.storage.string,"visible text")
        controller.showWindow(nil)
        XCTAssertTrue(controller.window?.isVisible ?? false)
        XCTAssertEqual(controller.editor.string,"visible text")
        try await controller.model.prepareShutdown(); controller.close()
        if captureUnavailable { throw XCTSkip("The local test window could not be captured; window drawing requires manual verification.") }
    }
    @MainActor func testEmptyTabCloseFailureRetainsSessionAndOpenTab() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-CloseFailure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let model=WorkspaceController()
        try await model.start(paths:WorkspacePaths(root:root))
        let session=try XCTUnwrap(model.activeSession)
        try await model.worker.shutdown(requiredRevisions:[:]) // Isolated unavailable writer.
        do { try await model.close(session.id); XCTFail("closed without persisting the close") }
        catch { XCTAssertTrue(model.order.contains(session.id)); XCTAssertNotNil(model.sessions[session.id]); XCTAssertEqual(model.active,session.id) }
        XCTAssertFalse(model.saves.scheduler.readyToClose(session.id))
    }
    @MainActor func testPendingDurabilityAcknowledgementRunsInTrackingMode() async throws {
        let id=UUID()
        let saves=SaveCoordinator(clock: { ProcessInfo.processInfo.systemUptime }, writer: { batch in
            try await Task.sleep(for:.milliseconds(30))
            return CommitACK([id:1])
        })
        try saves.register(id,persistedRevision:0)
        try saves.enqueue(EditOperation(documentID:id,revision:1,range:NSRange(location:0,length:0),replacement:[97]))
        var done=false
        Task { try await saves.ensureDurable([id:1]); done=true }
        let deadline=Date().addingTimeInterval(3)
        // Yield to the main executor, then exercise the event tracking mode.
        await Task.yield()
        while !done && Date() < deadline {
            runTrackingSlice()
            await Task.yield()
        }
        XCTAssertTrue(done); XCTAssertTrue(saves.scheduler.allSaved())
    }
}

extension WorkspaceTests {
    @MainActor private func waitForSearch(_ panel: SearchPanel) async throws {
        let deadline = Date().addingTimeInterval(5)
        while panel.search.isSearching && Date() < deadline { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertFalse(panel.search.isSearching)
    }
    @MainActor func testSearchFindsColdAndUnsavedTabsWithoutLoadingColdEditor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S3-Cold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let prior = WorkspaceController(); try await prior.start(paths:WorkspacePaths(root:root))
        let cold = try XCTUnwrap(prior.activeSession)
        cold.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"冷草稿中的猫")
        try await prior.newDocument(); try await prior.prepareShutdown()
        let controller = MainWindowController(); await controller.start(paths:WorkspacePaths(root:root))
        defer { controller.close() }
        XCTAssertNil(controller.model.sessions[cold.id])
        let hot = try XCTUnwrap(controller.model.activeSession)
        hot.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"新输入猫🙂")
        XCTAssertFalse(controller.model.saves.scheduler.status(hot.id)?.isSaved ?? true)
        let panel = controller.searchPanel; panel.queryField.stringValue = "猫"; panel.show(allTabs:true)
        try await waitForSearch(panel)
        XCTAssertEqual(Set(panel.search.results.map { $0.hit.documentID }),[cold.id,hot.id])
        XCTAssertNil(controller.model.sessions[cold.id],"Search must not allocate an editor/undo stack for cold documents")
        try await controller.model.close(cold.id); try await waitForSearch(panel)
        XCTAssertEqual(panel.search.results.map { $0.hit.documentID },[hot.id])
        try await controller.model.prepareShutdown()
    }
    @MainActor func testSearchRejectsStaleClickAndReplacementAndUndoIsAtomic() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S3-Replace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:WorkspacePaths(root:root))
        defer { controller.close() }
        let session = try XCTUnwrap(controller.model.activeSession), panel = controller.searchPanel
        session.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"猫\r\n🙂猫 猫")
        session.undo.groupsByEvent = false
        panel.queryField.stringValue = "猫"; panel.show(allTabs:false); try await waitForSearch(panel)
        let old = try XCTUnwrap(panel.search.results.first)
        let plan = try ReplacementPlan.make(snapshot:controller.model.snapshot(session),query:"猫",replacement:"狗狗",sensitive:false)
        XCTAssertTrue(panel.apply(plan)); XCTAssertEqual(session.storage.string,"狗狗\r\n🙂狗狗 狗狗")
        session.undo.undo(); XCTAssertEqual(session.storage.string,"猫\r\n🙂猫 猫")
        session.undo.redo(); XCTAssertEqual(session.storage.string,"狗狗\r\n🙂狗狗 狗狗")
        XCTAssertFalse(panel.apply(plan))
        controller.editor.setSelectedRange(NSRange(location:2,length:0))
        panel.selectValidated(old); XCTAssertEqual(controller.editor.selectedRange(),NSRange(location:2,length:0))
        try await waitForSearch(panel); XCTAssertTrue(panel.search.results.isEmpty)
        try await controller.model.prepareShutdown()
    }
    @MainActor func testSearchHighlightAndMarkedTextDoNotChangeBodyOrUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S3-Highlight-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:WorkspacePaths(root:root)); controller.showWindow(nil)
        defer { controller.close() }
        let session = try XCTUnwrap(controller.model.activeSession), panel = controller.searchPanel
        session.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"猫\n🙂猫")
        let revision = session.storage.revision
        session.storage.setAttributes([.foregroundColor:NSColor.systemBlue],range:NSRange(location:0,length:1))
        panel.queryField.stringValue = "猫"; panel.show(allTabs:false); try await waitForSearch(panel)
        XCTAssertEqual(controller.editor.searchRanges.count,2)
        controller.window?.contentView?.layoutSubtreeIfNeeded(); controller.editor.displayIfNeeded()
        XCTAssertEqual(session.storage.revision,revision); XCTAssertFalse(session.undo.canUndo)
        XCTAssertEqual(session.storage.attributes(at:0,effectiveRange:nil)[.foregroundColor] as? NSColor,.systemBlue)
        let plan = try ReplacementPlan.make(snapshot:controller.model.snapshot(session),query:"猫",replacement:"狗",sensitive:false)
        controller.editor.setMarkedText("pin",selectedRange:NSRange(location:3,length:0),replacementRange:NSRange(location:0,length:0))
        XCTAssertTrue(controller.editor.hasMarkedText()); XCTAssertFalse(panel.apply(plan))
        controller.editor.unmarkText(); panel.hide(); XCTAssertTrue(controller.editor.searchRanges.isEmpty)
        try await controller.model.prepareShutdown()
    }
}

extension WorkspaceTests {
    @MainActor func testTabAndSearchNavigationKeepSelectionAndActiveIndicatorInSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S3-Navigation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:WorkspacePaths(root:root)); controller.showWindow(nil)
        defer { controller.close() }
        let first = try XCTUnwrap(controller.model.activeSession)
        controller.editor.insertText("A猫\n猫",replacementRange:NSRange(location:0,length:0))
        try await Task.sleep(for:.milliseconds(20))
        controller.editor.setSelectedRange(NSRange(location:1,length:1))
        controller.newDocument(nil)
        let deadline = Date().addingTimeInterval(5)
        while controller.model.active == first.id && Date() < deadline { try await Task.sleep(for:.milliseconds(10)) }
        let second = try XCTUnwrap(controller.model.activeSession)
        controller.editor.insertText("BBBB猫",replacementRange:NSRange(location:0,length:0))
        try await Task.sleep(for:.milliseconds(20))
        controller.editor.setSelectedRange(NSRange(location:2,length:0))
        func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        for id in [first.id,second.id,second.id,first.id,second.id] {
            let button = try XCTUnwrap(buttons(try XCTUnwrap(controller.window?.contentView)).first { $0.identifier?.rawValue == id.uuidString && $0.bezelStyle == .rounded })
            button.performClick(nil)
            let limit = Date().addingTimeInterval(2)
            while controller.model.active != id && Date() < limit { try await Task.sleep(for:.milliseconds(10)) }
            XCTAssertEqual(controller.editor.string,id == first.id ? "A猫\n猫" : "BBBB猫")
            XCTAssertEqual(controller.editor.selectedRange(),id == first.id ? NSRange(location:1,length:1) : NSRange(location:2,length:0))
            let active = buttons(try XCTUnwrap(controller.window?.contentView)).filter { $0.bezelStyle == .rounded && $0.state == .on && $0.identifier.flatMap({ UUID(uuidString:$0.rawValue) }) != nil }
            XCTAssertEqual(active.count,1); XCTAssertEqual(active.first?.identifier?.rawValue,id.uuidString); XCTAssertNotNil(active.first?.image)
        }
        let panel = controller.searchPanel; panel.queryField.stringValue = "猫"; panel.show(allTabs:true)
        try await waitForSearch(panel)
        let result = try XCTUnwrap(panel.search.results.first { $0.hit.documentID == first.id })
        func table(in view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.compactMap { table(in:$0) }.first }
        let list = try XCTUnwrap(table(in:panel.resultsView))
        list.selectRowIndexes(IndexSet(integer:1),byExtendingSelection:false)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(list.action),to:list.target,from:list))
        let limit = Date().addingTimeInterval(2)
        while controller.model.active != first.id && Date() < limit { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(controller.editor.selectedRange(),result.hit.range)
        XCTAssertEqual((controller.editor.string as NSString).substring(with:controller.editor.selectedRange()),"猫")
        XCTAssertEqual(list.selectedRow,1)
        controller.editor.setSelectedRange(NSRange(location:0,length:0))
        XCTAssertEqual(list.selectedRow,-1)
        try await controller.model.prepareShutdown()
    }
    @MainActor func testResultSelectionTracksMatchWhenEarlierDocumentAddsRows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S3-ResultSelection-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:WorkspacePaths(root:root))
        defer { controller.close() }
        let first = try XCTUnwrap(controller.model.activeSession)
        first.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"A猫猫")
        try await controller.model.newDocument()
        let second = try XCTUnwrap(controller.model.activeSession)
        second.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"B猫")
        let panel = controller.searchPanel; panel.queryField.stringValue = "猫"; panel.show(allTabs:true); try await waitForSearch(panel)
        func table(in view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.compactMap { table(in:$0) }.first }
        let list = try XCTUnwrap(table(in:panel.resultsView))
        let hit = try XCTUnwrap(panel.search.results.first { $0.hit.documentID == second.id })
        panel.selectValidated(hit); XCTAssertEqual(list.selectedRow,4)
        first.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"猫")
        try await waitForSearch(panel)
        XCTAssertEqual(list.selectedRow,5)
        XCTAssertEqual(controller.editor.selectedRange(),hit.hit.range)
        try await controller.model.prepareShutdown()
    }
}

extension WorkspaceTests {
    @MainActor func testThreeTabsRemainPackedInOrderAcrossSelectionAndResize() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S3-TabPositions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:WorkspacePaths(root:root))
        try await controller.model.newDocument(); try await controller.model.newDocument()
        controller.showWindow(nil); defer { controller.close() }
        let order = controller.model.order
        let content = try XCTUnwrap(controller.window?.contentView)
        func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        for width in [1240.0,800.0,1240.0] {
            controller.window?.setContentSize(NSSize(width:width,height:800))
            for id in order {
                let button = try XCTUnwrap(buttons(content).first { $0.identifier?.rawValue == id.uuidString && $0.bezelStyle == .rounded })
                button.performClick(nil)
                let limit = Date().addingTimeInterval(2)
                while controller.model.active != id && Date() < limit { try await Task.sleep(for:.milliseconds(10)) }
                try await Task.sleep(for:.milliseconds(20))
                content.layoutSubtreeIfNeeded()
                let frames = try order.map { id -> NSRect in
                    let button = try XCTUnwrap(buttons(content).first { $0.identifier?.rawValue == id.uuidString && $0.bezelStyle == .rounded })
                    let group = try XCTUnwrap(button.superview)
                    return group.convert(group.bounds,to:content)
                }
                XCTAssertEqual(controller.model.order,order)
                XCTAssertLessThan(frames[0].minX,15)
                for i in 1..<frames.count {
                    XCTAssertGreaterThanOrEqual(frames[i].minX,frames[i-1].maxX)
                    XCTAssertLessThanOrEqual(frames[i].minX-frames[i-1].maxX,12,"Tabs must not spread into separate gravity areas")
                }
                XCTAssertLessThan(frames[2].maxX,600)
            }
        }
        try await controller.model.prepareShutdown()
    }
}


extension WorkspaceTests {
    @MainActor private func typeResourceSample(_ phase: String) {
        // Ambient WebKit processes may belong to other apps; do not attribute their RSS to Meridian.
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:"/bin/ps"); process.arguments = ["-axo","pid=,rss=,comm="]
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let output = String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self); process.waitUntilExit()
            let own = String(ProcessInfo.processInfo.processIdentifier)
            let lines = output.split(separator:"\n").filter { line in
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                return parts.first.map(String.init) == own || line.contains("com.apple.WebKit")
            }
            print("S4_RESOURCE \(phase): PID RSS_KiB executable; ambient WebKit, not attributable\n"+lines.joined(separator:"\n"))
        } catch { print("S4_RESOURCE \(phase): process sample unavailable") }
    }
    @MainActor private func waitForTypes(_ controller: MainWindowController) async throws {
        let deadline = Date().addingTimeInterval(8)
        while controller.typePanel.result == nil && Date() < deadline { try await Task.sleep(for:.milliseconds(30)) }
        XCTAssertNotNil(controller.typePanel.result)
    }
    @MainActor func testS4JSONFormattingAtomicUndoStalePlanAndRendering() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S4-JSON-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:.init(root:root)); controller.showWindow(nil)
        let session = try XCTUnwrap(controller.model.activeSession), editor = controller.editor
        session.undo.groupsByEvent = false
        let original = #"{"a":9007199254740993,"a":1e400,"b":-0}"#
        session.undo.beginUndoGrouping(); editor.insertText(original,replacementRange:NSRange(location:0,length:0)); session.undo.endUndoGrouping()
        controller.typePanel.choose(.json); try await waitForTypes(controller)
        let revision = session.storage.revision
        controller.window?.contentView?.layoutSubtreeIfNeeded(); editor.displayIfNeeded()
        XCTAssertEqual(session.storage.revision,revision)
        XCTAssertGreaterThan(controller.typePanel.renderingValidationCount,0)
        var styled = false
        if let layout = editor.textLayoutManager, let content = layout.textContentManager {
            layout.ensureLayout(for:content.documentRange)
            layout.enumerateRenderingAttributes(from:content.documentRange.location,reverse:false) { _, attributes, _ in
                if let color = attributes[.foregroundColor] as? NSColor, color == .systemRed { styled = true }; return true
            }
        }
        XCTAssertTrue(styled,"JSON string uses temporary rendering color")
        XCTAssertTrue(controller.typePanel.result?.diagnostics.first?.warning == true)
        let analyzer = LanguageAnalyzer(), snapshot = controller.model.snapshot(session)
        let plan = try await analyzer.format(snapshot,compact:false)
        XCTAssertTrue(controller.typePanel.apply(plan)); XCTAssertTrue(session.storage.string.contains("\n"))
        session.undo.undo(); XCTAssertEqual(session.storage.string,original)
        session.undo.redo(); XCTAssertTrue(session.storage.string.contains("\n"))
        XCTAssertFalse(controller.typePanel.apply(plan))
        let next = try await analyzer.format(controller.model.snapshot(session),compact:true)
        session.undo.beginUndoGrouping()
        editor.setMarkedText("组词",selectedRange:NSRange(location:2,length:0),replacementRange:NSRange(location:0,length:0))
        XCTAssertFalse(controller.typePanel.apply(next))
        controller.typePanel.choose(.csv)
        XCTAssertEqual(controller.typePanel.activeLanguage,.json)
        XCTAssertEqual(controller.typePanel.typePicker.indexOfSelectedItem,2)
        editor.unmarkText(); session.undo.endUndoGrouping()
        try await controller.model.prepareShutdown(); controller.close()
    }
    @MainActor func testS4PreviewLifecycleCSVSourceRangesAndTabIsolation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S4-Preview-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:.init(root:root)); controller.showWindow(nil)
        let panel = controller.typePanel, first = try XCTUnwrap(controller.model.activeSession)
        controller.editor.insertText("# 中🙂\n\n<script>alert(1)</script>\n![x](../secret)\n",replacementRange:NSRange(location:0,length:0))
        panel.choose(.markdown); try await waitForTypes(controller); XCTAssertNil(panel.webHost)
        typeResourceSample("before-preview")
        panel.showPreview(2); try await waitForTypes(controller)
        try await Task.sleep(for:.milliseconds(700))
        typeResourceSample("preview-open")
        XCTAssertNotNil(panel.webHost)
        weak var host = panel.webHost
        weak var view = panel.webHost?.webView
        XCTAssertFalse(try XCTUnwrap(view).configuration.defaultWebpagePreferences.allowsContentJavaScript)
        panel.showPreview(0); XCTAssertNil(panel.webHost); XCTAssertNil(host)
        let releaseDeadline = Date().addingTimeInterval(5)
        while view != nil && Date() < releaseDeadline { try await Task.sleep(for:.milliseconds(50)) }
        XCTAssertNil(view)
        try await Task.sleep(for:.milliseconds(700))
        typeResourceSample("after-release")
        try await controller.model.newDocument()
        controller.editor.insertText("name,value\r\n中🙂,=1+2\r\n",replacementRange:NSRange(location:0,length:0))
        panel.choose(.csv); panel.showPreview(2); try await waitForTypes(controller)
        XCTAssertEqual(panel.table.numberOfRows,2); XCTAssertEqual(panel.table.numberOfColumns,2)
        panel.locateCSV(row:1,column:1)
        XCTAssertEqual((controller.editor.string as NSString).substring(with:controller.editor.selectedRange()),"=1+2")
        let second = try XCTUnwrap(controller.model.activeSession)
        second.tab.languageOptions.delimiter = 59; second.tab.languageOptions.header = true
        try await controller.model.select(first.id)
        XCTAssertNil(panel.result); XCTAssertNil(panel.webHost); XCTAssertEqual(panel.mode.selectedSegment,0)
        try await waitForTypes(controller); XCTAssertEqual(panel.result?.documentID,first.id)
        XCTAssertEqual(panel.activeLanguage,.markdown)
        try await controller.model.select(second.id)
        try await controller.model.prepareShutdown(); controller.close()
        let reopened = WorkspaceController(); try await reopened.start(paths:.init(root:root))
        XCTAssertEqual(reopened.activeSession?.tab.languageOptions.override,.csv)
        XCTAssertEqual(reopened.activeSession?.tab.languageOptions.delimiter,59)
        XCTAssertEqual(reopened.activeSession?.tab.languageOptions.header,true)
        try await reopened.prepareShutdown()
    }
    @MainActor func testS4JSONTreeBatchesAndDisabledModuleKeepsSaving() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S4-Tree-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:.init(root:root)); controller.showWindow(nil)
        let panel = controller.typePanel, session = try XCTUnwrap(controller.model.activeSession)
        let source = "[\n"+Array(repeating:"0",count:450).joined(separator:",\n")+"\n]"
        controller.editor.insertText(source,replacementRange:NSRange(location:0,length:0)); panel.choose(.json); panel.showPreview(2)
        try await waitForTypes(controller)
        XCTAssertEqual(panel.tree.numberOfRows,202)
        let old = controller.model.snapshot(session)
        session.tab.languageOptions.enabled = false; panel.refresh()
        XCTAssertEqual(panel.activeLanguage,.text); XCTAssertNil(panel.result); XCTAssertNil(panel.webHost)
        controller.editor.insertText(" ",replacementRange:NSRange(location:0,length:0))
        try await controller.model.saves.ensureDurable([session.id:session.storage.revision])
        let stored = try await controller.model.worker.restore(session.id)
        XCTAssertEqual(stored.snapshot?.text," "+old.text)
        try await controller.model.prepareShutdown(); controller.close()
    }
}


extension WorkspaceTests {
    @MainActor func testS4CSVControlsUpdateHeaderDelimiterAndVisibleCells() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S4-CSV-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller = MainWindowController(); await controller.start(paths:.init(root:root)); controller.showWindow(nil)
        let panel = controller.typePanel, session = try XCTUnwrap(controller.model.activeSession)
        let original = "名称;值\r\n中文;00123\r\n公式;=1+2\r\n"
        controller.editor.insertText(original,replacementRange:NSRange(location:0,length:0)); panel.choose(.csv); panel.showPreview(2)
        try await waitForTypes(controller); XCTAssertEqual(panel.table.numberOfColumns,1)
        panel.delimiter.selectItem(at:2)
        panel.refresh() // A save ACK during control tracking must not reset the pending choice.
        XCTAssertEqual(panel.delimiter.indexOfSelectedItem,2)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(panel.delimiter.action),to:panel.delimiter.target,from:panel.delimiter))
        try await waitForTypes(controller)
        XCTAssertEqual(panel.table.numberOfColumns,2); XCTAssertEqual(panel.table.numberOfRows,3)
        panel.header.state = .on
        panel.refresh()
        XCTAssertEqual(panel.header.state,.on)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(panel.header.action),to:panel.header.target,from:panel.header))
        try await waitForTypes(controller)
        XCTAssertTrue(session.tab.languageOptions.header)
        XCTAssertEqual(panel.table.numberOfRows,2); XCTAssertEqual(panel.table.tableColumns.map(\.title),["名称","值"])
        XCTAssertNotNil(panel.table.headerView)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let cell = panel.table.view(atColumn:1,row:0,makeIfNecessary:true) as? NSTextField
        XCTAssertEqual(cell?.stringValue,"00123")
        panel.locateCSV(row:1,column:1)
        XCTAssertEqual((controller.editor.string as NSString).substring(with:controller.editor.selectedRange()),"00123")
        panel.header.performClick(nil); try await waitForTypes(controller)
        XCTAssertEqual(panel.table.numberOfRows,3); XCTAssertEqual(panel.table.tableColumns.map(\.title),["列 1","列 2"])
        panel.delimiter.selectItem(at:0); _ = NSApp.sendAction(try XCTUnwrap(panel.delimiter.action),to:panel.delimiter.target,from:panel.delimiter)
        panel.delimiter.selectItem(at:2); _ = NSApp.sendAction(try XCTUnwrap(panel.delimiter.action),to:panel.delimiter.target,from:panel.delimiter)
        try await waitForTypes(controller)
        XCTAssertEqual(panel.table.numberOfColumns,2); XCTAssertEqual(session.storage.string,original)
        try await controller.model.prepareShutdown(); controller.close()
    }
}

private actor S5FailingWriter {
    var failing = true
    func allow() { failing=false }
    func commit(_ batch:SaveBatch,worker:StoreWorker) async throws -> CommitACK {
        if failing { throw StoreFailure(.full,operation:"isolated save failure") }
        return try await worker.commit(batch)
    }
}
extension WorkspaceTests {
    @MainActor func testS5FailureThenTypingSwitchExportRetrySaveAsAndQuit() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Failure-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let model=WorkspaceController(), gate=S5FailingWriter(), worker=model.worker
        model.saves=SaveCoordinator(clock:{ ProcessInfo.processInfo.systemUptime },writer:{ try await gate.commit($0,worker:worker) })
        try await model.start(paths:.init(root:root))
        let first=try XCTUnwrap(model.activeSession)
        first.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"失败后仍保留🙂")
        do { try await model.close(first.id); XCTFail("failed save must keep tab") } catch { }
        XCTAssertTrue(model.order.contains(first.id)); XCTAssertFalse(try XCTUnwrap(model.saves.scheduler.status(first.id)).isSaved)
        first.storage.replaceCharacters(in:NSRange(location:first.storage.length,length:0),with:"\n继续输入")
        let pending=model.saves.scheduler.pendingCount
        try await model.newDocument()
        let second=try XCTUnwrap(model.activeSession)
        second.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"第二标签")
        try await model.select(first.id)
        XCTAssertEqual(first.storage.string,"失败后仍保留🙂\n继续输入")
        XCTAssertGreaterThan(model.saves.scheduler.pendingCount,pending)
        let exported=root.appendingPathComponent("export.txt")
        _ = try await model.files.save(model.snapshot(first),to:exported,expected:nil)
        XCTAssertEqual(try String(contentsOf:exported,encoding:.utf8),first.storage.string)
        do { try await model.prepareShutdown(); XCTFail("failed quit must not claim success") } catch { }
        XCTAssertTrue(model.opened); XCTAssertGreaterThan(model.saves.scheduler.pendingCount,0)
        model.resumeAfterCancelledQuit(); await gate.allow(); model.saves.retry()
        let saved=root.appendingPathComponent("save-as.txt")
        try await model.saveFile(first,to:saved,encoding:.utf8,bom:false,saveAs:true)
        XCTAssertEqual(first.binding?.writtenRevision,first.storage.revision)
        try await model.prepareShutdown()
        let reopened=WorkspaceController(); try await reopened.start(paths:.init(root:root))
        XCTAssertEqual(reopened.activeSession?.storage.string,first.storage.string)
        try await reopened.select(second.id); XCTAssertEqual(reopened.activeSession?.storage.string,"第二标签")
        try await reopened.prepareShutdown()
    }
    @MainActor func testS5PreferencesUseActualControlsAndRetainRevisionSelectionAndUndo() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Preferences-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller=MainWindowController(); await controller.start(paths:.init(root:root)); controller.showWindow(nil)
        let session=try XCTUnwrap(controller.model.activeSession), editor=controller.editor
        session.undo.groupsByEvent=false; session.undo.beginUndoGrouping()
        editor.insertText("{\"x\":1}",replacementRange:NSRange(location:0,length:0)); session.undo.endUndoGrouping()
        editor.setSelectedRange(NSRange(location:2,length:1)); controller.typePanel.choose(.json)
        let revision=session.storage.revision
        let panel=WorkspacePanel(model:controller.model,onPreferences:{ })
        panel.showWindow(nil); panel.reload()
        func descendants(_ view:NSView) -> [NSView] { [view]+view.subviews.flatMap(descendants) }
        let views=descendants(try XCTUnwrap(panel.window?.contentView))
        let popups=views.compactMap { $0 as? NSPopUpButton }
        let font=try XCTUnwrap(popups.first { $0.itemTitles.contains("18") }); font.selectItem(withTitle:"18")
        let indent=try XCTUnwrap(popups.first { $0.itemTitles == ["2","4","8"] }); indent.selectItem(withTitle:"2")
        let types=try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "启用类型功能" }); types.state = .off
        let save=try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "保存设置" }); save.performClick(nil)
        for _ in 0..<100 { if controller.model.presentation.fontSize == 18 { break }; try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(controller.model.presentation.fontSize,18); XCTAssertEqual(controller.model.presentation.indentWidth,2)
        XCTAssertFalse(controller.model.presentation.typesEnabled)
        // Rebind through the production model callback, as the real panel does.
        controller.model.onChange?()
        XCTAssertEqual(editor.font?.pointSize,18); XCTAssertEqual(editor.indentWidth,2)
        XCTAssertEqual(controller.typePanel.activeLanguage,.text)
        XCTAssertEqual(editor.selectedRange(),NSRange(location:2,length:1)); XCTAssertEqual(session.storage.revision,revision)
        session.undo.undo(); XCTAssertEqual(session.storage.string,"")
        session.undo.redo(); XCTAssertEqual(session.storage.string,"{\"x\":1}")
        try await controller.model.close(session.id)
        XCTAssertNil(controller.model.saves.scheduler.status(session.id))
        try await controller.model.reopen(session.id)
        XCTAssertEqual(controller.model.activeSession?.storage.string,"{\"x\":1}"); XCTAssertEqual(editor.font?.pointSize,18)
        try await controller.model.prepareShutdown(); panel.close(); controller.close()
        let reopened=WorkspaceController(); try await reopened.start(paths:.init(root:root))
        XCTAssertEqual(reopened.presentation.fontSize,18); XCTAssertFalse(reopened.presentation.typesEnabled)
        try await reopened.prepareShutdown()
    }
    @MainActor func testS5TrashLoadedDraftRestoresTextAndFreshDefaultWrap() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Trash-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let model=WorkspaceController(); try await model.start(paths:.init(root:root))
        let session=try XCTUnwrap(model.activeSession)
        session.storage.replaceCharacters(in:NSRange(location:0,length:0),with:"回收可恢复\n🙂")
        try await model.trash(session.id)
        XCTAssertFalse(model.order.contains(session.id)); XCTAssertNil(model.metadata[session.id]); XCTAssertNil(model.saves.scheduler.status(session.id))
        let page=try await model.worker.draftPage(.trash); XCTAssertEqual(page.entries.map(\.id),[session.id])
        try await model.restoreTrash(session.id)
        XCTAssertEqual(model.activeSession?.storage.string,"回收可恢复\n🙂")
        var prefs=model.presentation; prefs.defaultWrap=false; try await model.updatePreferences(prefs)
        try await model.newDocument(); XCTAssertFalse(try XCTUnwrap(model.activeSession).tab.wrapEnabled)
        try await model.select(session.id); XCTAssertTrue(try XCTUnwrap(model.activeSession).tab.wrapEnabled)
        try await model.prepareShutdown()
    }
}

extension WorkspaceTests {
    @MainActor func testTabClickKeepsSelectionWhenAlreadyActiveOrSwitchDeniedByMarkedText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-TabAction-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let c = MainWindowController(); await c.start(paths: .init(root: root)); c.showWindow(nil)
        let first = try XCTUnwrap(c.model.active)
        try await c.model.newDocument(); let second = try XCTUnwrap(c.model.active)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let tabs = descendants(try XCTUnwrap(c.window?.contentView)).compactMap { $0 as? NSButton }.filter { $0.bezelStyle == .rounded && $0.action == NSSelectorFromString("selectTab:") }
        let old = try XCTUnwrap(tabs.first { $0.identifier?.rawValue == second.uuidString })
        let other = try XCTUnwrap(tabs.first { $0.identifier?.rawValue == first.uuidString })
        old.performClick(nil)
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(c.model.active, second); XCTAssertEqual(old.state, .on); XCTAssertEqual(other.state, .off)
        c.editor.setMarkedText("候选", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(c.editor.hasMarkedText())
        other.performClick(nil)
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(c.editor.hasMarkedText())
        XCTAssertEqual(c.model.active, second); XCTAssertEqual(old.state, .on); XCTAssertEqual(other.state, .off)
        c.editor.unmarkText(); c.typePanel.stop()
        try await c.model.prepareShutdown(); c.close()
    }

    @MainActor func testHundredTabsSidebarFitsAllRowsAndScrollsToLast() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Sidebar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let worker = StoreWorker(), paths = WorkspacePaths(root: root)
        _ = try await worker.open(paths)
        var ids: [UUID] = []
        for index in 0..<100 { ids.append(try await worker.createDocument(title: "测试 \(index)")) }
        try await worker.saveTabs(ids.map { TabState(documentID: $0) }, active: ids[0], presentation: .init())
        try await worker.shutdown(requiredRevisions: [:])
        let c = MainWindowController(); await c.start(paths: paths); c.showWindow(nil)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let sidebar = try XCTUnwrap(descendants(try XCTUnwrap(c.window?.contentView)).compactMap { $0 as? NSScrollView }.first { $0.identifier?.rawValue == "workspace-sidebar" })
        let originalRows = descendants(try XCTUnwrap(sidebar.documentView)).compactMap { $0 as? NSButton }.filter { $0.identifier != nil }.map(ObjectIdentifier.init)
        for id in [ids[0], ids[99], ids[49], ids[0]] {
            try await c.model.select(id); c.window?.contentView?.layoutSubtreeIfNeeded()
            let document = try XCTUnwrap(sidebar.documentView)
            let buttons = descendants(document).compactMap { $0 as? NSButton }.filter { $0.identifier != nil }
            XCTAssertEqual(buttons.count, 100)
            XCTAssertEqual(buttons.map(ObjectIdentifier.init), originalRows)
            let last = try XCTUnwrap(buttons.first { $0.title == "测试 99" })
            XCTAssertGreaterThan(document.bounds.height, sidebar.contentSize.height)
            XCTAssertGreaterThanOrEqual(document.bounds.height, last.frame.maxY)
            XCTAssertEqual(buttons.map(\.title), (0..<100).map { "测试 \($0)" })
            document.scrollToVisible(last.frame)
            XCTAssertTrue(document.visibleRect.intersects(last.frame))
        }
        try await c.model.prepareShutdown(); c.close()
    }

    @MainActor func testS5ReleaseNativeMeasurements() async throws {
        #if DEBUG
        throw XCTSkip("Release-only, opt-in native measurements")
        #else
        guard let output = ProcessInfo.processInfo.environment["MERIDIAN_NATIVE_METRICS_OUTPUT"] else {
            throw XCTSkip("opt-in native measurements; no long-session load")
        }
        NSApp.windows.forEach { $0.orderOut(nil) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Metrics-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = WorkspacePaths(root: root), seed = StoreWorker()
        _ = try await seed.open(paths)
        let row = "中文🙂 English e\u{301}\n{\"key\":42}\nname,value\n甲,1\nSELECT id FROM notes;\n"
        let rowUnits = Array(row.utf16)
        var units: [UInt16] = []
        while units.count + rowUnits.count <= 52_400 { units.append(contentsOf: rowUnits) }
        units.append(contentsOf: repeatElement(32, count: 52_400 - units.count)); units.append(10)
        var ids: [UUID] = [], hash = SHA256()
        for index in 0..<100 {
            let body = Array("S5_NEEDLE_\(index)\n".utf16) + units
            let id = try await seed.createDocument(title: "采样 \(index)", codeUnits: body)
            ids.append(id); hash.update(data: TextSnapshot(documentID: id, codeUnits: body).utf16LE)
        }
        try await seed.saveTabs(ids.map { TabState(documentID: $0) }, active: ids[0], presentation: .init())
        try await seed.shutdown(requiredRevisions: [:])
        print("S5 native metrics: isolated 100-document corpus ready")
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func metric(_ values: [Double]) -> [String: Any] {
            let sorted = values.sorted()
            func rank(_ p: Double) -> Double { sorted[max(0, Int(ceil(p * Double(sorted.count))) - 1)] }
            return ["samples_ms": values, "p50_ms": rank(0.5), "p95_ms": rank(0.95), "p99_ms": rank(0.99)]
        }
        func display(_ c: MainWindowController) {
            c.window?.contentView?.layoutSubtreeIfNeeded(); c.window?.displayIfNeeded()
        }
        var restore: [Double] = []
        for _ in 0..<20 {
            let start = now(), c = MainWindowController()
            await c.start(paths: paths); c.showWindow(nil); display(c)
            restore.append((now() - start) * 1000)
            XCTAssertTrue(c.ready); XCTAssertTrue(c.editor.isEditable)
            XCTAssertEqual(c.model.order.count, 100); XCTAssertEqual(c.model.sessions.count, 1)
            XCTAssertTrue(c.editor.string.hasPrefix("S5_NEEDLE_0\n"))
            c.typePanel.stop(); c.searchPanel.hide()
            try await c.model.prepareShutdown(); c.close()
        }
        print("S5 native metrics: 20 controller restores completed")
        let c = MainWindowController()
        await c.start(paths: paths); c.showWindow(nil)
        var switches: [Double] = []
        for id in ids {
            let start = now(); try await c.model.select(id); display(c)
            switches.append((now() - start) * 1000)
            XCTAssertEqual(c.model.sessions.values.reduce(0) { $0 + $1.content.textLayoutManagers.count }, 1)
        }
        XCTAssertEqual(c.model.sessions.count, 100)
        print("S5 native metrics: 100 cold tab switches completed")
        try await c.model.select(ids[0])
        let session = try XCTUnwrap(c.model.activeSession)
        var pending: [Int64: Double] = [:], acknowledgements: [Double] = [], edits: [Double] = []
        let original = c.model.saves.onStateChange
        c.model.saves.onStateChange = { [weak c] in
            original?()
            guard let durable = c?.model.saves.scheduler.status(session.id)?.persistedRevision else { return }
            for (revision, start) in pending where revision <= durable {
                acknowledgements.append((now() - start) * 1000); pending.removeValue(forKey: revision)
            }
        }
        let began = now()
        // Natural 1-second maximum scheduling stays in force throughout the run.
        // Do not call ensureDurable/flush per edit: that would bypass the scheduler.
        while now() - began < 60 {
            let start = now(), revision = session.storage.revision + 1
            pending[revision] = start
            c.editor.insertText("中🙂e\u{301}\n", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertEqual(session.storage.revision, revision)
            display(c); edits.append((now() - start) * 1000)
            try await Task.sleep(for: .milliseconds(100))
        }
        let inputDuration = now() - began
        let deadline = now() + 5
        while !pending.isEmpty && now() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(pending.isEmpty); XCTAssertEqual(acknowledgements.count, edits.count)
        print("S5 native metrics: 60-second input/ACK measurements completed")
        c.model.saves.onStateChange = original
        try await c.model.newDocument()
        c.editor.insertText("# 预览释放采样\n\n中文🙂 **Markdown**\n", replacementRange: NSRange(location: 0, length: 0))
        c.typePanel.choose(.markdown)
        var released = 0
        for _ in 0..<100 {
            c.typePanel.showPreview(2)
            let deadline = now() + 5
            while (c.typePanel.webHost == nil || c.typePanel.webHost?.webView.isLoading == true) && now() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNotNil(c.typePanel.webHost)
            XCTAssertFalse(c.typePanel.webHost?.webView.isLoading ?? true)
            XCTAssertNotNil(c.typePanel.webHost?.webView.url)
            weak var host = c.typePanel.webHost
            weak var webView = c.typePanel.webHost?.webView
            c.typePanel.showPreview(0)
            let releaseDeadline = now() + 2
            while (host != nil || webView != nil) && now() < releaseDeadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNil(host); XCTAssertNil(webView)
            if host == nil && webView == nil { released += 1 }
        }
        c.typePanel.stop(); c.searchPanel.hide()
        try await c.model.prepareShutdown(); c.close()
        print("S5 native metrics: 100 preview release cycles completed")
        let report: [String: Any] = [
            "scope": "Release formal controller restore/AppKit display calls, natural continuous-input save ACK, and preview object release; not process launch, compositor frames, Instruments leaks or WebKit helper memory",
            "system": ProcessInfo.processInfo.operatingSystemVersionString,
            "corpus_documents": 100, "corpus_sha256": hash.finalize().map { String(format: "%02x", $0) }.joined(),
            "corpus_utf16_bytes": 100 * units.count * 2 + (0..<100).reduce(0) { $0 + "S5_NEEDLE_\($1)\n".utf16.count * 2 },
            "os_page_cache_evicted": false, "restore_repeats": 20, "restore_and_display_call": metric(restore),
            "cold_tab_select_and_display_call": metric(switches), "input_seconds": inputDuration,
            "input_and_display_call": metric(edits), "input_to_durable_ack_including_schedule": metric(acknowledgements),
            "preview_cycles": 100, "preview_host_and_webview_released_cycles": released,
            "ack_p95_below_1200ms": (metric(acknowledgements)["p95_ms"] as? Double ?? .infinity) < 1200
        ]
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: destination, options: .atomic)
        #endif
    }

    @MainActor func testS5NativeLongSessionRecordsGrowthAndRecovery() async throws {
        let env=ProcessInfo.processInfo.environment
        guard let duration=env["MERIDIAN_SOAK_SECONDS"].flatMap(Double.init), duration >= 30,
              let output=env["MERIDIAN_SOAK_OUTPUT"] else { throw XCTSkip("opt-in real-time native soak; not replaced by simulated time") }
        NSApp.windows.forEach { $0.orderOut(nil) }
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Soak-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let controller=MainWindowController(); await controller.start(paths:.init(root:root))
        let first=try XCTUnwrap(controller.model.activeSession)
        first.undo.groupsByEvent=false
        try await controller.model.newDocument(); let markdown=try XCTUnwrap(controller.model.activeSession)
        controller.editor.insertText("# 长时间测试\n\n中文🙂与 **Markdown**。\n",replacementRange:NSRange(location:0,length:0)); controller.typePanel.choose(.markdown)
        try await controller.model.select(first.id)
        let started=Date(), start=ProcessInfo.processInfo.systemUptime
        var steps=0, samples:[[String:Any]]=[]
        let destination=URL(fileURLWithPath:output)
        try FileManager.default.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
        func record(_ complete:Bool) async throws {
            let usage=try await controller.model.worker.usage()
            samples.append(["elapsed_seconds":ProcessInfo.processInfo.systemUptime-start,"steps":steps,"loaded_sessions":controller.model.sessions.count,"body_units":controller.model.sessions.values.reduce(0) { $0+$1.storage.length },"pending_bytes":controller.model.saves.scheduler.pendingBytes,"database_bytes":usage.databaseBytes,"wal_bytes":usage.walBytes,"backup_bytes":usage.backupBytes,"edit_count":usage.editCount,"receipt_count":usage.receiptCount])
            let report:[String:Any]=["complete":complete,"started":started.ISO8601Format(),"requested_seconds":duration,"elapsed_seconds":ProcessInfo.processInfo.systemUptime-start,"scope":"real-time native controller/edit/save/tab/WebView soak in isolated hidden window; excludes human IME, VoiceOver, compositor latency and physical footprint", "samples":samples]
            try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:destination,options:.atomic)
        }
        try await record(false)
        while ProcessInfo.processInfo.systemUptime-start < duration {
            if steps.isMultiple(of:60) {
                try await controller.model.select(markdown.id); controller.typePanel.showPreview(2)
                try await Task.sleep(for:.milliseconds(350))
                controller.typePanel.showPreview(0); try await controller.model.select(first.id)
            }
            first.undo.beginUndoGrouping()
            if first.storage.length > 4096 { controller.editor.insertText("",replacementRange:NSRange(location:0,length:first.storage.length)) }
            controller.editor.insertText("中文🙂e\u{301}\n",replacementRange:NSRange(location:0,length:0))
            first.undo.endUndoGrouping()
            if steps.isMultiple(of:30) { first.undo.undo(); first.undo.redo() }
            if steps.isMultiple(of:120) {
                try await controller.model.close(markdown.id); try await controller.model.reopen(markdown.id); try await controller.model.select(first.id)
            }
            if steps.isMultiple(of:60) { try await record(false) }
            steps+=1; try await Task.sleep(for:.seconds(1))
        }
        let expected=controller.model.snapshot(first)
        try await controller.model.saves.ensureDurable([first.id:first.storage.revision])
        try await record(false)
        try await controller.model.prepareShutdown(); controller.close()
        let reopened=WorkspaceController(); try await reopened.start(paths:.init(root:root)); try await reopened.select(first.id)
        XCTAssertEqual(reopened.activeSession?.storage.string,expected.text)
        try await reopened.prepareShutdown()
        var report=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:destination)) as? [String:Any])
        report["complete"]=true; report["recovery_matches"]=true
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:destination,options:.atomic)
    }
}
