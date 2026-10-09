import AppKit
import MeridianCore

@MainActor final class WorkspacePanel: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let model: WorkspaceController
    private let onPreferences: () -> Void
    private let category = NSSegmentedControl(labels:["保留草稿","回收列表"],trackingMode:.selectOne,target:nil,action:nil)
    private let table = NSTableView()
    private let pageLabel = NSTextField(labelWithString:"")
    private let usageLabel = NSTextField(wrappingLabelWithString:"")
    private let note = NSTextField(wrappingLabelWithString:"关闭标签会保留草稿。移到回收列表后可恢复；清空当前页才删除当前工作库中的正文。历史备份可能仍保留这些内容，不保证安全擦除。整理空间不删除草稿或备份。")
    private let theme = NSPopUpButton()
    private let font = NSPopUpButton()
    private let indent = NSPopUpButton()
    private let budget = NSPopUpButton()
    private let wrap = NSButton(checkboxWithTitle:"新文稿默认折行",target:nil,action:nil)
    private let types = NSButton(checkboxWithTitle:"启用类型功能",target:nil,action:nil)
    private let previous = NSButton(title:"上一页",target:nil,action:nil)
    private let next = NSButton(title:"下一页",target:nil,action:nil)
    private let open = NSButton(title:"重新打开",target:nil,action:nil)
    private let trash = NSButton(title:"移到回收列表",target:nil,action:nil)
    private let empty = NSButton(title:"清空当前页…",target:nil,action:nil)
    private var entries: [DraftEntry] = []
    private var offset = 0
    private var generation = 0
    private var busy = false
    private var loading: Task<Void,Never>?
    private var isTrash: Bool { category.selectedSegment == 1 }
    init(model: WorkspaceController,onPreferences: @escaping () -> Void) {
        self.model=model; self.onPreferences=onPreferences
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:690,height:620),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="设置与草稿整理"; window.center()
        super.init(window:window)
        let root=NSStackView(); root.orientation = .vertical; root.alignment = .leading; root.spacing=12
        root.edgeInsets = .init(top:18,left:18,bottom:18,right:18); root.translatesAutoresizingMaskIntoConstraints=false
        window.contentView?.addSubview(root)
        if let content=window.contentView { NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:content.leadingAnchor),root.trailingAnchor.constraint(equalTo:content.trailingAnchor),root.topAnchor.constraint(equalTo:content.topAnchor),root.bottomAnchor.constraint(equalTo:content.bottomAnchor)]) }
        theme.addItems(withTitles:["跟随系统","浅色","深色"])
        font.addItems(withTitles:["12","14","16","18","20","24","28"])
        indent.addItems(withTitles:["2","4","8"])
        budget.addItems(withTitles:["64 MiB","128 MiB","256 MiB","512 MiB","1024 MiB","2048 MiB","8192 MiB"])
        theme.setAccessibilityLabel("主题"); theme.setAccessibilityIdentifier("preference-theme")
        font.setAccessibilityLabel("字号"); font.setAccessibilityIdentifier("preference-font")
        indent.setAccessibilityLabel("缩进"); indent.setAccessibilityIdentifier("preference-indent")
        budget.setAccessibilityLabel("备份预算"); budget.setAccessibilityIdentifier("preference-backup-budget")
        let preferences=NSStackView(views:[NSTextField(labelWithString:"主题"),theme,NSTextField(labelWithString:"字号"),font,NSTextField(labelWithString:"缩进"),indent]); preferences.spacing=8
        root.addArrangedSubview(preferences)
        let save=NSButton(title:"保存设置",target:self,action:#selector(saveSettings(_:)))
        let extras=NSStackView(views:[wrap,types,NSTextField(labelWithString:"备份预算"),budget,save]); extras.spacing=8; root.addArrangedSubview(extras)
        let backupNote=NSTextField(wrappingLabelWithString:"预算不足时暂停新增备份并提示；不会删除唯一有效备份。折行默认值仅影响新文稿，已打开文稿保留各自设置。")
        backupNote.font = .systemFont(ofSize:11); backupNote.textColor = .secondaryLabelColor; root.addArrangedSubview(backupNote)
        category.selectedSegment=0; category.target=self; category.action=#selector(changeCategory(_:)); root.addArrangedSubview(category)
        let column=NSTableColumn(identifier:.init("draft")); column.title="文稿 · 大小 · 收起 / 删除时间"; column.width=620
        table.addTableColumn(column); table.delegate=self; table.dataSource=self; table.rowHeight=28; table.allowsMultipleSelection=false
        table.setAccessibilityLabel("草稿列表"); table.setAccessibilityIdentifier("draft-catalog")
        let scroll=NSScrollView(); scroll.documentView=table; scroll.hasVerticalScroller=true
        root.addArrangedSubview(scroll); scroll.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-36).isActive=true; scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:190).isActive=true
        previous.target=self; previous.action=#selector(previousPage(_:)); next.target=self; next.action=#selector(nextPage(_:))
        open.target=self; open.action=#selector(openDraft(_:)); trash.target=self; trash.action=#selector(trashDraft(_:)); empty.target=self; empty.action=#selector(emptyPage(_:))
        let controls=NSStackView(views:[previous,pageLabel,next,open,trash,empty]); controls.spacing=8; root.addArrangedSubview(controls)
        note.font = .systemFont(ofSize:11); note.textColor = .secondaryLabelColor; root.addArrangedSubview(note)
        root.addArrangedSubview(usageLabel)
        let backup=NSButton(title:"立即备份",target:self,action:#selector(makeBackup(_:)))
        let reclaim=NSButton(title:"整理空闲空间",target:self,action:#selector(reclaim(_:)))
        root.addArrangedSubview(NSStackView(views:[backup,reclaim]))
        [note,usageLabel,backupNote].forEach { $0.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-36).isActive=true }
        syncPreferences()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func syncPreferences() {
        let p=model.presentation
        theme.selectItem(at:["system","light","dark"].firstIndex(of:p.theme) ?? 0)
        font.selectItem(withTitle:String(Int(p.fontSize))); indent.selectItem(withTitle:String(p.indentWidth))
        budget.selectItem(withTitle:"\(p.backupBudgetMiB) MiB")
        wrap.state=p.defaultWrap ? .on : .off; types.state=p.typesEnabled ? .on : .off
    }
    func reload() {
        generation += 1; let expected=generation, list: DraftList = isTrash ? .trash : .retained, pageOffset=offset
        loading?.cancel(); entries=[]; table.reloadData(); updateButtons()
        loading=Task { [weak self] in
            guard let self else { return }
            do {
                let page=try await model.worker.draftPage(list,offset:pageOffset)
                let usage=try await model.worker.usage()
                guard !Task.isCancelled, generation == expected else { return }
                entries=page.entries; table.reloadData(); next.isEnabled=page.hasMore && !busy
                previous.isEnabled=offset > 0 && !busy; pageLabel.stringValue="第 \(offset/50+1) 页"
                usageLabel.stringValue="工作库 \(bytes(usage.databaseBytes)) · 日志 \(bytes(usage.walBytes)) · 备份 \(bytes(usage.backupBytes))\n保留草稿 \(usage.retainedCount) · 回收列表 \(usage.trashCount) · 可整理空闲空间 \(bytes(usage.reclaimableBytes))"
                updateButtons()
            } catch { guard generation == expected else { return }; usageLabel.stringValue="读取未完成。已有草稿保留，请重试或检查权限。" }
        }
    }
    private func bytes(_ value:Int64) -> String { ByteCountFormatter.string(fromByteCount:value,countStyle:.binary) }
    private func updateButtons() {
        let selected=entries.indices.contains(table.selectedRow)
        open.title=isTrash ? "恢复并打开" : "重新打开"
        open.isEnabled=selected && !busy; trash.isHidden=isTrash; trash.isEnabled=selected && !busy
        empty.isHidden = !isTrash; empty.isEnabled = !entries.isEmpty && !busy
    }
    func numberOfRows(in tableView:NSTableView) -> Int { entries.count }
    func tableViewSelectionDidChange(_ notification:Notification) { updateButtons() }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
        let item=entries[row], cell=NSTextField(labelWithString:"\(item.title) · \(bytes(Int64(item.units)*2)) · \(Date(timeIntervalSince1970:item.date).formatted(date:.numeric,time:.shortened))")
        cell.lineBreakMode = .byTruncatingMiddle; return cell
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, !model.editingPaused, !model.recoveryOnly else { return }; busy=true; updateButtons()
        Task { [weak self] in
            guard let self else { return }
            do { try await operation() }
            catch { let alert=NSAlert(); alert.messageText="操作未完成"; alert.informativeText="已有正文已保留，请重试、检查空间或权限。整理操作不会自动删除备份。"; alert.runModal() }
            busy=false; reload()
        }
    }
    @objc private func changeCategory(_ sender:Any?) { offset=0; reload() }
    @objc private func previousPage(_ sender:Any?) { offset=max(0,offset-50); reload() }
    @objc private func nextPage(_ sender:Any?) { offset+=50; reload() }
    @objc private func openDraft(_ sender:Any?) {
        guard entries.indices.contains(table.selectedRow) else { return }; let id=entries[table.selectedRow].id, restore=isTrash
        perform { if restore { try await self.model.restoreTrash(id) } else { try await self.model.reopen(id) } }
    }
    @objc private func trashDraft(_ sender:Any?) {
        guard entries.indices.contains(table.selectedRow) else { return }; let id=entries[table.selectedRow].id
        perform { try await self.model.trash(id) }
    }
    @objc private func emptyPage(_ sender:Any?) {
        guard isTrash, !entries.isEmpty else { return }; let ids=entries.map(\.id)
        let alert=NSAlert(); alert.messageText="删除当前页的 \(ids.count) 篇回收草稿？"; alert.informativeText="将从当前工作库移除正文和编辑记录，无法从回收列表恢复。其他页、保留草稿和历史备份不受影响。历史备份可能仍有副本。"; alert.addButton(withTitle:"取消"); alert.addButton(withTitle:"删除当前页")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        perform { try await self.model.worker.emptyTrash(ids) }
    }
    @objc private func makeBackup(_ sender:Any?) { perform { _ = try await self.model.worker.backup() } }
    @objc private func reclaim(_ sender:Any?) { perform { try await self.model.worker.reclaimSpace() } }
    @objc private func saveSettings(_ sender:Any?) {
        var value=model.presentation
        value.theme=["system","light","dark"][theme.indexOfSelectedItem]
        value.fontSize=Double(font.titleOfSelectedItem ?? "14") ?? 14
        value.indentWidth=Int(indent.titleOfSelectedItem ?? "4") ?? 4
        value.backupBudgetMiB=Int((budget.titleOfSelectedItem ?? "512 MiB").split(separator:" ")[0]) ?? 512
        value.defaultWrap=wrap.state == .on; value.typesEnabled=types.state == .on
        perform { try await self.model.updatePreferences(value); self.onPreferences() }
    }
}
