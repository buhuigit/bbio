import AppKit
import XCTest
import MeridianCore
@testable import Meridian

final class CapturingTextStorageTests: XCTestCase {
    @MainActor
    func testCaptureReplayAndAttributesDoNotCreateEdits() throws {
        let storage = CapturingTextStorage(documentID: UUID())
        var replay = TextSnapshot(documentID: storage.documentID, text: "")
        var operations: [EditOperation] = []
        storage.onEdit = { operations.append($0) }
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "中文🙂\r\n")
        storage.replaceCharacters(in: NSRange(location: 2, length: 2), with: "👩‍💻")
        storage.setAttributes([.foregroundColor: NSColor.systemBlue], range: NSRange(location: 0, length: storage.length))
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(storage.revision, 2)
        for operation in operations { try replay.apply(operation) }
        XCTAssertEqual(replay.codeUnits, Array(storage.string.utf16))
        storage.restore("恢复正文", revision: 99)
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(storage.revision, 99)
    }

    @MainActor
    func testTwoDocumentsMaintainIndependentUndoForOneHundredSwitches() {
        let documents = [DocumentSession(title: "A"), DocumentSession(title: "B")]
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 600, height: 10000))
        layout.addTextContainer(container)
        let editor = EditorView(frame: .zero, textContainer: container)
        editor.isRichText = false
        editor.allowsUndo = true
        for turn in 0..<100 {
            let document = documents[turn % 2]
            if let previous = layout.textStorage { previous.removeLayoutManager(layout) }
            document.storage.addLayoutManager(layout)
            editor.documentUndo = document.undo
            let before = document.storage.string
            let other = documents[(turn + 1) % 2].storage.string
            editor.breakUndoCoalescing()
            document.undo.beginUndoGrouping()
            editor.insertText("\(turn)🙂", replacementRange: NSRange(location: document.storage.length, length: 0))
            document.undo.endUndoGrouping()
            let after = document.storage.string
            XCTAssertNotEqual(after, before)
            document.undo.undo()
            XCTAssertEqual(document.storage.string, before)
            XCTAssertEqual(documents[(turn + 1) % 2].storage.string, other)
            document.undo.redo()
            XCTAssertEqual(document.storage.string, after)
        }
    }
}
