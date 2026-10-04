import AppKit
import MeridianCore
import MeridianProbeSupport

@MainActor
final class DocumentSession {
    let id: UUID
    let content = NSTextContentStorage()
    let storage: CapturingTextStorage
    let undo = UndoManager()
    var title: String
    var binding: FileBinding?
    var tab: TabState
    var preferredNewline = "\n"
    var onCapture: ((EditOperation) -> Void)?
    var selection = NSRange(location: 0, length: 0)
    var scrollOrigin = NSPoint.zero
    private(set) var persistedRevision: Int64 = 0
    private(set) var probeFailure: SQLiteProbeError?
    var onStatusChanged: (() -> Void)?
    private let writer: ProbeWriter?

    var isSaving: Bool { persistedRevision < storage.revision && probeFailure == nil }

    init(title: String, workspace: ProbeWorkspace? = nil, simulatedDelay: TimeInterval = 0, writer: ProbeWriter? = nil) {
        let id = UUID()
        self.id = id
        self.title = title
        tab = TabState(documentID: id)
        self.storage = CapturingTextStorage(documentID: id)
        content.textStorage = storage
        self.writer = writer ?? workspace.map { ProbeWriter(database: $0.database, delay: simulatedDelay) }
        undo.levelsOfUndo = 200
        storage.onEdit = { [weak self] operation in
            MainActor.assumeIsolated { self?.capture(operation) }
        }
    }

    init(title: String, snapshot: TextSnapshot, tab: TabState, binding: FileBinding?) {
        id = snapshot.documentID; self.title = title; self.tab = tab; self.binding = binding
        storage = CapturingTextStorage(documentID: snapshot.documentID)
        content.textStorage = storage; writer = nil
        storage.restore(snapshot.text, revision: snapshot.revision)
        storage.addAttributes([.font:NSFont.monospacedSystemFont(ofSize:14,weight:.regular),.foregroundColor:NSColor.textColor],range:NSRange(location:0,length:storage.length))
        persistedRevision = snapshot.revision
        preferredNewline = TextFileCodec.preferredNewline(snapshot.codeUnits)
        selection = NSRange(location: min(tab.selectionStart, storage.length), length: min(tab.selectionLength, max(0, storage.length - min(tab.selectionStart,storage.length))))
        scrollOrigin = NSPoint(x: 0, y: tab.scrollOffset)
        undo.levelsOfUndo = 200
        storage.onEdit = { [weak self] operation in MainActor.assumeIsolated { self?.capture(operation) } }
    }

    private func capture(_ operation: EditOperation) {
        onCapture?(operation)
        guard let writer else { return }
        onStatusChanged?()
        writer.append(operation) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let revision): persistedRevision = max(persistedRevision, revision)
            case .failure(let error): probeFailure = error
            }
            onStatusChanged?()
        }
    }
}
