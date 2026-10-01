import AppKit
import WebKit
import XCTest
import MeridianCore
import MeridianProbeSupport
@testable import Meridian

@MainActor
private final class EditorHarness {
    let document = DocumentSession(title: "isolated-probe")
    let layout = NSLayoutManager()
    let container: NSTextContainer
    let editor: EditorView
    private let content2 = NSTextContentStorage()
    private let layout2 = NSTextLayoutManager()
    private let engine2: Bool
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

    init(wrap: Bool = true, engine2: Bool = true) {
        self.engine2 = engine2
        let documentWidth: CGFloat = wrap ? 800 : 524_289 * 14
        container = NSTextContainer(containerSize: NSSize(width: wrap ? 760 : documentWidth,
                                                         height: CGFloat.greatestFiniteMagnitude))
        layout.allowsNonContiguousLayout = true
        if engine2 {
            content2.textStorage = document.storage
            content2.addTextLayoutManager(layout2)
            layout2.textContainer = container
        } else {
            layout.addTextContainer(container)
            document.storage.addLayoutManager(layout)
        }
        editor = EditorView(frame: NSRect(x: 0,y: 0,width: documentWidth,height: 600), textContainer: container)
        editor.isRichText = false
        editor.enforcesProbeLimits = false // Compare rejected engines and above-limit original fixtures too.
        editor.isVerticallyResizable = true
        // A finite document width avoids AppKit computing the entire text extent on each edit.
        editor.isHorizontallyResizable = false
        editor.maxSize = NSSize(width: documentWidth, height: CGFloat.greatestFiniteMagnitude)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = !wrap
        scroll.documentView = editor
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 14,weight: .regular)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.documentUndo = document.undo
    }

    func highlight() {
        if engine2 { layout2.setRenderingAttributes([.foregroundColor: NSColor.systemBlue], for: content2.documentRange) }
        else { layout.addTemporaryAttribute(.foregroundColor, value: NSColor.systemBlue, forCharacterRange: NSRange(location: 0, length: document.storage.length)) }
    }

    func visibleLayout() {
        if engine2 { layout2.ensureLayout(for: NSRect(x: 0,y: 0,width: 760,height: 600)) }
        else { layout.ensureLayout(forBoundingRect: NSRect(x: 0,y: 0,width: 760,height: 600), in: container) }
    }
}

final class NativeProbeTests: XCTestCase {
    @MainActor
    func testTextKit2DocumentsHaveIndependentUndoAndReplayForOneHundredAlternatingEdits() throws {
        let workspace = try ProbeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let controller = ProbeWindowController(workspace: workspace)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        defer { controller.close() }
        var replay = controller.documents.map { TextSnapshot(documentID: $0.id, text: "") }
        for index in 0..<2 {
            controller.documents[index].undo.groupsByEvent = false
            controller.documents[index].storage.onEdit = { operation in
                do { try replay[index].apply(operation) } catch { XCTFail("Replay must remain continuous: \(error)") }
            }
        }
        for turn in 0..<100 {
            let index = turn % 2
            XCTAssertTrue(controller.selectDocument(index))
            let document = controller.documents[index]
            let other = controller.documents[1 - index].storage.string
            let before = document.storage.string
            controller.textView.breakUndoCoalescing()
            document.undo.beginUndoGrouping()
            controller.textView.insertText("\(turn)🙂", replacementRange: NSRange(location: document.storage.length, length: 0))
            document.undo.endUndoGrouping()
            let after = document.storage.string
            document.undo.undo()
            XCTAssertEqual(document.storage.string, before)
            XCTAssertEqual(controller.documents[1 - index].storage.string, other)
            document.undo.redo()
            XCTAssertEqual(document.storage.string, after)
        }
        for index in 0..<2 {
            XCTAssertEqual(replay[index].codeUnits, Array(controller.documents[index].storage.string.utf16))
            XCTAssertEqual(replay[index].revision, controller.documents[index].storage.revision)
        }
    }

