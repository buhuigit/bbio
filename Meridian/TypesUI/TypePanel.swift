import AppKit
import WebKit
import MeridianCore

/// Owns at most one preview, and never owns a second editable text storage.
@MainActor final class TypePanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let bar = NSStackView()
    let surface = NSStackView()
    let split = NSStackView()
    let preview = NSView()
    let typePicker = NSPopUpButton()
    let enabled = NSButton(checkboxWithTitle:"类型功能",target:nil,action:nil)
    let mode = NSSegmentedControl(labels:["源码","预览","并排"],trackingMode:.selectOne,target:nil,action:nil)
    let detailButton = NSButton(checkboxWithTitle:"大纲 / 诊断",target:nil,action:nil)
    let delimiter = NSPopUpButton()
    let header = NSButton(checkboxWithTitle:"首行标题",target:nil,action:nil)
    let dialect = NSPopUpButton()
    let formatButton = NSButton(title:"格式化",target:nil,action:nil)
    let compactButton = NSButton(title:"压缩",target:nil,action:nil)
    let notice = NSTextField(wrappingLabelWithString:"")
    let details = NSTableView()
    let detailScroll = NSScrollView()
    let table = NSTableView()
    let tree = NSOutlineView()
    private let previewScroll = NSScrollView()
    private let sourceScroll: NSScrollView
    private let editor: EditorView
    private let model: WorkspaceController
    private let analyzer = LanguageAnalyzer()
    private var pending: Task<Void,Never>?
    private var worker: Task<AnalysisResult,Error>?
    private var formatTask: Task<Void,Never>?
    private var key = ""
    private var displayedOptions: LanguageOptions?
    private var bound: UUID?
    private var snapshot: TextSnapshot?
    private(set) var renderingValidationCount = 0
    private(set) var result: AnalysisResult?
    private(set) var webHost: ProbePreviewHost?
    private var source: NSString = ""
    private var detailRows: [OutlineEntry] = []
    private var treeRoots: [TreeItem] = []
    private var currentLanguage: LanguageID = .text
    var onSettings: (() -> Void)?
    var onLayout: (() -> Void)?
    var hasPreview: Bool { !preview.isHidden }
    var activeLanguage: LanguageID { currentLanguage }
    private final class TreeItem {
        let node: Int
        let more: Bool
        weak var parent: TreeItem?
        var children: [TreeItem] = []
        var loaded = 0
        init(_ node: Int, more: Bool = false, parent: TreeItem? = nil) { self.node = node; self.more = more; self.parent = parent }
    }
    init(model: WorkspaceController, editor: EditorView, scroll: NSScrollView) {
        self.model = model; self.editor = editor; sourceScroll = scroll
        super.init()
        typePicker.addItems(withTitles:["自动识别"]+LanguageID.allCases.map(\.label))
        delimiter.addItems(withTitles:["分隔符：逗号","分隔符：Tab","分隔符：分号"]);
        delimiter.toolTip = "只改变表格解析方式，不改写源码中的分隔符。"
        header.toolTip = "只在表格预览中将首行用作列标题，源码保持原样。"; dialect.addItems(withTitles:["ANSI","MySQL","PostgreSQL"])
        for control in [typePicker,enabled,delimiter,header,dialect] as [NSControl] { control.target = self; control.action = #selector(settingsChanged(_:)) }
        mode.selectedSegment = 0; mode.target = self; mode.action = #selector(viewChanged(_:))
        detailButton.target = self; detailButton.action = #selector(viewChanged(_:))
        formatButton.target = self; formatButton.action = #selector(formatJSON(_:)); compactButton.target = self; compactButton.action = #selector(formatJSON(_:))
        bar.orientation = .horizontal; bar.spacing = 8; bar.distribution = .fill; bar.edgeInsets = .init(top:4,left:12,bottom:4,right:12)
        for view in [typePicker,enabled,mode,formatButton,compactButton,delimiter,header,dialect,detailButton] as [NSView] { bar.addArrangedSubview(view) }
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow,for:.horizontal); bar.addArrangedSubview(spacer)
        typePicker.setAccessibilityLabel("文本类型"); mode.setAccessibilityLabel("文稿视图"); delimiter.setAccessibilityLabel("CSV 分隔符"); dialect.setAccessibilityLabel("SQL 方言")
        surface.orientation = .vertical; surface.alignment = .leading; surface.spacing = 0
        split.orientation = .horizontal; split.distribution = .fillEqually; split.spacing = 1; split.setContentHuggingPriority(.defaultLow,for:.vertical)
        split.addArrangedSubview(scroll); split.addArrangedSubview(preview); preview.isHidden = true
        for v in [split,notice,detailScroll] { surface.addArrangedSubview(v); v.widthAnchor.constraint(equalTo:surface.widthAnchor).isActive = true }
        notice.font = .systemFont(ofSize:11); notice.textColor = .secondaryLabelColor; notice.isHidden = true
        detailScroll.heightAnchor.constraint(equalToConstant:130).isActive = true; detailScroll.hasVerticalScroller = true; detailScroll.documentView = details; detailScroll.isHidden = true
        let dc = NSTableColumn(identifier:.init("detail")); dc.title = "大纲 / 诊断"; dc.width = 550; details.addTableColumn(dc); details.headerView = nil
        details.delegate = self; details.dataSource = self; details.target = self; details.action = #selector(detailClicked(_:)); details.setAccessibilityLabel("文稿大纲和诊断")
        previewScroll.hasVerticalScroller = true; previewScroll.hasHorizontalScroller = true
        table.delegate = self; table.dataSource = self; table.target = self; table.action = #selector(cellClicked(_:)); table.setAccessibilityLabel("CSV 只读表格")
        let tc = NSTableColumn(identifier:.init("json")); tc.title = "JSON 只读树"; tc.width = 420; tree.addTableColumn(tc); tree.outlineTableColumn = tc
        tree.delegate = self; tree.dataSource = self; tree.target = self; tree.action = #selector(treeClicked(_:)); tree.setAccessibilityLabel("JSON 只读树")
        editor.textLayoutManager?.renderingAttributesValidator = { [weak self] layout, fragment in
            MainActor.assumeIsolated { self?.decorate(layout,range:fragment.rangeInElement) }
        }
    }
    func refresh(force: Bool = false) {
        guard let session = model.activeSession else { reset(); bar.isHidden = true; return }
        bar.isHidden = false
        let options = session.tab.languageOptions
        let language = model.presentation.typesEnabled ? LanguageRegistry.resolve(filename:session.binding?.url.lastPathComponent,options:options) : .text
        enabled.isEnabled = model.presentation.typesEnabled
        typePicker.isEnabled = model.presentation.typesEnabled
        let changedDocument = bound != session.id
        if changedDocument { mode.selectedSegment = 0; releasePreview(); bound = session.id }
        if language != .markdown, webHost != nil { releasePreview() }
        currentLanguage = language; session.tab.language = language.rawValue
        // Save acknowledgements can refresh the window while a popup is tracking.
        // Only synchronize controls when model options actually changed.
        if changedDocument || displayedOptions != options {
            typePicker.selectItem(at:options.override.flatMap { LanguageID.allCases.firstIndex(of:$0) }.map { $0+1 } ?? 0)
            enabled.state = options.enabled ? .on : .off
            delimiter.selectItem(at:[UInt16(44),9,59].firstIndex(of:options.delimiter) ?? 0); header.state = options.header ? .on : .off
            dialect.selectItem(at:SQLDialect.allCases.firstIndex(of:options.dialect) ?? 0)
            displayedOptions = options
        }
        let caps = LanguageRegistry.descriptor(language).capabilities
        mode.isHidden = !caps.contains(.preview); formatButton.isHidden = !caps.contains(.format); compactButton.isHidden = formatButton.isHidden
        delimiter.isHidden = language != .csv; header.isHidden = delimiter.isHidden; dialect.isHidden = language != .sql
        if !caps.contains(.preview) { mode.selectedSegment = 0 }
        if mode.selectedSegment == 0 { releasePreview() }
        preview.isHidden = mode.selectedSegment == 0
        sourceScroll.isHidden = mode.selectedSegment == 1
        detailScroll.isHidden = detailButton.state != .on
        onLayout?()
        let newKey = "\(session.id):\(session.storage.revision):\(language):\(options):\(mode.selectedSegment):\(detailButton.state.rawValue)"
        guard force || newKey != key else { return }; key = newKey
        pending?.cancel(); worker?.cancel(); formatTask?.cancel()
        result = nil; snapshot = nil; source = ""; detailRows = []; details.reloadData(); treeRoots = []; tree.reloadData(); table.reloadData()
        clearRendering(); formatButton.isEnabled = false; compactButton.isEnabled = false
        notice.stringValue = language == .text ? (options.enabled && model.presentation.typesEnabled ? "" : "类型模块已关闭，按普通文本编辑。") : "正在分析…"; notice.isHidden = notice.stringValue.isEmpty
        if let host = webHost { host.webView.loadHTMLString("",baseURL:nil) }
        guard language != .text else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(300))
            guard !Task.isCancelled, let self, self.key == newKey, self.model.active == session.id else { return }
            if self.editor.hasMarkedText() { self.key = ""; self.refresh(); return }
            let snapshot = self.model.snapshot(session)
            let request = AnalysisRequest(options:options,preview:self.mode.selectedSegment != 0,outline:self.detailButton.state == .on)
            let analyzer = self.analyzer
            let work = Task.detached(priority:.utility) { try await analyzer.analyze(snapshot,language:language,request:request) }
            self.worker = work
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, self.key == newKey, self.model.active == snapshot.documentID, session.storage.revision == snapshot.revision else { return }
                self.snapshot = snapshot; self.source = snapshot.foundationText; self.result = result; self.present(result)
            } catch {
                guard !Task.isCancelled, self.key == newKey else { return }
                self.notice.stringValue = "分析已停止或超过资源限制，正文仍可编辑、搜索和保存。"; self.notice.isHidden = false
                self.mode.selectedSegment = 0; self.releasePreview(); self.preview.isHidden = true; self.sourceScroll.isHidden = false; self.onLayout?()
            }
        }
    }
    func stop() { key = ""; pending?.cancel(); worker?.cancel(); formatTask?.cancel(); releasePreview() }
    private func reset() { stop(); key = ""; bound = nil; displayedOptions = nil; result = nil; snapshot = nil; source = ""; treeRoots = []; detailRows = []; details.reloadData(); tree.reloadData(); table.reloadData(); clearRendering(); preview.isHidden = true; notice.isHidden = true; detailScroll.isHidden = true }
    @objc private func settingsChanged(_ sender: Any?) {
        guard !editor.hasMarkedText(), let session = model.activeSession else { displayedOptions = nil; refresh(); return }
        var options = session.tab.languageOptions
        options.override = typePicker.indexOfSelectedItem == 0 ? nil : LanguageID.allCases[typePicker.indexOfSelectedItem-1]
        options.enabled = enabled.state == .on; options.delimiter = [UInt16(44),9,59][delimiter.indexOfSelectedItem]
        options.header = header.state == .on; options.dialect = SQLDialect.allCases[dialect.indexOfSelectedItem]
        session.tab.languageOptions = options; onSettings?(); refresh(force:true)
    }
    @objc private func viewChanged(_ sender: Any?) {
        if editor.hasMarkedText() { mode.selectedSegment = 0 }
        refresh(force:true)
    }
    func choose(_ language: LanguageID?) { typePicker.selectItem(at:language.flatMap { LanguageID.allCases.firstIndex(of:$0) }.map { $0+1 } ?? 0); settingsChanged(typePicker) }
    func showPreview(_ index: Int) { mode.selectedSegment = index; viewChanged(mode) }
    @objc private func formatJSON(_ sender: NSButton) {
        guard let session = model.activeSession, currentLanguage == .json, !editor.hasMarkedText(), editor.isEditable else { return }
        let snapshot = model.snapshot(session), compact = sender === compactButton, analyzer = analyzer
        formatTask?.cancel()
        formatTask = Task { [weak self] in
            do {
                let plan = try await analyzer.format(snapshot,compact:compact)
                guard !Task.isCancelled, let self else { return }
                if !self.apply(plan) { self.notice.stringValue = "正文或类型已变化，请重新格式化。"; self.notice.isHidden = false }
            } catch {
                guard !Task.isCancelled, self?.model.active == snapshot.documentID else { return }
                self?.notice.stringValue = "无法格式化：语法错误、解析限制或结果超过正文/段长上限。原文已保留。"; self?.notice.isHidden = false }
        }
    }
    @discardableResult func apply(_ plan: EditPlan) -> Bool {
        guard currentLanguage == .json, !editor.hasMarkedText(), editor.isEditable, let session = model.activeSession,
              session.id == plan.documentID, session.storage.revision == plan.baseRevision, model.canEdit(session,range:plan.range,replacement:plan.replacement) else { return false }
        session.undo.beginUndoGrouping(); editor.breakUndoCoalescing()
        editor.insertText(plan.replacement,replacementRange:plan.range)
        editor.breakUndoCoalescing(); session.undo.setActionName(plan.title); session.undo.endUndoGrouping()
        editor.window?.makeFirstResponder(editor); refresh(force:true); return true
    }
    private func present(_ value: AnalysisResult) {
        notice.stringValue = value.notice ?? (value.diagnostics.isEmpty ? "" : "\(value.diagnostics.count) 条诊断 · 展开“大纲 / 诊断”可定位")
        if currentLanguage == .csv {
            notice.stringValue += " · 分隔符和首行标题仅影响表格预览，源码不变"
            if !value.diagnostics.isEmpty { notice.stringValue += " · \(value.diagnostics.count) 条诊断" }
        }
        notice.isHidden = notice.stringValue.isEmpty
        detailRows = value.diagnostics.map { .init(($0.warning ? "提示：" : "错误：")+$0.message,$0.range) } + value.outline
        details.reloadData()
        formatButton.isEnabled = currentLanguage == .json && value.notice?.contains("精简模式") != true && !value.diagnostics.contains { !$0.warning }
        compactButton.isEnabled = formatButton.isEnabled
        clearRendering()
        guard mode.selectedSegment != 0 else { return }
        if let html = value.html {
            if webHost == nil { webHost = ProbePreviewHost(); webHost?.webView.setAccessibilityIdentifier("markdown-preview") }
            attach(webHost!.webView); webHost!.webView.loadHTMLString(html,baseURL:nil)
        } else if let json = value.json, json.valid, !json.nodes.isEmpty {
            let root = TreeItem(0); treeRoots = [root]; loadChildren(root)
            previewScroll.documentView = tree; attach(previewScroll); tree.reloadData(); tree.expandItem(root)
        } else if let csv = value.csv {
            for column in table.tableColumns { table.removeTableColumn(column) }
            for i in 0..<csv.columnCount {
                let column = NSTableColumn(identifier:.init(String(i))); column.width = 150
                column.title = model.activeSession?.tab.languageOptions.header == true && csv.rows.first?.indices.contains(i) == true ? String(csv.rows[0][i].value(in:source).prefix(80)) : "列 \(i+1)"
                table.addTableColumn(column)
            }
            previewScroll.documentView = table; attach(previewScroll); table.reloadData()
        } else {
            releasePreview(); mode.selectedSegment = 0; preview.isHidden = true; sourceScroll.isHidden = false; onLayout?()
        }
    }
    private func attach(_ view: NSView) {
        if view.superview === preview { return }
        preview.subviews.forEach { $0.removeFromSuperview() }; view.translatesAutoresizingMaskIntoConstraints = false; preview.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo:preview.leadingAnchor),view.trailingAnchor.constraint(equalTo:preview.trailingAnchor),view.topAnchor.constraint(equalTo:preview.topAnchor),view.bottomAnchor.constraint(equalTo:preview.bottomAnchor)])
    }
    private func releasePreview() {
        webHost?.webView.stopLoading(); webHost?.webView.navigationDelegate = nil; webHost?.webView.removeFromSuperview(); webHost = nil
        preview.subviews.forEach { $0.removeFromSuperview() }; previewScroll.documentView = nil; treeRoots = []
    }
    private func navigate(_ range: NSRange) {
        guard !editor.hasMarkedText(), let result, let session = model.activeSession, result.documentID == session.id, result.revision == session.storage.revision, NSMaxRange(range) <= session.storage.length else { return }
        if mode.selectedSegment == 1 { mode.selectedSegment = 2; sourceScroll.isHidden = false; onLayout?() }
        editor.setSelectedRange(range); editor.scrollRangeToVisible(range); editor.window?.makeFirstResponder(editor)
    }
    @objc private func detailClicked(_ sender: Any?) { if detailRows.indices.contains(details.selectedRow) { navigate(detailRows[details.selectedRow].range) } }
    @objc private func cellClicked(_ sender: Any?) {
        let row = table.clickedRow + (model.activeSession?.tab.languageOptions.header == true ? 1 : 0), col = table.clickedColumn
        locateCSV(row:row,column:col)
    }
    func locateCSV(row: Int, column: Int) {
        guard let csv = result?.csv else { return }
        if csv.rows.indices.contains(row), csv.rows[row].indices.contains(column) { navigate(csv.rows[row][column].range) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === details { return detailRows.count }
        return max(0,(result?.csv?.rows.count ?? 0)-(model.activeSession?.tab.languageOptions.header == true ? 1 : 0))
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let value: String
        if tableView === details { guard detailRows.indices.contains(row) else { return nil }; value = detailRows[row].title }
        else {
            guard let csv = result?.csv, let col = tableColumn.flatMap({ Int($0.identifier.rawValue) }) else { return nil }
            let row = row + (model.activeSession?.tab.languageOptions.header == true ? 1 : 0)
            value = csv.rows.indices.contains(row) && csv.rows[row].indices.contains(col) ? csv.rows[row][col].value(in:source) : ""
        }
        return label(value,in:tableView)
    }
    private func label(_ value: String, in table: NSTableView) -> NSTextField {
        let id = NSUserInterfaceItemIdentifier("value")
        let field = table.makeView(withIdentifier:id,owner:self) as? NSTextField ?? NSTextField(labelWithString:"")
        field.identifier = id; field.stringValue = value; field.lineBreakMode = .byTruncatingTail; field.isSelectable = false; return field
    }
    private func loadChildren(_ item: TreeItem) {
        guard let json = result?.json, json.nodes.indices.contains(item.node) else { return }
        let ids = json.nodes[item.node].children
        item.children.removeAll { $0.more }; let end = min(ids.count,item.loaded+200)
        for index in item.loaded..<end { item.children.append(TreeItem(ids[index],parent:item)) }; item.loaded = end
        if end < ids.count { item.children.append(TreeItem(item.node,more:true,parent:item)) }
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? TreeItem else { return treeRoots.count }
        if item.children.isEmpty && !item.more { loadChildren(item) }; return item.children.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? TreeItem)?.children[index] ?? treeRoots[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? TreeItem, !item.more, let json = result?.json, json.nodes.indices.contains(item.node) else { return false }
        return !json.nodes[item.node].children.isEmpty
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? TreeItem, let json = result?.json, json.nodes.indices.contains(item.node) else { return nil }
        if item.more { return label("加载后续 200 项…",in:tree) }
        let node = json.nodes[item.node]
        func excerpt(_ range: NSRange) -> String { source.substring(with:NSRange(location:range.location,length:min(100,range.length))).replacingOccurrences(of:"\n",with:" ") }
        let key = node.keyRange.map { excerpt($0)+": " } ?? ""
        return label(key+(node.children.isEmpty ? excerpt(node.range) : "\(node.kind) · \(node.children.count) 项"),in:tree)
    }
    @objc private func treeClicked(_ sender: Any?) {
        guard let item = tree.item(atRow:tree.selectedRow) as? TreeItem else { return }
        if item.more, let parent = item.parent { loadChildren(parent); tree.reloadItem(parent,reloadChildren:true) }
        else if let json = result?.json { navigate(json.nodes[item.node].range) }
    }
    private func clearRendering() {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return }
        layout.invalidateRenderingAttributes(for:content.documentRange)
        renderViewport()
        editor.needsDisplay = true
    }
    func renderViewport() {
        guard let layout = editor.textLayoutManager, let viewport = layout.textViewportLayoutController.viewportRange else { return }
        guard let content = layout.textContentManager else { return }
        let document = content.documentRange
        let length = content.offset(from:document.location,to:document.endLocation)
        let start = max(0,min(length,content.offset(from:document.location,to:viewport.location)))
        let end = max(start,min(length,content.offset(from:document.location,to:viewport.endLocation)))
        guard start < end, let a = content.location(document.location,offsetBy:start), let b = content.location(document.location,offsetBy:end), let range = NSTextRange(location:a,end:b) else { return }
        decorate(layout,range:range)
    }
    private func decorate(_ layout: NSTextLayoutManager, range visible: NSTextRange) {
        guard let content = layout.textContentManager else { return }
        renderingValidationCount += 1
        layout.setRenderingAttributes([.foregroundColor:NSColor.textColor],for:visible)
        guard let result, let session = model.activeSession, result.documentID == session.id, result.revision == session.storage.revision else { return }
        let start = content.offset(from:content.documentRange.location,to:visible.location)
        let end = content.offset(from:content.documentRange.location,to:visible.endLocation)
        func range(_ value: NSRange) -> NSTextRange? {
            let lo = max(start,value.location), hi = min(end,NSMaxRange(value))
            guard lo < hi, let a = content.location(content.documentRange.location,offsetBy:lo), let b = content.location(a,offsetBy:hi-lo) else { return nil }
            return NSTextRange(location:a,end:b)
        }
        var low = 0, high = result.tokens.count
        while low < high { let mid = (low+high)/2; if NSMaxRange(result.tokens[mid].range) <= start { low = mid+1 } else { high = mid } }
        for token in result.tokens.dropFirst(low) {
            if token.range.location >= end { break }
            guard let range = range(token.range) else { continue }
            let color: NSColor
            switch token.style { case .keyword: color = .systemPurple; case .string: color = .systemRed; case .number: color = .systemBlue; case .comment: color = .secondaryLabelColor; case .heading: color = .systemIndigo; case .punctuation: color = .systemTeal }
            layout.addRenderingAttribute(.foregroundColor,value:color,for:range)
        }
        for diagnostic in result.diagnostics { if let range = range(diagnostic.range) { layout.addRenderingAttribute(.underlineStyle,value:NSUnderlineStyle.single.rawValue,for:range); layout.addRenderingAttribute(.underlineColor,value:diagnostic.warning ? NSColor.systemOrange : .systemRed,for:range) } }
    }
}
