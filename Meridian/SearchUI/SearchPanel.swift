import AppKit
import MeridianCore

@MainActor final class SearchPanel: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let bar = NSStackView()
    let resultsView = NSStackView()
    let queryField = NSSearchField()
    let replacementField = NSTextField()
    let caseButton = NSButton(checkboxWithTitle:"区分大小写",target:nil,action:nil)
    private let summary = NSTextField(labelWithString:"")
    private let replacementRow = NSStackView()
    private let inlineMore = NSButton(title:"加载当前文稿更多 / 重试",target:nil,action:nil)
    private let table = SearchResultsTable()
    private let moreButton = NSButton(title:"加载所选文稿更多结果",target:nil,action:nil)
    private let model: WorkspaceController
    private let editor: EditorView
    private(set) var allTabs = false
    var onVisibility: (() -> Void)?
    var onNavigate: ((SearchResult) -> Void)?
    private enum Row: Equatable { case document(UUID); case match(SearchResult) }
    private var rows: [Row] = []
    private var visibleTitles: [UUID:String] = [:]
    private var pendingNavigation: SearchResult?
    private var preparingReplacement = false
    private var shownActive: UUID?
    lazy var search = WorkspaceSearch { [weak model] id in
        guard let model else { throw TextError.invalidRange }; return try await model.searchSnapshot(id)
    }
    init(model: WorkspaceController, editor: EditorView) {
        self.model = model; self.editor = editor; super.init()
        queryField.placeholderString = "查找文字"; queryField.delegate = self
        queryField.setAccessibilityIdentifier("search-query"); queryField.setAccessibilityLabel("查找文字")
        queryField.widthAnchor.constraint(greaterThanOrEqualToConstant:160).isActive = true
        replacementField.placeholderString = "替换为"; replacementField.setAccessibilityLabel("替换文字")
        caseButton.target = self; caseButton.action = #selector(queryChanged)
        bar.orientation = .vertical; bar.alignment = .leading; bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top:8,left:12,bottom:8,right:12)
        let first = NSStackView(views:[queryField,caseButton,button("上一处",#selector(previous)),button("下一处",#selector(next)),button("替换…",#selector(toggleReplacement)),button("关闭",#selector(hide))])
        replacementRow.orientation = .horizontal
        [replacementField,button("替换选中",#selector(replaceOne)),button("全部替换…",#selector(replaceAll))].forEach { replacementRow.addArrangedSubview($0) }
        replacementField.widthAnchor.constraint(greaterThanOrEqualToConstant:220).isActive = true
        bar.addArrangedSubview(first); bar.addArrangedSubview(replacementRow); bar.addArrangedSubview(NSStackView(views:[summary,inlineMore]))
        inlineMore.target = self; inlineMore.action = #selector(loadMore)
        replacementRow.isHidden = true; bar.isHidden = true
        summary.font = .systemFont(ofSize:11); summary.textColor = .secondaryLabelColor
        resultsView.orientation = .vertical; resultsView.alignment = .leading; resultsView.spacing = 6
        resultsView.widthAnchor.constraint(equalToConstant:270).isActive = true
        let heading = NSTextField(labelWithString:"全部打开标签的搜索结果")
        let scroller = NSScrollView(); scroller.hasVerticalScroller = true; scroller.documentView = table
        table.headerView = nil; table.rowHeight = 44; table.usesAlternatingRowBackgroundColors = true
        let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("result")); column.width = 250; table.addTableColumn(column)
        table.dataSource = self; table.delegate = self; table.target = self; table.action = #selector(activateRow)
        table.onEnter = { [weak self] in self?.activateRow() }
        table.setAccessibilityLabel("按文稿分组的搜索结果")
        moreButton.target = self; moreButton.action = #selector(loadMore)
        [heading,scroller,moreButton].forEach { resultsView.addArrangedSubview($0) }
        scroller.widthAnchor.constraint(equalTo:resultsView.widthAnchor).isActive = true
        scroller.heightAnchor.constraint(greaterThanOrEqualToConstant:150).isActive = true
        resultsView.isHidden = true
        search.onChange = { [weak self] in self?.render() }
    }
    private func button(_ title: String,_ selector: Selector) -> NSButton { NSButton(title:title,target:self,action:selector) }
    func show(allTabs: Bool) {
        self.allTabs = allTabs; bar.isHidden = false; resultsView.isHidden = !allTabs
        if allTabs { replacementRow.isHidden = true }
        refreshScope(); onVisibility?(); queryField.window?.makeFirstResponder(queryField)
    }
    @objc func hide() {
        bar.isHidden = true; resultsView.isHidden = true
        search.update(query:"",caseSensitive:false,documents:[],active:nil)
        editor.searchRanges = []; onVisibility?(); editor.window?.makeFirstResponder(editor)
    }
    func refreshScope() {
        guard !bar.isHidden else { return }
        let docs = allTabs ? model.searchDocuments : model.searchDocuments.filter { $0.id == model.active }
        search.update(query:queryField.stringValue,caseSensitive:caseButton.state == .on,documents:docs,active:model.active)
        if visibleTitles != model.titles { visibleTitles = model.titles; render() }
        if shownActive != model.active {
            shownActive = model.active; synchronizeSelection()
        }
        updateHighlights()
    }
    func editorWillSwitchDocument() {
        pendingNavigation = nil; editor.searchRanges = []
    }
    func editorSelectionDidChange() { if !bar.isHidden { synchronizeSelection() } }
    private func synchronizeSelection() {
        if let index = rows.firstIndex(where: { row in
            guard case .match(let value) = row else { return false }
            return value.hit.documentID == model.active && value.hit.revision == model.activeSession?.storage.revision && value.hit.range == editor.selectedRange()
        }) { table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false); table.scrollRowToVisible(index) }
        else { table.deselectAll(nil) }
    }
    func controlTextDidChange(_ obj: Notification) { queryChanged() }
    @objc private func queryChanged() { refreshScope() }
    func control(_ control: NSControl,textView: NSTextView,doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            navigate(backwards:NSApp.currentEvent?.modifierFlags.contains(.shift) == true); return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { hide(); return true }
        if commandSelector == #selector(NSResponder.moveDown(_:)), allTabs, !rows.isEmpty {
            table.selectRowIndexes(IndexSet(integer:min(rows.count-1,1)),byExtendingSelection:false)
            table.window?.makeFirstResponder(table); return true
        }
        return false
    }
    private func render() {
        let selected = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        rows = []
        for doc in search.documents {
            rows.append(.document(doc.id)); rows += (search.batches[doc.id]?.results ?? []).map { .match($0) }
        }
        table.reloadData()
        if let selected, let index = rows.firstIndex(of:selected) { table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false) }
        else { table.deselectAll(nil) }
        let count = search.results.count
        if search.query.isEmpty { summary.stringValue = "输入文字开始查找 · 支持跨行字面匹配" }
        else if !search.failed.isEmpty { summary.stringValue = "部分文稿读取失败，请重试；已显示 \(count) 处" }
        else if search.isSearching { summary.stringValue = "搜索中… 已找到 \(count) 处" }
        else if search.truncated { summary.stringValue = "至少 \(count) 处，结果已截断；可按文稿加载更多（最多 20,000 处）" }
        else { summary.stringValue = count == 0 ? "未找到匹配文字" : "找到 \(count) 处" }
        moreButton.isEnabled = search.truncated || !search.failed.isEmpty
        inlineMore.isHidden = allTabs || !moreButton.isEnabled
        updateHighlights()
        if let previous = pendingNavigation {
            if previous.generation != search.generation || model.active != previous.hit.documentID { pendingNavigation = nil }
            else if let batch = search.batches[previous.hit.documentID], batch.document.revision == model.activeSession?.storage.revision {
                pendingNavigation = nil
                if let nearest = batch.results.min(by: { abs($0.hit.range.location-previous.hit.range.location) < abs($1.hit.range.location-previous.hit.range.location) }) {
                    selectValidated(nearest)
                }
            }
        }
    }
    func updateHighlights() {
        guard !bar.isHidden, let session = model.activeSession,
              let batch = search.batches[session.id], batch.document.revision == session.storage.revision else { editor.searchRanges = []; return }
        editor.searchRanges = batch.results.map { $0.hit.range }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView,viewFor tableColumn: NSTableColumn?,row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("search-row")
        let cell = tableView.makeView(withIdentifier:identifier,owner:self) as? NSTableCellView ?? NSTableCellView()
        if cell.textField == nil {
            cell.identifier = identifier
            let field = NSTextField(wrappingLabelWithString:""); field.maximumNumberOfLines = 2; field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field); cell.textField = field
            NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:6),field.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-6),field.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        }
        switch rows[row] {
        case .document(let id):
            let suffix = search.pending.contains(id) ? "更新中…" : (search.failed.contains(id) ? "读取失败" : (search.batches[id] == nil ? "尚未扫描 · 可加载" : "\(search.batches[id]?.results.count ?? 0)\(search.batches[id]?.truncated == true ? "+" : "") 处"))
            cell.textField?.stringValue = "\(model.titles[id] ?? "文稿") · \(suffix)"; cell.textField?.font = .boldSystemFont(ofSize:12)
        case .match(let result): cell.textField?.stringValue = "行 \(result.line) · \(result.snippet)"; cell.textField?.font = .systemFont(ofSize:12)
        }
        return cell
    }
    @objc private func activateRow() {
        guard rows.indices.contains(table.selectedRow), case .match(let result) = rows[table.selectedRow] else { return }
        onNavigate?(result)
    }
    @objc private func loadMore() {
        if !search.failed.isEmpty { search.retry(); return }
        var id = model.active
        if allTabs, rows.indices.contains(table.selectedRow) { switch rows[table.selectedRow] { case .document(let value): id = value; case .match(let result): id = result.hit.documentID } }
        if let id { search.loadMore(id) }
    }
    @objc func next() { navigate(backwards:false) }
    @objc func previous() { navigate(backwards:true) }
    private func navigate(backwards: Bool) {
        guard !editor.hasMarkedText() else { summary.stringValue = "请先完成或取消输入法组词"; return }
        let hits = search.results
        guard !hits.isEmpty else { if search.truncated { loadMore() }; return }
        let current = hits.firstIndex { $0.hit.documentID == model.active && $0.hit.range == editor.selectedRange() }
        if let current { onNavigate?(hits[(current + (backwards ? hits.count-1 : 1)) % hits.count]); return }
        let position = editor.selectedRange().location
        let nearby = backwards ? hits.last(where: { $0.hit.documentID == model.active && $0.hit.range.location < position }) : hits.first(where: { $0.hit.documentID == model.active && $0.hit.range.location >= position })
        if let result = nearby ?? (backwards ? hits.last : hits.first) { onNavigate?(result) }
    }
    /// Called after the controller switches the document. Never trusts a previous revision's offset.
    func selectValidated(_ result: SearchResult) {
        guard !bar.isHidden, result.generation == search.generation, !editor.hasMarkedText(),
              let session = model.activeSession, session.id == result.hit.documentID else { return }
        guard session.storage.revision == result.hit.revision else {
            pendingNavigation = result; refreshScope(); summary.stringValue = "文稿已变化，正在重新查找并定位"; return
        }
        let range = result.hit.range, text = session.storage.nativeString as NSString
        guard range.location >= 0, NSMaxRange(range) <= text.length,
              text.range(of:search.query,options:search.caseSensitive ? [.literal] : [.literal,.caseInsensitive],range:range) == range else { refreshScope(); return }
        editor.setSelectedRange(range); editor.scrollRangeToVisible(range); editor.showFindIndicator(for:range); synchronizeSelection()
    }
    @objc private func toggleReplacement() {
        if allTabs { show(allTabs:false) }
        replacementRow.isHidden.toggle()
    }
    @objc private func replaceOne() { prepareReplacement(all:false) }
    @objc private func replaceAll() { prepareReplacement(all:true) }
    private func prepareReplacement(all: Bool) {
        guard !preparingReplacement, !allTabs, !editor.hasMarkedText(), let session = model.activeSession, !search.query.isEmpty else { return }
        let snapshot = model.snapshot(session), query = search.query, sensitive = search.caseSensitive
        let replacement = replacementField.stringValue, selection = all ? nil : editor.selectedRange()
        preparingReplacement = true
        Task {
            defer { self.preparingReplacement = false }
            do {
                let plan = try await Task.detached { try ReplacementPlan.make(snapshot:snapshot,query:query,replacement:replacement,sensitive:sensitive,selectedRange:selection) }.value
                guard !self.allTabs, !self.editor.hasMarkedText(), self.model.active == plan.documentID,
                      session.storage.revision == plan.baseRevision,
                      self.search.query == query, self.search.caseSensitive == sensitive else {
                    self.summary.stringValue = "文稿或查询已变化，未替换。请重新查找。"; return
                }
                if all {
                    let alert = NSAlert(); alert.messageText = "替换当前文稿的 \(plan.count) 处匹配？"
                    alert.informativeText = "替换后约 \(plan.finalUnits * 2) 字节。可一次撤销；原文件仍需显式保存。"
                    alert.addButton(withTitle:"替换"); alert.addButton(withTitle:"取消")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                if !self.apply(plan) { self.summary.stringValue = "文稿已变化或修改受限，未替换。请重新查找。" }
            } catch { self.summary.stringValue = "未替换：无有效选中匹配，或超过正文、单段、单次 100,000 处上限。" }
        }
    }
    @discardableResult func apply(_ plan: ReplacementPlan) -> Bool {
        guard !editor.hasMarkedText(), editor.isEditable, let session = model.activeSession,
              session.id == plan.documentID, session.storage.revision == plan.baseRevision,
              model.canEdit(session,range:plan.range,replacement:plan.replacement) else { return false }
        session.undo.beginUndoGrouping(); editor.breakUndoCoalescing()
        editor.insertText(plan.replacement,replacementRange:plan.range)
        editor.breakUndoCoalescing(); session.undo.setActionName("替换 \(plan.count) 处"); session.undo.endUndoGrouping()
        editor.window?.makeFirstResponder(editor); refreshScope(); return true
    }
}

@MainActor private final class SearchResultsTable: NSTableView {
    var onEnter: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onEnter?() } else { super.keyDown(with:event) }
    }
}