    @MainActor
    func testResourceLimitRejectsPasteAndJoinedParagraphWithoutChangingDraft() {
        let harness = EditorHarness()
        let editor = harness.editor
        let storage = harness.document.storage
        editor.enforcesProbeLimits = true
        var rejection: String?
        editor.onRejectedEdit = { rejection = $0 }
        editor.insertText("保留正文🙂", replacementRange: NSRange(location: 0, length: 0))
        let before = storage.string
        let revision = storage.revision
        editor.insertText(String(repeating: "a", count: EditorView.maximumParagraphUnits + 1), replacementRange: NSRange(location: 0, length: storage.length))
        XCTAssertNotNil(rejection)
        XCTAssertEqual(storage.string, before)
        XCTAssertEqual(storage.revision, revision)
        let half = EditorView.maximumParagraphUnits / 2 + 1
        storage.restore(String(repeating: "中", count: half) + "\n" + String(repeating: "a", count: half))
        let seeded = storage.string
        editor.insertText("", replacementRange: NSRange(location: half, length: 1))
        XCTAssertEqual(storage.string, seeded, "Removing a newline must not create an above-limit paragraph")
        XCTAssertEqual(storage.revision, 0)
        XCTAssertEqual(storage.replacementViolation(in: NSRange(location: 0, length: 0), with: "x", maximumDocumentUnits: 1, maximumParagraphUnits: 4096), 2)
        XCTAssertEqual(storage.replacementViolation(in: NSRange(location: NSNotFound, length: 1), with: "x", maximumDocumentUnits: 10000, maximumParagraphUnits: 4096), 1)
    }

