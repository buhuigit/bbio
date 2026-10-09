import AppKit

@MainActor
final class EditorView: NSTextView {
    var searchRanges: [NSRange] = [] { didSet { needsDisplay = true } }
    // Independent background overlay: syntax/diagnostic attributes and character storage are untouched.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in:rect)
        guard let layout = textLayoutManager, let manager = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let origin = manager.documentRange.location
        let start = manager.offset(from:origin,to:viewport.location)
        let end = manager.offset(from:origin,to:viewport.endLocation)
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        rect.intersection(visibleRect).clip()
        NSColor.findHighlightColor.withAlphaComponent(0.35).setFill()
        for hit in searchRanges where hit.location < end && NSMaxRange(hit) > start {
            guard let a = manager.location(origin,offsetBy:max(start,hit.location)),
                  let b = manager.location(origin,offsetBy:min(end,NSMaxRange(hit))),
                  let range = NSTextRange(location:a,end:b) else { continue }
            layout.enumerateTextSegments(in:range,type:.standard,options:[.rangeNotRequired]) { _, frame, _, _ in
                frame.offsetBy(dx:self.textContainerOrigin.x,dy:self.textContainerOrigin.y).intersection(rect).fill()
                return true
            }
        }
    }
    var documentUndo: UndoManager?
    var enforcesProbeLimits = true
    var acceptsEdit: ((NSRange, String) -> Bool)?
    var preferredNewline = "\n"
    var indentWidth = 4
    var onDropFiles: (([URL]) -> Void)?
    var onRejectedEdit: ((String) -> Void)?
    static let maximumDocumentUnits = 10_485_760 // 20 MiB UTF-16
    static let maximumParagraphUnits = 4096 // S0 mixed Unicode p95 <50ms; >1024 enters the reduced profile.
    override var undoManager: UndoManager? { documentUndo }

    // Keep responder-chain menu actions on the same per-document manager that
    // NSTextView uses to register edits. The window's fallback manager is separate.
    @objc func undo(_ sender: Any?) {
        guard isEditable, !hasMarkedText(), documentUndo?.canUndo == true else { return }
        breakUndoCoalescing(); documentUndo?.undo()
    }
    @objc func redo(_ sender: Any?) {
        guard isEditable, !hasMarkedText(), documentUndo?.canRedo == true else { return }
        breakUndoCoalescing(); documentUndo?.redo()
    }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) { return isEditable && !hasMarkedText() && documentUndo?.canUndo == true }
        if menuItem.action == #selector(redo(_:)) { return isEditable && !hasMarkedText() && documentUndo?.canRedo == true }
        return super.validateMenuItem(menuItem)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard permitsReplacement(in:affectedCharRange,replacement:replacementString) else { return false }
        return super.shouldChangeText(in:affectedCharRange,replacementString:replacementString)
    }
    private func permitsReplacement(in affectedCharRange: NSRange, replacement replacementString: String?) -> Bool {
        if let replacementString, acceptsEdit?(affectedCharRange, replacementString) == false { return false }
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
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    override func insertNewline(_ sender: Any?) { insertText(preferredNewline, replacementRange: selectedRange()) }
    override func insertTab(_ sender: Any?) {
        let range = selectedRange()
        if range.length == 0 { insertText(String(repeating:" ",count:indentWidth), replacementRange: range) } else { indent(remove: false) }
    }
    override func insertBacktab(_ sender: Any?) { indent(remove: true) }
    func indent(remove: Bool) {
        guard !hasMarkedText(), let text = textStorage?.string as NSString? else { return }
        let chosen = selectedRange(), range = text.lineRange(for: chosen)
        let fragment = text.substring(with: range) as NSString
        var edits: [(NSRange, String)] = [], position = 0
        while position < fragment.length {
            let line = fragment.lineRange(for: NSRange(location: position, length: 0))
            var length = 0
            if remove {
                if fragment.character(at: position) == 9 { length = 1 }
                else { while length < indentWidth && position + length < fragment.length && fragment.character(at: position + length) == 32 { length += 1 } }
            }
            edits.append((NSRange(location: position, length: length), remove ? "" : String(repeating:" ",count:indentWidth)))
            position = NSMaxRange(line)
        }
        // One atomic replacement and undo group; a later rejected line cannot
        // leave a partially applied indentation operation.
        let planned = NSMutableString(string: fragment as String)
        for (r,s) in edits.reversed() { planned.replaceCharacters(in: r, with: s) }
        guard permitsReplacement(in: range, replacement: planned as String) else { return }
        documentUndo?.beginUndoGrouping()
        insertText(planned as String, replacementRange: range)
        documentUndo?.endUndoGrouping()
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return .copy }
        return super.draggingEntered(sender)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty, let onDropFiles {
            onDropFiles(urls); return true
        }
        return super.performDragOperation(sender)
    }

}
