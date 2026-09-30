import AppKit
import MeridianCore

/// AppKit adapter: all callers must use the main thread.
final class CapturingTextStorage: NSTextStorage {
    private let backing = NSMutableAttributedString(string: "")
    let documentID: UUID
    private(set) var revision: Int64 = 0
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

    override var string: String { backing.string }

    override func attributes(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        backing.attributes(at: location, effectiveRange: range)
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        precondition(Thread.isMainThread)
        let inserted = Array(str.utf16)
        let before = backing.attributedSubstring(from: range).string
        let changed = Array(before.utf16) != inserted
        if changed && !isRestoring { precondition(revision < Int64.max) }
        backing.replaceCharacters(in: range, with: str)
        if changed && !isRestoring {
            revision += 1
            onEdit?(EditOperation(documentID: documentID, revision: revision,
                                  range: range, replacement: inserted))
        }
        edited(.editedCharacters, range: range, changeInLength: inserted.count - range.length)
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        precondition(Thread.isMainThread)
        backing.setAttributes(attrs, range: range)
        edited(.editedAttributes, range: range, changeInLength: 0)
    }

    func restore(_ text: String, revision: Int64 = 0) {
        precondition(Thread.isMainThread)
        precondition(revision >= 0)
        isRestoring = true
        replaceCharacters(in: NSRange(location: 0, length: backing.length), with: text)
        self.revision = revision
        isRestoring = false
    }
}