    @MainActor
    func testEditingChannelsAndProgrammaticMarkedTextReplay() throws {
        let harness = EditorHarness()
        let storage = harness.document.storage
        let editor = harness.editor
        var replay = TextSnapshot(documentID: storage.documentID, text: "")
        var replayFailure: Error?
        harness.document.undo.groupsByEvent = false
        func event(_ action: () -> Void) {
            harness.document.undo.beginUndoGrouping()
            action()
            harness.document.undo.endUndoGrouping()
        }
        storage.onEdit = { edit in do { try replay.apply(edit) } catch { replayFailure = error } }
        event { editor.insertText("中文🙂\r\n", replacementRange: NSRange(location: 0,length: 0)) }
        editor.setSelectedRange(NSRange(location: 2,length: 2))
        event { editor.deleteBackward(nil) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("富文本正文 e\u{301}", forType: .string)
        event { XCTAssertTrue(editor.readSelection(from: pasteboard)) }
        let before = storage.string
        editor.breakUndoCoalescing()
        harness.document.undo.beginUndoGrouping()
        editor.insertText("撤销测试", replacementRange: NSRange(location: storage.length,length: 0))
        harness.document.undo.endUndoGrouping()
        harness.document.undo.undo()
        XCTAssertEqual(storage.string, before)
        harness.document.undo.redo()
        editor.setSelectedRange(NSRange(location: storage.length,length: 0))
        event { editor.setMarkedText("pin", selectedRange: NSRange(location: 3,length: 0), replacementRange: NSRange(location: NSNotFound,length: 0)) }
        XCTAssertTrue(editor.hasMarkedText())
        event { editor.setMarkedText("拼", selectedRange: NSRange(location: 1,length: 0), replacementRange: NSRange(location: NSNotFound,length: 0)) }
        let revision = storage.revision
        harness.highlight()
        XCTAssertEqual(storage.revision, revision)
        XCTAssertTrue(editor.hasMarkedText())
        event { editor.insertText("拼音", replacementRange: NSRange(location: NSNotFound,length: 0)) }
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertTrue(storage.string.hasSuffix("拼音"))
        event { editor.setMarkedText("cancel", selectedRange: NSRange(location: 6,length: 0), replacementRange: NSRange(location: NSNotFound,length: 0)) }
        event { editor.insertText("", replacementRange: editor.markedRange()) }
        event { editor.unmarkText() }
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertNil(replayFailure)
        XCTAssertEqual(replay.codeUnits, Array(storage.string.utf16))
        XCTAssertEqual(replay.revision, storage.revision)
        // This verifies NSTextInputClient API behavior, not real keyboard/input-method sessions.
    }
    @MainActor
    func testSearchRangesSelectOriginalEditorText() {
        let harness = EditorHarness()
        harness.document.storage.restore("🙂中文 %_[]\r\né e\u{301}")
        let snapshot = TextSnapshot(documentID: harness.document.id, text: harness.document.storage.string)
        for query in ["中", "中文", "🙂", "%_[]", "[]\r\né", "e\u{301}"] {
            let hits = LiteralSearch.find(query, in: snapshot, caseSensitive: true)
            XCTAssertEqual(hits.count, 1)
            guard let hit = hits.first else { continue }
            harness.editor.setSelectedRange(hit.range)
            XCTAssertEqual(harness.editor.selectedRange(), hit.range)
            XCTAssertEqual((harness.editor.string as NSString).substring(with: harness.editor.selectedRange()), query)
        }
    }

    @MainActor
    func testSlowSQLiteKeepsInputResponsiveAndAckStateHonest() async throws {
        let workspace = try ProbeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let document = DocumentSession(title: "slow-storage", workspace: workspace, simulatedDelay: 0.15)
        let start = DispatchTime.now().uptimeNanoseconds
        document.storage.replaceCharacters(in: NSRange(location: 0,length: 0), with: "第一笔")
        XCTAssertTrue(document.isSaving)
        try await Task.sleep(for: .milliseconds(20))
        document.storage.replaceCharacters(in: NSRange(location: document.storage.length,length: 0), with: "仍可输入🙂")
        let secondInputMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        XCTAssertLessThan(secondInputMs, 140, "Input should proceed before the simulated 150ms disk delay")
        XCTAssertEqual(document.persistedRevision, 0)
        XCTAssertTrue(document.isSaving)
        let deadline = Date().addingTimeInterval(4)
        while document.persistedRevision < 2 && document.probeFailure == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(document.probeFailure)
        XCTAssertEqual(document.persistedRevision, 2)
        XCTAssertFalse(document.isSaving)
        let expected = Array(document.storage.string.utf16)
        let id = document.id
        let database = workspace.database
        let recovered = try await Task.detached {
            let db = try SQLiteConnection(url: database, readOnly: true)
            let snapshot = try ProbeWriter.recover(documentID: id, from: db)
            try db.close()
            return snapshot
        }.value
        XCTAssertEqual(recovered.codeUnits, expected)
    }

    @MainActor
    func testRealControllerRetainsSelectionAndScrollForOneHundredSwitches() throws {
        let workspace = try ProbeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.directory) }
        let controller = ProbeWindowController(workspace: workspace)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        defer { controller.close() }
        for document in controller.documents {
            document.storage.onEdit = nil // State test does not write logs with an unlogged seed snapshot.
            document.storage.restore(String(repeating: "state fixture\n", count: 1000))
        }
        let editor = controller.textView
        var selections = [NSRange(location: 0,length: 0), NSRange(location: 0,length: 0)]
        var scrolls = [NSPoint.zero, NSPoint.zero]
        for turn in 0..<100 {
            let previous = controller.active
            editor.setSelectedRange(NSRange(location: 5 + turn,length: 1))
            editor.enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0,y: 20 + turn))
            selections[previous] = editor.selectedRange()
            scrolls[previous] = editor.enclosingScrollView?.contentView.bounds.origin ?? .zero
            let next = (previous + 1) % 2
            XCTAssertTrue(controller.selectDocument(next))
            XCTAssertEqual(editor.selectedRange(), selections[next])
            XCTAssertEqual(editor.enclosingScrollView?.contentView.bounds.origin.y ?? 0, scrolls[next].y, accuracy: 1)
            XCTAssertTrue((editor.textLayoutManager?.textContentManager as? NSTextContentStorage)?.textStorage === controller.documents[next].storage)
            XCTAssertTrue(editor.undoManager === controller.documents[next].undo)
        }
        editor.setMarkedText("组词", selectedRange: NSRange(location: 2,length: 0), replacementRange: NSRange(location: NSNotFound,length: 0))
        let previous = controller.active
        XCTAssertFalse(controller.selectDocument((previous + 1) % 2))
        XCTAssertEqual(controller.active, previous)
        XCTAssertTrue(editor.hasMarkedText())
        editor.unmarkText()
    }

    @MainActor
    func testControlledWebKitPreviewAndRelease() async throws {
        var host: ProbePreviewHost? = ProbePreviewHost()
        weak var releasedHost = host
        weak var releasedView = host?.webView
        var loaded = false
        host?.didLoad = { loaded = true }
        host?.load("# 标题\n\n- 列表\n\n```sql\nselect 1;\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n<script>window.probeDanger=1</script>\n\n![x](https://example.com/no-request.png)")
        let deadline = Date().addingTimeInterval(15)
        while !loaded && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(loaded)
        if loaded, let host {
            XCTAssertFalse(host.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
            let rendered = try await host.webView.evaluateJavaScript("JSON.stringify({heading:document.querySelectorAll('h1').length,table:document.querySelectorAll('table').length,images:document.images.length,scripts:document.scripts.length,danger:typeof window.probeDanger})") as? String
            let data = try XCTUnwrap(rendered?.data(using: .utf8))
            let result = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            XCTAssertEqual(result["heading"] as? Int, 1)
            XCTAssertEqual(result["table"] as? Int, 1)
            XCTAssertEqual(result["images"] as? Int, 0)
            XCTAssertEqual(result["scripts"] as? Int, 0)
            XCTAssertEqual(result["danger"] as? String, "undefined")
        }
        host = nil
        XCTAssertNil(releasedHost)
        XCTAssertNil(releasedView)
    }

    @MainActor
    func testVisibleLayoutAndEditingWorkloadsRecordTwentyReleaseSamples() throws {
        var records: [String: Any] = [:]
        for (name, units, wrap) in [("paste_1MiB", 524_288, true), ("load_10MiB", 5_242_880, true), ("single_line_1MiB", 524_288, false), ("single_line_8192_units", 8192, false), ("single_line_16384_units", 16384, false), ("single_line_chinese_4096_units", 4096, true), ("single_line_mixed_4096_units", 4096, true), ("single_line_mixed_2048_units", 2048, true), ("single_line_mixed_1024_units", 1024, true)] {
            let pattern = name.contains("mixed") ? "中e\u{301}👩‍💻🙂" : (name.contains("chinese") ? "中" : "a")
            let source = name.hasPrefix("single_line") ? String(repeating: pattern, count: units / pattern.utf16.count) : String(repeating: "中a\n",count: units / 3)
            var layoutMs: [Double] = [], inputMs: [Double] = []
            for sample in 0..<20 {
                autoreleasepool {
                    let harness = EditorHarness(wrap: wrap, engine2: true)
                    let start = DispatchTime.now().uptimeNanoseconds
                    if name == "paste_1MiB" {
                        let board = NSPasteboard.withUniqueName()
                        board.setString(source, forType: .string)
                        XCTAssertTrue(harness.editor.readSelection(from: board))
                        board.releaseGlobally()
                    } else {
                        harness.document.storage.restore(source)
                        harness.document.storage.setAttributes([.font: harness.editor.font!, .ligature: 0], range: NSRange(location: 0, length: harness.document.storage.length))
                    }
                    harness.visibleLayout()
                    layoutMs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                    let inputStart = DispatchTime.now().uptimeNanoseconds
                    harness.editor.insertText("中", replacementRange: NSRange(location: 0,length: 0))
                    harness.visibleLayout()
                    inputMs.append(Double(DispatchTime.now().uptimeNanoseconds - inputStart) / 1_000_000)
                    XCTAssertEqual(harness.document.storage.string.utf16.count, source.utf16.count + 1)
                    print("S0 workload \(name) sample \(sample): load=\(layoutMs.last!)ms edit=\(inputMs.last!)ms")
                }
            }
            records[name] = ["utf16_bytes": source.utf16.count * 2, "load_and_visible_layout_ms": stats(layoutMs), "edit_and_visible_layout_ms": stats(inputMs)]
        }
        records["measurement"] = "Synchronous main-thread text operation and visible layout, not key-to-frame latency. Release required; no full-document layout requested."
        records["engine"] = "TextKit 2 native NSString primitives; explicit monospaced font"
        records["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let output = root.appendingPathComponent(".build/probe-results/native-editor.json")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: records,options: [.prettyPrinted,.sortedKeys]).write(to: output,options: .atomic)
    }

    private func stats(_ samples: [Double]) -> [String: Any] {
        let sorted = samples.sorted()
        return ["samples_ms": samples,"median_ms": sorted[9],"p95_ms": sorted[18],"p99_ms": sorted[19]]
    }
}
