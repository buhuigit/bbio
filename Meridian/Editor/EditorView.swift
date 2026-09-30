import AppKit

@MainActor
final class EditorView: NSTextView {
    var documentUndo: UndoManager?
    override var undoManager: UndoManager? { documentUndo }
}
