import AppKit
import MeridianCore

/// AppKit adapter: all callers must use the main thread.
final class CapturingTextStorage: MeridianTextStorageBase {
    let documentID: UUID
    private(set) var revision: Int64 = 0
    var canApply: ((NSRange, String) -> Bool)?
    var onEdit: ((EditOperation) -> Void)?
    private var isRestoring = false

    init(documentID: UUID) {
        self.documentID = documentID
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("Use init(documentID:)") }

    // Documents are constructed with explicit identities; AppKit paste converts text
    // through NSTextView rather than creating a second storage from a pasteboard.
    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        return nil
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        precondition(Thread.isMainThread)
        guard range.location >= 0, range.length >= 0, range.location <= length, range.length <= length - range.location else { return }
        if !isRestoring, canApply?(range, str) == false { return }
        let inserted = Array(str.utf16)
        let before = (nativeString as NSString).substring(with: range)
        let changed = Array(before.utf16) != inserted
        if changed && !isRestoring { precondition(revision < Int64.max) }
        replaceBackingCharacters(in: range, with: str)
        if changed && !isRestoring {
            revision += 1
            onEdit?(EditOperation(documentID: documentID, revision: revision,
                                  range: range, replacement: inserted))
        }
        edited(.editedCharacters, range: range, changeInLength: inserted.count - range.length)
    }

    func restore(_ text: String, revision: Int64 = 0) {
        precondition(Thread.isMainThread)
        precondition(revision >= 0)
        isRestoring = true
        replaceCharacters(in: NSRange(location: 0, length: length), with: text)
        self.revision = revision
        isRestoring = false
    }
}
