import AppKit
import MeridianCore

/// Only asks TextKit 2 for fragments intersecting the viewport; never obtains
/// glyph ranges or forces a full-document layout for line numbers.
@MainActor final class LineNumberRuler: NSRulerView {
    weak var editor: EditorView?
    var lineStarts = [0]
    var visibleAnchor = 0
    init(scroll: NSScrollView, editor: EditorView) {
        self.editor = editor
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = editor; ruleThickness = 54; clipsToBounds = true
    }
    required init(coder: NSCoder) { fatalError() }
    func scrollState() -> (anchor: Int, offset: Double) {
        guard let editor, let layout = editor.textLayoutManager, let manager = layout.textContentManager,
              let range = layout.textViewportLayoutController.viewportRange,
              let fragment = layout.textLayoutFragment(for: range.location) else { return (0,0) }
        let anchor = manager.offset(from:manager.documentRange.location,to:fragment.rangeInElement.location)
        let y = fragment.layoutFragmentFrame.minY + editor.textContainerInset.height
        return (max(0,anchor), Double((scrollView?.contentView.bounds.minY ?? 0) - y))
    }
    func restore(anchor: Int, offset: Double) {
        guard let editor, let layout = editor.textLayoutManager, let manager = layout.textContentManager,
              let location = manager.location(manager.documentRange.location,offsetBy:min(max(0,anchor),editor.textStorage?.length ?? 0)),
              let range = NSTextRange(location:location,end:location) else { return }
        layout.ensureLayout(for:range)
        if let fragment = layout.textLayoutFragment(for:location) {
            let point = NSPoint(x:0,y:max(0,fragment.layoutFragmentFrame.minY + editor.textContainerInset.height + offset))
            scrollView?.contentView.scroll(to:point)
            if let scrollView { scrollView.reflectScrolledClipView(scrollView.contentView) }
        }
    }
    override func drawHashMarksAndLabels(in rect: NSRect) {
        // Newer AppKit permits drawing outside view bounds by default. A ruler
        // must never paint over the editor, navigation or neighboring panels.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        bounds.clip()
        NSColor.windowBackgroundColor.setFill(); bounds.intersection(rect).fill()
        guard let editor, let layout = editor.textLayoutManager,
              let manager = layout.textContentManager, let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let start = manager.offset(from: manager.documentRange.location, to: viewport.location)
        visibleAnchor = max(0, start)
        layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let offset = manager.offset(from: manager.documentRange.location, to: fragment.rangeInElement.location)
            if offset > manager.offset(from: manager.documentRange.location, to: viewport.endLocation) { return false }
            var low = 0, high = self.lineStarts.count
            while low < high { let middle = low + (high-low)/2; if self.lineStarts[middle] <= offset { low=middle+1 } else { high=middle } }
            let number = max(1,low)
            // A soft wrapped fragment continuing one logical paragraph gets no new number.
            guard number - 1 < self.lineStarts.count, self.lineStarts[number - 1] == offset else { return true }
            let point = self.convert(NSPoint(x: 0, y: fragment.layoutFragmentFrame.minY + editor.textContainerInset.height), from: editor)
            let value = "\(number)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
            let width = value.size(withAttributes: attrs).width
            value.draw(at: NSPoint(x: self.ruleThickness - width - 10, y: point.y + 2), withAttributes: attrs)
            return true
        }
    }
}
