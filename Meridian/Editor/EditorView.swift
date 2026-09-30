import AppKit

@MainActor
final class EditorView: NSTextView {
    var documentUndo: UndoManager?
    var enforcesProbeLimits = true
    var onRejectedEdit: ((String) -> Void)?
    static let maximumDocumentUnits = 10_485_760 // 20 MiB UTF-16
    static let maximumParagraphUnits = 4096 // S0 mixed Unicode p95 <50ms; >1024 enters the reduced profile.
    override var undoManager: UndoManager? { documentUndo }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        guard enforcesProbeLimits, let replacementString,
              let storage = textStorage as? CapturingTextStorage else { return true }
        let failure = storage.replacementViolation(in: affectedCharRange, with: replacementString,
                                                   maximumDocumentUnits: UInt(Self.maximumDocumentUnits),
                                                   maximumParagraphUnits: UInt(Self.maximumParagraphUnits))
        guard failure != 0 else { return true }
        let reason = failure == 2 ? "正文超过首版 20 MiB 上限，未执行此操作。"
            : "单段超过首版可编辑长度，未执行此操作。请先分段或在其他编辑器处理。"
        onRejectedEdit?(reason)
        return false
    }
}
