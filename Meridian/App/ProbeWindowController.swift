import AppKit

/// S0 probe only: two transient documents, one explicit TextKit 1 layout.
@MainActor
final class ProbeWindowController: NSWindowController, NSTextViewDelegate {
    private let documents = [DocumentSession(title: "未命名 1"), DocumentSession(title: "未命名 2")]
    private var active = 0
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private let editor: EditorView
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private let tabs = NSSegmentedControl(labels: ["未命名 1", "未命名 2"], trackingMode: .selectOne, target: nil, action: nil)

    init() {
        layout.addTextContainer(container)
        editor = EditorView(frame: .zero, textContainer: container)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Meridian · 编辑内核验证"
        window.minSize = NSSize(width: 720, height: 480)
        super.init(window: window)
        window.center()
        configureEditor()
        configureContent(window)
        tabs.target = self
        tabs.action = #selector(switchDocument(_:))
        tabs.selectedSegment = 0
        bindDocument()
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    private func configureEditor() {
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainerInset = NSSize(width: 20, height: 18)
        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        editor.delegate = self
        editor.setAccessibilityIdentifier("probe-editor")
        container.widthTracksTextView = true
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
    }

    private func configureContent(_ window: NSWindow) {
        let warning = NSTextField(labelWithString: "S0 验证小样：内容仅在内存中，退出会丢失。请勿输入重要文稿。")
        warning.textColor = .secondaryLabelColor
        warning.font = .systemFont(ofSize: 12)
        let stack = NSStackView(views: [warning, tabs, scroll, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        guard let content = window.contentView else { return }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        ])
        tabs.setAccessibilityIdentifier("probe-tabs")
    }

    @objc private func switchDocument(_ sender: NSSegmentedControl) {
        // IME composition is intentionally left intact rather than moved to another document.
        guard !editor.hasMarkedText() else {
            sender.selectedSegment = active
            status.stringValue = "请先完成或取消当前输入法组词，再切换文稿。"
            return
        }
        let previous = documents[active]
        previous.selection = editor.selectedRange()
        previous.scrollOrigin = scroll.contentView.bounds.origin
        editor.breakUndoCoalescing()
        active = sender.selectedSegment
        bindDocument()
    }

    private func bindDocument() {
        if let previous = layout.textStorage { previous.removeLayoutManager(layout) }
        let document = documents[active]
        document.storage.addLayoutManager(layout)
        editor.documentUndo = document.undo
        editor.setSelectedRange(document.selection)
        scroll.contentView.scroll(to: document.scrollOrigin)
        scroll.reflectScrolledClipView(scroll.contentView)
        window?.makeFirstResponder(editor)
        updateStatus()
    }

    func textDidChange(_ notification: Notification) { updateStatus() }

    private func updateStatus() {
        let document = documents[active]
        status.stringValue = "\(document.title) · 版本 \(document.storage.revision) · \(document.storage.length) UTF-16 码元 · 未持久化"
    }
}
