import AppKit

@MainActor
final class DocumentSession {
    let id: UUID
    let storage: CapturingTextStorage
    let undo = UndoManager()
    let title: String
    var selection = NSRange(location: 0, length: 0)
    var scrollOrigin = NSPoint.zero

    init(title: String) {
        let id = UUID()
        self.id = id
        self.title = title
        self.storage = CapturingTextStorage(documentID: id)
        undo.levelsOfUndo = 200
    }
}
