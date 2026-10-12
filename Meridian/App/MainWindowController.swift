import AppKit
import MeridianCore

@MainActor final class MainWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSToolbarDelegate {
    let model = WorkspaceController()
    private let layout = NSTextLayoutManager()
    private let textContainer = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private let emptyContent = NSTextContentStorage()
    let editor: EditorView
    let scroll = NSScrollView()
    lazy var typePanel = TypePanel(model:model,editor:editor,scroll:scroll)
    lazy var searchPanel = SearchPanel(model:model,editor:editor)
    private var ruler: LineNumberRuler!
    private let tabStrip = NavigationStackView()
    private let tabScroller = NSScrollView()
    private var tabContentWidth: CGFloat = 0
    private let sidebarStack = NavigationStackView()
    private let sidebar = NSScrollView()
    private let inspector = NSStackView()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let body = NSStackView()
    private let status = NSTextField(labelWithString: "正在打开本机工作区…")
    private let retryButton = NSButton(title: "重试保存", target: nil, action: nil)
    private let exportButton = NSButton(title: "导出副本", target: nil, action: nil)
    private let wrapButton = NSButton(checkboxWithTitle: "自动折行", target: nil, action: nil)
    private let placeholder = NSTextField(labelWithString: "没有打开的文稿 · ⌘N 新建，⌘O 打开文件")
    private var boundID: UUID?
    private var workspacePanel: WorkspacePanel?
    private var styledFontSize: [UUID: Double] = [:]
    private var bindingView = false
    var onRecoveryCreated: ((WorkspacePaths) -> Void)?
    private var operationBusy = false
    private var message: String?
    private var statisticsTask: Task<Void,Never>?
    private var statistics = ""
    private var lineStarts = [0]
    private var lastBuiltTabs: [String] = []
    private var navigationActive: UUID?
    private var navigationButtons: [UUID: (tab: NSButton, side: NSButton)] = [:]
    private var presenter: BoundFilePresenter?
    var ready: Bool { model.opened }

