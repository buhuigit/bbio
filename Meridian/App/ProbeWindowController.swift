import AppKit
import MeridianCore
import MeridianProbeSupport

/// S0 probe only: two transient documents, one explicit TextKit 2 layout.
@MainActor
final class ProbeWindowController: NSWindowController, NSTextViewDelegate {
    let documents: [DocumentSession]
    private(set) var active = 0
    private let layout = NSTextLayoutManager()
    private let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private let editor: EditorView
    private let scroll = NSScrollView()
    private let status = NSTextField(labelWithString: "")
    private let tabs = NSSegmentedControl(labels: ["未命名 1", "未命名 2"], trackingMode: .selectOne, target: nil, action: nil)
    private let query = NSSearchField()
    private let editorRow = NSStackView()
    private let search = SearchProbeCoordinator()
    private var preview: ProbePreviewHost?
    var textView: EditorView { editor }

    init(workspace: ProbeWorkspace) {
        let writer = ProbeWriter(database: workspace.database)
        documents = [DocumentSession(title: "未命名 1", writer: writer), DocumentSession(title: "未命名 2", writer: writer)]
        documents[0].content.addTextLayoutManager(layout)
        layout.textContainer = container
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
        for document in documents { document.onStatusChanged = { [weak self] in self?.updateStatus() } }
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
        editor.onRejectedEdit = { [weak self] reason in self?.status.stringValue = reason }
        editor.setAccessibilityIdentifier("probe-editor")
        container.widthTracksTextView = true
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
    }

    private func configureContent(_ window: NSWindow) {
        let warning = NSTextField(labelWithString: "S0 验证小样：仅写入隔离实验库，尚无正式恢复和保存保证。请勿输入重要文稿。")
        warning.textColor = .secondaryLabelColor
        warning.font = .systemFont(ofSize: 12)
        query.placeholderString = "字面查找（Enter 定位）"
        query.setAccessibilityIdentifier("probe-search")
        query.target = self
        query.action = #selector(findFromQuery(_:))
        let previewButton = NSButton(title: "Markdown 预览小样", target: self, action: #selector(togglePreview(_:)))
        let tools = NSStackView(views: [tabs, query, previewButton])
        tools.orientation = .horizontal
        editorRow.orientation = .horizontal
        editorRow.addArrangedSubview(scroll)
        let stack = NSStackView(views: [warning, tools, editorRow, status])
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
            tools.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            editorRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            editorRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        ])
        tabs.setAccessibilityIdentifier("probe-tabs")
    }

    @objc private func switchDocument(_ sender: NSSegmentedControl) {
        _ = selectDocument(sender.selectedSegment)
    }

    @discardableResult
    func selectDocument(_ index: Int) -> Bool {
        guard documents.indices.contains(index) else { return false }
        // IME composition is intentionally left intact rather than moved to another document.
        guard !editor.hasMarkedText() else {
            tabs.selectedSegment = active
            status.stringValue = "请先完成或取消当前输入法组词，再切换文稿。"
            return false
        }
        let previous = documents[active]
        previous.selection = editor.selectedRange()
        previous.scrollOrigin = scroll.contentView.bounds.origin
        editor.breakUndoCoalescing()
        active = index
        tabs.selectedSegment = index
        bindDocument()
        return true
    }

    private func bindDocument() {
        let document = documents[active]
        if layout.textContentManager !== document.content { layout.replace(document.content) }
        editor.documentUndo = document.undo
        editor.setSelectedRange(document.selection)
        scroll.contentView.scroll(to: document.scrollOrigin)
        scroll.reflectScrolledClipView(scroll.contentView)
        window?.makeFirstResponder(editor)
        updateStatus()
        refreshPreview()
    }

    func textDidChange(_ notification: Notification) {
        updateStatus()
        if !editor.hasMarkedText() {
            search.invalidate()
            refreshPreview()
        }
    }

    @objc private func findFromQuery(_ sender: NSSearchField) { runSearch(jump: true) }

    private func runSearch(jump: Bool) {
        let value = query.stringValue
        let snapshots = documents.map { TextSnapshot(documentID: $0.id, revision: $0.storage.revision, text: $0.storage.string) }
        let task = search.request(value, snapshots: snapshots)
        Task { [weak self] in
            guard let self, let result = await task.value, search.accepts(result) else { return }
            status.stringValue = "\(result.hits.count) 个匹配 · 搜索使用最新内存正文"
            guard jump, !editor.hasMarkedText(), let hit = result.hits.first,
                  let index = documents.firstIndex(where: { $0.id == hit.documentID }) else { return }
            let document = documents[index]
            let current = TextSnapshot(documentID: document.id, revision: document.storage.revision, text: document.storage.string)
            guard let range = SearchProbeCoordinator.validRange(hit, in: current, query: value), selectDocument(index) else { return }
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
        }
    }

    @objc private func togglePreview(_ sender: NSButton) {
        if let preview {
            editorRow.removeArrangedSubview(preview.webView)
            preview.webView.removeFromSuperview()
            self.preview = nil
        } else {
            let host = ProbePreviewHost()
            preview = host
            editorRow.addArrangedSubview(host.webView)
            host.webView.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
            refreshPreview()
        }
    }

    private func refreshPreview() {
        guard let preview else { return }
        let storage = documents[active].storage
        preview.load(storage.length <= 524_288 ? storage.string : "预览超过 1 MiB 范围，已暂停。正文仍可编辑和查找。")
    }

    private func updateStatus() {
        let document = documents[active]
        let persistence = document.probeFailure.map { "验证写入失败（\($0.code)）" }
            ?? (document.isSaving ? "验证写入中" : "实验库提交版本 \(document.persistedRevision)")
        status.stringValue = "\(document.title) · 版本 \(document.storage.revision) · \(document.storage.length) UTF-16 码元 · \(persistence)"
    }
}
