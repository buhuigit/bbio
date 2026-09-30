import AppKit
import MeridianCore
import MeridianProbeSupport

@MainActor
final class DocumentSession {
    let id: UUID
    let content = NSTextContentStorage()
    let storage: CapturingTextStorage
    let undo = UndoManager()
    let title: String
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
        self.storage = CapturingTextStorage(documentID: id)
        content.textStorage = storage
        self.writer = writer ?? workspace.map { ProbeWriter(database: $0.database, delay: simulatedDelay) }
        undo.levelsOfUndo = 200
        storage.onEdit = { [weak self] operation in
            MainActor.assumeIsolated { self?.capture(operation) }
        }
    }

    private func capture(_ operation: EditOperation) {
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