    init() {
        emptyContent.textStorage = CapturingTextStorage(documentID: UUID())
        emptyContent.addTextLayoutManager(layout); layout.textContainer = textContainer
        editor = EditorView(frame: .zero, textContainer: textContainer)
        let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 1240,height: 800), styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
        window.title = "Meridian"; window.minSize = NSSize(width: 720,height: 480)
        super.init(window: window)
        window.delegate = self; window.center()
        configureEditor(); configureContent()
        let toolbar = NSToolbar(identifier: "workspace-toolbar"); toolbar.delegate = self; toolbar.displayMode = .iconAndLabel; window.toolbar = toolbar
        model.onChange = { [weak self] in self?.refresh() }
        model.onSearchChange = { [weak self] in self?.searchPanel.refreshScope() }
        typePanel.onSettings = { [weak self] in self?.captureViewState(); self?.refreshStatus() }
        typePanel.onLayout = { [weak self] in
            guard let self else { return }
            self.inspector.isHidden = self.typePanel.hasPreview || !self.model.presentation.inspector || (self.window?.frame.width ?? 1240) < 1000
        }
        searchPanel.onVisibility = { [weak self] in self?.refresh() }
        searchPanel.onNavigate = { [weak self] result in
            guard let self, !self.editor.hasMarkedText(), self.model.order.contains(result.hit.documentID), result.generation == self.searchPanel.search.generation else { return }
            self.captureViewState(); self.editor.breakUndoCoalescing()
            self.perform {
                try await self.model.select(result.hit.documentID)
                self.searchPanel.selectValidated(result)
            }
        }
        model.onError = { [weak self] value in self?.message = value; self?.refreshStatus() }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsBoundsChangedNotifications = true
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleeping(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(waking(_:)), name: NSWorkspace.didWakeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    func start(paths: WorkspacePaths) async {
        do {
            try await model.start(paths: paths)
            let p = model.presentation
            window?.setContentSize(NSSize(width: min(2400,max(720,p.width)),height: min(1600,max(480,p.height))))
            applyTheme(p.theme); refresh()
        } catch {
            editor.isEditable = false
            message = "无法打开工作区：\((error as? StoreFailure)?.description ?? "路径或数据库不可用")。原文件已保留。可选择有效备份恢复到新的工作区。"
            refreshStatus()
            let alert = NSAlert(); alert.messageText = "工作区无法打开"; alert.informativeText = message!; alert.addButton(withTitle: "保留原库"); alert.addButton(withTitle: "从备份恢复…")
            if alert.runModal() == .alertSecondButtonReturn { recoverBackup() }
        }
    }
    private func configureEditor() {
        editor.isRichText = false; editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false; editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false; editor.isAutomaticDataDetectionEnabled = false
        editor.maxSize = NSSize(width:CGFloat(TextLimits.maximumParagraphCodeUnits)*18+48,height:CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.font = .monospacedSystemFont(ofSize: 14,weight: .regular)
        editor.textContainerInset = NSSize(width: 20,height: 18); editor.delegate = self
        editor.setAccessibilityIdentifier("workspace-editor"); editor.setAccessibilityLabel("文稿正文")
        editor.onRejectedEdit = { [weak self] value in self?.message = value; self?.refreshStatus() }
        editor.acceptsEdit = { [weak self] range, value in guard let self, let session = self.model.activeSession else { return false }; return self.model.canEdit(session,range: range,replacement: value) }
        editor.onDropFiles = { [weak self] urls in self?.openURLs(urls) }
        editor.registerForDraggedTypes([.fileURL])
        scroll.contentView = NavigationClipView(); scroll.wantsLayer = true; scroll.contentView.wantsLayer = true
        scroll.hasVerticalScroller = true; scroll.documentView = editor; scroll.drawsBackground = true
        ruler = LineNumberRuler(scroll: scroll,editor: editor); scroll.verticalRulerView = ruler; scroll.hasVerticalRuler = true; scroll.rulersVisible = true
        textContainer.widthTracksTextView = true
    }
    private func configureContent() {
        tabStrip.orientation = .horizontal; tabStrip.distribution = .fill; tabStrip.alignment = .centerY; tabStrip.spacing = 6; tabStrip.translatesAutoresizingMaskIntoConstraints = true
        tabScroller.contentView = NavigationClipView(); tabScroller.documentView = tabStrip; tabScroller.hasHorizontalScroller = true; tabScroller.drawsBackground = false

        tabScroller.heightAnchor.constraint(equalToConstant: 47).isActive = true
        sidebarStack.orientation = .vertical; sidebarStack.alignment = .leading; sidebarStack.spacing = 6; sidebarStack.edgeInsets = NSEdgeInsets(top: 14,left: 12,bottom: 14,right: 12)
        // The scroll document is sized explicitly from its content. An autoresizing
        // height constraint would pin the previous height while rows are rebuilt.
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.identifier = NSUserInterfaceItemIdentifier("workspace-sidebar")
        sidebar.contentView = NavigationClipView(); sidebar.documentView = sidebarStack; sidebar.hasVerticalScroller = true; sidebar.drawsBackground = false
        sidebar.widthAnchor.constraint(equalToConstant: 230).isActive = true

        inspector.orientation = .vertical; inspector.alignment = .leading; inspector.spacing = 14
        inspector.edgeInsets = NSEdgeInsets(top: 18,left: 16,bottom: 18,right: 16)
        inspector.widthAnchor.constraint(equalToConstant: 250).isActive = true
        inspector.addArrangedSubview(NSTextField(labelWithString: "文稿信息")); inspector.addArrangedSubview(details)
        details.widthAnchor.constraint(equalToConstant: 214).isActive = true
        wrapButton.target = self; wrapButton.action = #selector(toggleWrap(_:)); inspector.addArrangedSubview(wrapButton)
        let undoNote = NSTextField(wrappingLabelWithString: "撤销最多保留 200 组，仅在本次打开期间有效。多次大修改可能占用较多内存。")
        undoNote.font = .systemFont(ofSize: 11); undoNote.textColor = .secondaryLabelColor; undoNote.widthAnchor.constraint(equalToConstant: 214).isActive = true
        inspector.addArrangedSubview(undoNote)
        inspector.addArrangedSubview(NSButton(title: "清除当前撤销历史",target: self,action: #selector(clearUndo(_:))))
        inspector.addArrangedSubview(NSButton(title: "显示磁盘副本",target: self,action: #selector(viewDiskCopy(_:))))
        body.orientation = .horizontal; body.distribution = .fill; body.spacing = 1; body.addArrangedSubview(sidebar); body.addArrangedSubview(searchPanel.resultsView); body.addArrangedSubview(typePanel.surface); body.addArrangedSubview(inspector)
        placeholder.alignment = .center; placeholder.textColor = .secondaryLabelColor
        retryButton.target = self; retryButton.action = #selector(retry(_:)); exportButton.target = self; exportButton.action = #selector(exportCopy(_:))
        status.font = .systemFont(ofSize: 11); status.lineBreakMode = .byTruncatingMiddle
        status.setAccessibilityIdentifier("workspace-save-status"); status.setAccessibilityLabel("保存状态")
        let footer = NSStackView(views: [status,retryButton,exportButton]); footer.spacing = 12
        let root = NSStackView(views: [tabScroller,typePanel.bar,searchPanel.bar,placeholder,body,footer]); root.orientation = .vertical; root.alignment = .leading; root.spacing = 0
        root.edgeInsets = NSEdgeInsets(top: 0,left: 0,bottom: 8,right: 0); root.translatesAutoresizingMaskIntoConstraints = false
        root.wantsLayer = true
        window?.contentView?.addSubview(root)
        if let content = window?.contentView { NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),root.trailingAnchor.constraint(equalTo: content.trailingAnchor),root.topAnchor.constraint(equalTo: content.topAnchor),root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            typePanel.bar.widthAnchor.constraint(equalTo:root.widthAnchor),
            searchPanel.bar.widthAnchor.constraint(equalTo: root.widthAnchor),tabScroller.widthAnchor.constraint(equalTo: root.widthAnchor),body.widthAnchor.constraint(equalTo: root.widthAnchor),footer.widthAnchor.constraint(equalTo: root.widthAnchor,constant: -24),
            placeholder.widthAnchor.constraint(equalTo: root.widthAnchor),body.heightAnchor.constraint(greaterThanOrEqualToConstant: 250)]) }
        typePanel.surface.widthAnchor.constraint(greaterThanOrEqualToConstant:300).isActive = true
        typePanel.surface.heightAnchor.constraint(equalTo:body.heightAnchor).isActive = true
        typePanel.surface.setContentHuggingPriority(.defaultLow,for:.horizontal)
        scroll.setContentHuggingPriority(.defaultLow,for: .horizontal)
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [NSToolbarItem.Identifier("new"),NSToolbarItem.Identifier("open"),NSToolbarItem.Identifier("save"),.flexibleSpace,NSToolbarItem.Identifier("all-tabs"),NSToolbarItem.Identifier("sidebar"),NSToolbarItem.Identifier("inspector"),NSToolbarItem.Identifier("theme")] }
    func toolbar(_ toolbar: NSToolbar,itemForItemIdentifier identifier: NSToolbarItem.Identifier,willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        let configurations: [String:(String,String,Selector)] = ["new":("新建","plus",#selector(newDocument(_:))),"open":("打开","folder",#selector(openDocument(_:))),"save":("保存文件","square.and.arrow.down",#selector(saveDocument(_:))),"all-tabs":("全部标签","list.bullet",#selector(allTabs(_:))),"sidebar":("侧栏","sidebar.left",#selector(toggleSidebar(_:))),"inspector":("检查器","sidebar.right",#selector(toggleInspector(_:))),"theme":("主题","circle.lefthalf.filled",#selector(themeMenu(_:)))]
        if let c = configurations[identifier.rawValue] { item.label = c.0; item.image = NSImage(systemSymbolName: c.1,accessibilityDescription: c.0); item.target = self; item.action = c.2 }
        return item
    }
    private func perform(_ operation: @escaping () async throws -> Void) {
        guard !operationBusy, !model.editingPaused else { return }
        operationBusy = true
        Task { defer { self.operationBusy = false; self.refresh(); self.checkDiskChanges() }
            do { try await operation() }
            catch let failure as TextFileFailure { self.fileError(failure) }
            catch { self.message = "操作未完成，文稿仍保留。\((error as? StoreFailure)?.description ?? "请检查权限或空间后重试。")"; self.refreshStatus() }
        }
    }
    private func captureViewState() {
        guard !bindingView, let session = model.activeSession,boundID == session.id else { return }
        let state = ruler.scrollState()
        model.updateState(session,selection: editor.selectedRange(),scroll: NSPoint(x:0,y:state.offset),anchor: state.anchor)
    }
    private func endComposition() { editor.inputContext?.discardMarkedText(); editor.unmarkText(); editor.breakUndoCoalescing() }
    private func switchTo(_ id: UUID) {
        // A push-on/off tab toggles before delivering its action. Keep the visual
        // state tied to the active document while loading, or if switching is denied.
        navigationButtons[id]?.tab.state = model.active == id ? .on : .off
        guard !editor.hasMarkedText() else { message = "请完成或取消输入法组词后再切换文稿。"; refreshStatus(); return }
        captureViewState(); editor.breakUndoCoalescing()
        perform { try await self.model.select(id) }
    }
    private func refresh() {
        let keys = model.order.map { "\($0):\(model.titles[$0] ?? "")" } + model.metadata.values.filter(\.closed).sorted { $0.id.uuidString < $1.id.uuidString }.map { "closed:\($0.id):\($0.title)" }
        if keys != lastBuiltTabs { lastBuiltTabs = keys; rebuildNavigation() }
        else if navigationActive != model.active { updateNavigationSelection() }
        let session = model.activeSession
        if boundID != session?.id {
            bindingView = true
            defer { bindingView = false }
            boundID = session?.id
            if let session { styledFontSize.removeValue(forKey:session.id) }
            searchPanel.editorWillSwitchDocument()
            statistics = ""; lineStarts = [0]; ruler.lineStarts = [0]
            if let session {
                layout.replace(session.content); editor.documentUndo = session.undo; editor.preferredNewline = session.preferredNewline
                editor.setSelectedRange(session.selection)
                editor.typingAttributes = [.font:NSFont.monospacedSystemFont(ofSize:model.presentation.fontSize,weight:.regular),.foregroundColor:NSColor.textColor]
                applyWrapping(session)
                ruler.restore(anchor:session.tab.scrollAnchor,offset:session.tab.scrollOffset)
                presenter = session.binding.map { BoundFilePresenter(url: $0.url,onChange: { [weak self] in self?.checkDiskChanges() }) }
                scheduleStatistics(); window?.makeFirstResponder(editor)
            } else { layout.replace(emptyContent); editor.documentUndo = nil; statistics = ""; presenter = nil }
        }
        styledFontSize = styledFontSize.filter { model.sessions[$0.key] != nil }
        editor.indentWidth = model.presentation.indentWidth
        if let session, styledFontSize[session.id] != model.presentation.fontSize, !editor.hasMarkedText() {
            let font = NSFont.monospacedSystemFont(ofSize:model.presentation.fontSize,weight:.regular)
            session.storage.addAttribute(.font,value:font,range:NSRange(location:0,length:session.storage.length))
            editor.font = font; editor.typingAttributes[.font] = font
            styledFontSize[session.id] = model.presentation.fontSize
        }
        if presenter?.presentedItemURL != session?.binding?.url {
            presenter = session?.binding.map { BoundFilePresenter(url: $0.url,onChange: { [weak self] in self?.checkDiskChanges() }) }
        }
        editor.isEditable = session != nil && !model.editingPaused && !model.recoveryOnly
        placeholder.isHidden = session != nil; scroll.isHidden = session == nil
        sidebar.isHidden = (!searchPanel.bar.isHidden && searchPanel.allTabs) || !model.presentation.sidebar || (window?.frame.width ?? 1240) < 820
        inspector.isHidden = !model.presentation.inspector || (window?.frame.width ?? 1240) < 1000
        searchPanel.refreshScope()
        typePanel.refresh()
        sizeNavigationDocuments()
        wrapButton.state = session?.tab.wrapEnabled == false ? .off : .on
        window?.title = session.map { "\($0.title) — Meridian" } ?? "Meridian"
        refreshStatus()
    }
    private func rebuildNavigation() {
        navigationButtons.removeAll()
        tabContentWidth = 0
        var tabs: [NSView] = []
        var rows: [NSView] = [NSTextField(labelWithString: "打开的文稿")]
        for id in model.order {
            let button = NSButton(title: model.titles[id] ?? "未命名",target: self,action: #selector(selectTab(_:))); button.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
            let selected = model.active == id
            button.setButtonType(.pushOnPushOff); button.bezelStyle = .rounded
            button.imagePosition = .imageLeading
            // Reserve the selected title/indicator width for every tab, so selection
            // never squeezes its children or shifts the following tabs.
            styleTab(button, selected: true)
            let close = NSButton(title: "×",target: self,action: #selector(closeTabButton(_:))); close.identifier = button.identifier; close.bezelStyle = .inline; close.setAccessibilityLabel("关闭 \(button.title)")
            let width = button.fittingSize.width + close.fittingSize.width + 4
            styleTab(button, selected: selected)
            let group = NSStackView(views:[button,close]); group.distribution = .fill; group.spacing = 4
            // Give each tab its content width. Only the trailing spacer absorbs spare width.
            group.widthAnchor.constraint(equalToConstant:width).isActive = true
            tabContentWidth += width + tabStrip.spacing
            tabs.append(group)
            let side = NSButton(title: button.title,target: self,action: #selector(selectTab(_:))); side.identifier = button.identifier; side.bezelStyle = .inline; side.font = .systemFont(ofSize:13,weight:selected ? .semibold : .regular); side.image = button.image; side.imagePosition = .imageLeading; rows.append(side)
            navigationButtons[id] = (button, side)
        }
        let spacer = NSView(); spacer.widthAnchor.constraint(greaterThanOrEqualToConstant:0).isActive = true
        spacer.setContentHuggingPriority(.defaultLow,for:.horizontal); tabs.append(spacer)
        rows.append(NSTextField(labelWithString: "最近关闭（保留草稿）"))
        for item in model.metadata.values.filter({ !model.order.contains($0.id) }).sorted(by: { ($0.closedAt ?? 0) > ($1.closedAt ?? 0) }).prefix(20) {
            let button = NSButton(title: model.titles[item.id] ?? item.title,target: self,action: #selector(reopenTab(_:))); button.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString); button.bezelStyle = .inline; rows.append(button)
        }
        rows.append(NSButton(title: "全部保留草稿…",target: self,action: #selector(retainedMenu(_:))))
        // Install each list once, rather than regenerating stack constraints for
        // every intermediate row when restoring a large tab set.
        tabStrip.setViews(tabs, in: .leading)
        sidebarStack.setViews(rows, in: .top)
        navigationActive = model.active
    }
    private func styleTab(_ button: NSButton, selected: Bool) {
        button.state = selected ? .on : .off
        button.bezelColor = selected ? .controlAccentColor : nil
        button.font = .systemFont(ofSize:13,weight:selected ? .semibold : .regular)
        button.image = selected ? NSImage(systemSymbolName:"circle.fill",accessibilityDescription:"当前标签") : nil
        button.setAccessibilityLabel("\(selected ? "当前标签" : "切换到") \(button.title)")
        button.setAccessibilityValue(selected ? "已选中" : "未选中")
    }
    private func updateNavigationSelection() {
        // Selection changes retain the existing rows, their order and scroll origin.
        for id in Set([navigationActive, model.active].compactMap { $0 }) {
            guard let controls = navigationButtons[id] else { continue }
            let selected = model.active == id
            styleTab(controls.tab, selected: selected)
            controls.side.font = controls.tab.font; controls.side.image = controls.tab.image
        }
        navigationActive = model.active
    }
    private func sizeNavigationDocuments() {
        tabStrip.setFrameSize(NSSize(width:max(tabScroller.contentSize.width,tabContentWidth),height:32))
        sidebarStack.setFrameSize(NSSize(width:sidebar.contentSize.width,height:max(1,sidebarStack.fittingSize.height)))
        tabStrip.layoutSubtreeIfNeeded(); sidebarStack.layoutSubtreeIfNeeded()
    }
    private func refreshStatus() {
        retryButton.isHidden = model.saves.scheduler.failure == nil
        exportButton.isHidden = model.activeSession == nil
        guard let session = model.activeSession else { status.stringValue = message ?? (model.opened ? "空工作区 · 已关闭的草稿仍保留" : "正在打开工作区…"); details.stringValue = "纯文本工作区"; return }
        let local = model.saves.scheduler.status(session.id)
        let saved = model.recoveryOnly ? "恢复模式 · 只读" : (local?.isSaved == true ? "已保存在本机" : "本机保存中")
        let file = session.binding.map { session.storage.revision == $0.writtenRevision ? "原文件已写回" : "原文件尚未写回" } ?? "未绑定原文件"
        let position = editor.selectedRange().location
        var low = 0, high = lineStarts.count
        while low < high { let mid = low + (high-low)/2; if lineStarts[mid] <= position { low = mid+1 } else { high = mid } }
        let line = max(1,low)
        let source = session.storage.nativeString as NSString
        // The deferred statistics index can lag a paste or continuous input.
        // Native lineRange bounds the column read to the current logical line.
        let start = source.lineRange(for:NSRange(location:min(position,source.length),length:0)).location
        let count = min(max(0,position-start),max(0,source.length-start))
        let column = source.substring(with: NSRange(location: min(start,source.length),length: count)).count + 1
        let backlog = model.saves.scheduler.isBacklogged(at: ProcessInfo.processInfo.systemUptime) ? " · 保存积压，可重试/导出" : ""
        status.stringValue = message ?? "行 \(line)，列 \(column) · \(typePanel.activeLanguage.label) · \(session.binding?.encoding.label ?? "UTF-8") · \(saved) · \(file)\(backlog)"
        details.stringValue = "\(session.title)\n\n\(typePanel.activeLanguage.label)\n\(statistics)\n\(session.binding?.encoding.label ?? "UTF-8") · \(session.binding?.newline ?? "LF")\n\n\(session.binding?.url.path ?? "本机草稿")\n\n\(saved)\n\(file)"
    }
    private func scheduleStatistics() {
        statisticsTask?.cancel()
        guard let session = model.activeSession else { return }
        let id = session.id, revision = session.storage.revision
        statisticsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.model.active == id, session.storage.revision == revision, !self.editor.hasMarkedText() else { return }
            let snapshot = self.model.snapshot(session)
            let task = Task.detached { () -> (Int,[Int]) in (snapshot.text.count,LogicalLineIndex(snapshot.codeUnits).starts) }
            let value = await task.value
            guard !Task.isCancelled, self.model.active == id, session.storage.revision == revision else { return }
            self.statistics = "\(value.0) 字符 · \(value.1.count) 行"; self.lineStarts = value.1; self.ruler.lineStarts = value.1; self.ruler.needsDisplay = true; self.refreshStatus()
        }
    }
    func textDidChange(_ notification: Notification) { typePanel.refresh(); message = nil; scheduleStatistics(); captureViewState(); refreshStatus() }
    func textViewDidChangeSelection(_ notification: Notification) { captureViewState(); if !bindingView { searchPanel.editorSelectionDidChange() }; refreshStatus() }
    @objc private func scrolled(_ note: Notification) { guard !bindingView else { return }; captureViewState(); typePanel.renderViewport(); ruler.needsDisplay = true }
    func windowDidResize(_ notification: Notification) { if let size = window?.contentView?.bounds.size { model.presentation.width = size.width; model.presentation.height = size.height }; captureViewState(); refresh() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { typePanel.stop(); endComposition(); captureViewState(); model.saves.flush(); return true }
    func windowDidBecomeKey(_ notification: Notification) { typePanel.refresh(); checkDiskChanges() }
    @objc func sleeping(_ notification: Notification) { endComposition(); captureViewState(); model.saves.flush() }
    @objc func waking(_ notification: Notification) { model.saves.flush(); checkDiskChanges() }
    func pauseForTermination() { endComposition(); captureViewState(); model.editingPaused = true; refresh() }
    func resumeAfterTerminationCancellation() { model.resumeAfterCancelledQuit(); refresh() }
    @objc func findCurrent(_ sender: Any?) { searchPanel.show(allTabs:false) }
    @objc func findAllTabs(_ sender: Any?) { searchPanel.show(allTabs:true) }
    @objc func findNext(_ sender: Any?) { searchPanel.next() }
    @objc func findPrevious(_ sender: Any?) { searchPanel.previous() }
    @objc func newDocument(_ sender: Any?) { endComposition(); captureViewState(); perform { try await self.model.newDocument() } }
    @objc func openDocument(_ sender: Any?) { let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = false; if panel.runModal() == .OK { openURLs(panel.urls) } }
    func openURLs(_ urls: [URL]) {
        endComposition(); captureViewState()
        perform { for url in urls {
            do { let read = try await self.model.files.read(url); try await self.model.imported(read,title: url.lastPathComponent) }
            catch TextFileFailure.encodingRequired {
                let alert = NSAlert(); alert.messageText = "请选择文件编码"; alert.informativeText = "文件不能严格按 UTF-8 解码。请选择已确认的编码；未知编码可取消，不会修改文件。"
                let choices = NSPopUpButton(frame: NSRect(x: 0,y: 0,width: 230,height: 28)); choices.addItems(withTitles: FileEncoding.allCases.map(\.label)); alert.accessoryView = choices; alert.addButton(withTitle: "按所选编码打开"); alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn { let read = try await self.model.files.read(url,encoding: FileEncoding.allCases[choices.indexOfSelectedItem]); try await self.model.imported(read,title: url.lastPathComponent) }
            }
        } }
    }
    @objc func saveDocument(_ sender: Any?) {
        guard let session = model.activeSession else { return }
        endComposition()
        if let binding = session.binding { perform { try await self.model.saveFile(session,to: binding.url,encoding: binding.encoding,bom: binding.hasBOM,saveAs: false) } }
        else { saveAs(sender) }
    }
    @objc func saveAs(_ sender: Any?) {
        guard let session = model.activeSession else { return }; endComposition()
        let panel = NSSavePanel(); panel.nameFieldStringValue = session.binding?.url.lastPathComponent ?? "\(session.title).txt"
        let choices = NSPopUpButton(frame: NSRect(x: 0,y: 0,width: 240,height: 28)); choices.addItems(withTitles: FileEncoding.allCases.map(\.label)); panel.accessoryView = choices
        if panel.runModal() == .OK, let url = panel.url { perform { try await self.model.saveFile(session,to: url,encoding: FileEncoding.allCases[choices.indexOfSelectedItem],bom: false,saveAs: true) } }
    }
    @objc func exportCopy(_ sender: Any?) {
        guard let session = model.activeSession else { return }; endComposition()
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(session.title)-副本.txt"
        if panel.runModal() == .OK, let url = panel.url {
            let snapshot = model.snapshot(session)
            Task { do { _ = try await self.model.files.save(snapshot,to: url,expected: nil,replacingAllowed: true); self.message = "副本已导出；本机待保存状态仍保留。" } catch { self.message = "副本导出失败，请检查目标权限或编码。" }; self.refreshStatus() }
        }
    }
    @objc func selectTab(_ sender: NSButton) {
        if let id = sender.identifier.flatMap({ UUID(uuidString:$0.rawValue) }) {
            // The selected tab cannot toggle itself off; model state owns selection.
            sender.state = model.active == id ? .on : .off
            if model.active != id { switchTo(id) }
        }
    }
    @objc func closeTabButton(_ sender: NSButton) { if let id = sender.identifier.flatMap({ UUID(uuidString:$0.rawValue) }) { close(id) } }
    @objc func closeDocument(_ sender: Any?) { if let id = model.active { close(id) } }
    private func close(_ id: UUID) { endComposition(); captureViewState(); perform { try await self.model.close(id) } }
    @objc func reopenTab(_ sender: NSButton) { if let id = sender.identifier.flatMap({ UUID(uuidString:$0.rawValue) }) { perform { try await self.model.reopen(id) } } }
    @objc func renameDocument(_ sender: Any?) {
        guard let id = model.active else { return }
        let alert = NSAlert(); alert.messageText = "重命名文稿"; let text = NSTextField(frame: NSRect(x: 0,y: 0,width: 260,height: 26)); text.stringValue = model.titles[id] ?? ""; alert.accessoryView = text; alert.addButton(withTitle: "保存名称"); alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { perform { try await self.model.rename(id,title: text.stringValue) } }
    }
    @objc func moveTabLeft(_ sender: Any?) { if let id = model.active { model.move(id,by: -1) } }
    @objc func moveTabRight(_ sender: Any?) { if let id = model.active { model.move(id,by: 1) } }
    @objc func previousTab(_ sender: Any?) { if let id=model.active,let i=model.order.firstIndex(of:id),i>0 { switchTo(model.order[i-1]) } }
    @objc func nextTab(_ sender: Any?) { if let id=model.active,let i=model.order.firstIndex(of:id),i+1<model.order.count { switchTo(model.order[i+1]) } }
    @objc func retry(_ sender: Any?) { message = nil; model.saves.retry(); model.saves.flush(); refreshStatus() }
    @objc func toggleWrap(_ sender: Any?) { if let session = model.activeSession { session.tab.wrapEnabled.toggle(); applyWrapping(session); captureViewState() } }
    private func applyWrapping(_ session: DocumentSession) {
        let wrap = session.tab.wrapEnabled
        textContainer.widthTracksTextView = wrap; editor.isHorizontallyResizable = false; scroll.hasHorizontalScroller = !wrap
        editor.autoresizingMask = wrap ? [.width] : []
        if !wrap { let width = max(scroll.contentSize.width,CGFloat(TextLimits.maximumParagraphCodeUnits) * 18 + 48); textContainer.size.width = width; editor.setFrameSize(NSSize(width: width,height: max(editor.frame.height,scroll.contentSize.height))) }
        else { textContainer.size.width = scroll.contentSize.width; editor.setFrameSize(NSSize(width: scroll.contentSize.width,height: editor.frame.height)) }
        editor.needsDisplay = true; ruler.needsDisplay = true
    }
    @objc func toggleSidebar(_ sender: Any?) { model.presentation.sidebar.toggle(); refresh(); captureViewState() }
    @objc func toggleInspector(_ sender: Any?) { model.presentation.inspector.toggle(); refresh(); captureViewState() }
    @objc func themeMenu(_ sender: Any?) { let menu = NSMenu(); for (label,value) in [("跟随系统","system"),("浅色","light"),("深色","dark")] { let item=NSMenuItem(title:label,action:#selector(selectTheme(_:)),keyEquivalent:""); item.target=self; item.representedObject=value; menu.addItem(item) }; show(menu) }
    @objc func selectTheme(_ sender: NSMenuItem) { if let value=sender.representedObject as? String { model.presentation.theme=value; applyTheme(value); captureViewState() } }
    private func applyTheme(_ value: String) {
        window?.appearance = value == "dark" ? NSAppearance(named:.darkAqua) : (value == "light" ? NSAppearance(named:.aqua) : nil)
        // Prototype tokens, resolved dynamically for the system appearance.
        editor.backgroundColor = Self.token("editor",light:0xffffff,dark:0x1e1e20)
        editor.textColor = Self.token("text",light:0x1d1d1f,dark:0xf2f2f5)
        editor.insertionPointColor = Self.token("accent",light:0x007aff,dark:0x0a84ff)
        window?.backgroundColor = Self.token("window",light:0xf5f5f7,dark:0x232325)
        editor.needsDisplay = true
    }
    nonisolated private static func token(_ name: String, light: Int, dark: Int) -> NSColor {
        NSColor(name:NSColor.Name("meridian-\(name)")) { appearance in
            let hex = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed:CGFloat((hex >> 16) & 255)/255,green:CGFloat((hex >> 8) & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
        }
    }
    @objc func clearUndo(_ sender: Any?) { let alert = NSAlert(); alert.messageText="清除当前文稿撤销历史？"; alert.informativeText="正文和已保存草稿不受影响。此操作不可撤销。"; alert.addButton(withTitle:"清除"); alert.addButton(withTitle:"取消"); if alert.runModal() == .alertFirstButtonReturn { model.activeSession?.undo.removeAllActions() } }
    private func show(_ menu: NSMenu) { if let view=window?.contentView { menu.popUp(positioning:nil,at:NSPoint(x:20,y:view.bounds.maxY-20),in:view) } }
    @objc func allTabs(_ sender: Any?) { show(documentMenu(retained:false)) }
    @objc func retainedMenu(_ sender: Any?) { showWorkspacePanel(nil) }
    @objc func showWorkspacePanel(_ sender: Any?) {
        guard !editor.hasMarkedText() else { message = "请完成或取消输入法组词后再打开设置。"; refreshStatus(); return }
        captureViewState()
        if workspacePanel == nil { workspacePanel = WorkspacePanel(model:model,onPreferences:{ [weak self] in
            guard let self else { return }; self.applyTheme(self.model.presentation.theme); self.refresh()
        }) }
        workspacePanel?.showWindow(nil); workspacePanel?.reload()
    }
    @objc func trashCurrent(_ sender: Any?) {
        guard !editor.hasMarkedText(), let id=model.active else { return }
        captureViewState(); perform { try await self.model.trash(id) }
    }
    private func documentMenu(retained: Bool) -> NSMenu {
        let menu=NSMenu(); let ids = retained ? model.metadata.keys.filter({ !model.order.contains($0) }).sorted(by: { (model.titles[$0] ?? "") < (model.titles[$1] ?? "") }) : model.order
        for id in ids { let item=NSMenuItem(title:model.titles[id] ?? "未命名",action:#selector(selectFromMenu(_:)),keyEquivalent:""); item.representedObject=id; item.target=self; menu.addItem(item) }; return menu
    }
    @objc func selectFromMenu(_ sender: NSMenuItem) { if let id=sender.representedObject as? UUID { if model.order.contains(id) { switchTo(id) } else { perform { try await self.model.reopen(id) } } } }
    func checkDiskChanges() {
        guard !operationBusy, let session=model.activeSession,let binding=session.binding else { return }
        Task { if await model.files.hasChanged(binding),model.active==session.id, session.binding == binding { message="磁盘文件已修改、移动或权限变化。当前草稿保留，请查看磁盘副本或另存为。"; refreshStatus() } }
    }
    @objc func viewDiskCopy(_ sender: Any?) { guard let binding=model.activeSession?.binding else { return }; perform { let read=try await self.model.files.read(binding.url); let id=try await self.model.worker.createDocument(title:"\(binding.url.lastPathComponent) · 磁盘副本",codeUnits:read.codeUnits); try await self.addDiskCopy(id) } }
    private func addDiskCopy(_ id: UUID) async throws { try await model.reloadAndOpen(id) }
    private func fileError(_ error: TextFileFailure) {
        switch error { case .conflict: message="原文件已经变化，当前草稿保留。请查看磁盘副本或另存为。"; case .hardLinks: message="文件有多个硬链接，原子替换会改变链接关系。请另存为。"; case .encodingRequired: message="编码不能严格解码，请重新选择已知编码。"; case .unrepresentable: message="当前编码无法表示全部正文。请另存为 UTF-8。"; case .binary: message="文件包含二进制或过多控制字符，未导入。"; case .limit: message="超过正文、单段或工作区上限，未导入/修改。"; default: message="文件操作失败，草稿仍保留。请检查权限或选择新路径。" }
        refreshStatus()
    }
    private func recoverBackup() {
        let open=NSOpenPanel(); open.message="选择一个有效的工作区备份"; guard open.runModal() == .OK,let backup=open.url else { return }
        let destination=NSSavePanel(); destination.message="选择尚不存在的新工作区目录名"; destination.nameFieldStringValue="Meridian-Recovered"
        guard destination.runModal() == .OK,let url=destination.url else { return }
        Task { do { try await Task.detached { try WorkspaceStore.recoverBackup(backup,into:WorkspacePaths(root:url)) }.value; message="备份已恢复到新位置，原库未覆盖。"; onRecoveryCreated?(WorkspacePaths(root:url)) } catch { message="备份恢复失败，原库与原备份均保留。" }; refreshStatus() }
    }
}

/// Notifications enqueue a recheck; do not reload or mutate the user's body.
final class BoundFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let callback: @MainActor @Sendable () -> Void
    init(url: URL,onChange: @escaping @MainActor @Sendable () -> Void) {
        presentedItemURL=url; callback=onChange; presentedItemOperationQueue=OperationQueue(); presentedItemOperationQueue.maxConcurrentOperationCount=1
        super.init(); NSFileCoordinator.addFilePresenter(self)
    }
    deinit { NSFileCoordinator.removeFilePresenter(self) }
    func presentedItemDidChange() { Task { @MainActor in callback() } }
    func presentedItemDidMove(to newURL: URL) { Task { @MainActor in callback() } }
    func accommodatePresentedItemDeletion(completionHandler: @escaping (Error?) -> Void) { Task { @MainActor in callback() }; completionHandler(nil) }
}

@MainActor private final class NavigationStackView: NSStackView { override var isFlipped: Bool { true } }

@MainActor private final class NavigationClipView: NSClipView { override var isFlipped: Bool { true } }
