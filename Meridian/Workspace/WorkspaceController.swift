import AppKit
import MeridianCore
import os

@MainActor final class WorkspaceController {
    let worker = StoreWorker()
    let files = TextFileAccess()
    private let signposter = OSSignposter(subsystem:"com.buhuigit.bbio",category:"Workspace")
    lazy var saves = SaveCoordinator(worker: worker)
    private(set) var metadata: [UUID: DocumentMetadata] = [:]
    private(set) var titles: [UUID: String] = [:]
    private(set) var order: [UUID] = []
    private(set) var sessions: [UUID: DocumentSession] = [:]
    private(set) var active: UUID?
    var presentation = WorkspacePresentation()
    var onChange: (() -> Void)?
    var onSearchChange: (() -> Void)?
    var onError: ((String) -> Void)?
    var editingPaused = false
    private var states: [UUID: TabState] = [:]
    private var metadataTimer: DispatchWorkItem?
    private var maintenanceTimer: DispatchWorkItem?
    private var maintenanceDeadline: Double?
    private var closing: Set<UUID> = []
    private(set) var recoveryOnly = false
    private(set) var opened = false
    var activeSession: DocumentSession? { active.flatMap { sessions[$0] } }
    var totalUnits: Int { order.reduce(0) { $0 + (sessions[$1]?.storage.length ?? metadata[$1]?.utf16Length ?? 0) } }
    var totalUnitLimit = 52_428_800 // 100 MiB across opened documents

    func start(paths: WorkspacePaths) async throws {
        let interval = signposter.beginInterval("Workspace startup")
        defer { signposter.endInterval("Workspace startup",interval) }
        let recovery = try await worker.open(paths)
        opened = true
        metadata = Dictionary(uniqueKeysWithValues: recovery.documents.map { ($0.id,$0) })
        titles = metadata.mapValues(\.title); order = recovery.openTabs
        states = Dictionary(uniqueKeysWithValues: try await worker.tabStates().map { ($0.documentID,$0) })
        presentation = try await worker.presentation()
        try await worker.configureBackupBudget(mebibytes:presentation.backupBudgetMiB)
        recoveryOnly = recovery.integrityFailure != nil || recovery.activeDocument?.isComplete == false
        saves.onStateChange = { [weak self] in self?.onChange?() }
        if let id = recovery.active ?? order.first { try await select(id) }
        if recovery.documents.isEmpty && !recoveryOnly { try await newDocument() }
        if !recovery.wasClean { onError?(recoveryOnly ? "发现恢复异常。已保留原工作库，当前只读；可导出可恢复正文或从有效备份恢复到新位置。" : "上次未正常退出，已核对并恢复已提交草稿。") }
        armMaintenance(); onChange?()
    }
    func select(_ id: UUID) async throws {
        let interval = signposter.beginInterval("Select document")
        defer { signposter.endInterval("Select document",interval) }
        guard order.contains(id) else { return }
        try await loadSession(id)
        active = id; onChange?(); metadataChanged()
    }
    private func loadSession(_ id: UUID) async throws {
        if sessions[id] == nil {
            let restored = try await worker.restore(id)
            guard let snapshot = restored.snapshot else { throw StoreFailure(.corruption, operation: "document unavailable") }
            if !restored.isComplete { recoveryOnly = true; onError?("文稿只能恢复到最后一个已验证版本，原库已保留，当前只读。") }
            _ = try UTF8Coordinates(snapshot.codeUnits)
            let session = DocumentSession(title: titles[id] ?? "未命名", snapshot: snapshot, tab: states[id] ?? TabState(documentID: id), binding: try await worker.fileBinding(id))
            session.tab.languageOptions = try await worker.languageOptions(id)
            sessions[id] = session
            if saves.scheduler.status(id) == nil { try saves.register(id, persistedRevision: snapshot.revision) }
            else { saves.cancelClose(id) }
            session.storage.canApply = { [weak self, weak session] range, replacement in
                guard let self, let session else { return false }; return self.canEdit(session, range: range, replacement: replacement)
            }
            session.onCapture = { [weak self] edit in
                guard let self else { return }
                do { try self.saves.enqueue(edit); self.metadataChanged(); self.armMaintenance(); self.onSearchChange?() }
                catch { self.editingPaused = true; self.onError?("待保存事件未能入队，已暂停修改。请导出副本并保留当前窗口。") }
            }
        }
    }
    func reloadAndOpen(_ id: UUID) async throws {
        metadata = Dictionary(uniqueKeysWithValues: try await worker.documents().map { ($0.id,$0) })
        titles[id] = metadata[id]?.title ?? "磁盘副本"
        if !order.contains(id) { order.append(id) }
        try await select(id)
    }
    func canEdit(_ session: DocumentSession, range: NSRange, replacement: String) -> Bool {
        guard !editingPaused, !recoveryOnly, !closing.contains(session.id), saves.canAccept(replacementCodeUnits: replacement.utf16.count),
              totalUnits - range.length + replacement.utf16.count <= totalUnitLimit else {
            onError?("当前不能接受这次修改：保存积压、恢复模式或工作区大小已达到上限。已有正文已保留，可重试或导出副本。"); return false
        }
        let violation = session.storage.replacementViolation(in: range, with: replacement, maximumDocumentUnits: UInt(TextLimits.maximumCodeUnits), maximumParagraphUnits: UInt(TextLimits.maximumParagraphCodeUnits))
        guard violation == 0 else { onError?("修改超过首版正文或单段上限，未执行，原文已保留。"); return false }
        return true
    }
    func newDocument() async throws {
        guard !editingPaused, !recoveryOnly else { throw StoreFailure(.corruption, operation: "read only workspace") }
        let highest = titles.values.compactMap { $0.hasPrefix("未命名 ") ? Int($0.dropFirst(4)) : nil }.max() ?? 0
        let title = "未命名 \(highest + 1)", id = try await worker.createDocument(title: title)
        titles[id] = title; order.append(id); try await select(id)
        activeSession?.tab.wrapEnabled = presentation.defaultWrap
        onChange?()
        metadataChanged()
    }
    func imported(_ imported: ImportedText, title: String) async throws {
        guard !editingPaused, !recoveryOnly else { throw StoreFailure(.corruption, operation: "read only workspace") }
        if let id = sessions.first(where: { $0.value.binding.map { $0.identity == imported.binding.identity || $0.url.standardizedFileURL == imported.binding.url.standardizedFileURL } == true })?.key { if order.contains(id) { try await select(id); return } }
        // Also find a cold bound tab without loading its body.
        for id in order where sessions[id] == nil {
            if let binding = try await worker.fileBinding(id), binding.identity == imported.binding.identity || binding.url.standardizedFileURL == imported.binding.url.standardizedFileURL { try await select(id); return }
        }
        guard totalUnits <= totalUnitLimit - imported.codeUnits.count else { throw TextFileFailure.limit }
        let id = try await worker.createDocument(title: title, codeUnits: imported.codeUnits)
        do { try await worker.saveFileBinding(id, binding: imported.binding) }
        catch { try await reloadAndOpen(id); throw error }
        titles[id] = title; order.append(id); try await select(id); metadataChanged()
    }
    func close(_ id: UUID) async throws {
        guard !editingPaused, !recoveryOnly, order.contains(id) else { return }
        try await loadSession(id)
        guard !recoveryOnly, let session = sessions[id] else { return }
        closing.insert(id); defer { closing.remove(id) }
        saves.requestClose(id)
        do {
            try await saves.ensureDurable([id: session.storage.revision])
            try await persistPresentation()
            try await worker.closeDocument(id, requiredRevision: session.storage.revision)
        } catch { saves.cancelClose(id); throw error }
        order.removeAll { $0 == id }; sessions.removeValue(forKey: id); states.removeValue(forKey: id)
        try saves.forgetSavedDocument(id)
        if active == id { active = nil; if let next = order.first { try await select(next) } }
        metadata = Dictionary(uniqueKeysWithValues: try await worker.documents().map { ($0.id,$0) })
        metadataChanged(); onChange?()
    }
    func reopen(_ id: UUID) async throws {
        guard !editingPaused, !recoveryOnly else { return }
        guard !order.contains(id) else { try await select(id); return }
        if let size = metadata[id]?.utf16Length, totalUnits > totalUnitLimit - size { throw TextFileFailure.limit }
        try await worker.activate(id)
        // Already registered sessions need to retain their scheduler identity.
        order.append(id); try await select(id); metadataChanged()
    }
    func trash(_ id: UUID) async throws {
        guard !editingPaused, !recoveryOnly else { throw StoreFailure(.corruption,operation:"read only workspace") }
        if order.contains(id) { try await close(id) }
        try await worker.trashDocument(id)
        metadata.removeValue(forKey:id); titles.removeValue(forKey:id)
        onChange?(); onSearchChange?()
    }
    func restoreTrash(_ id: UUID) async throws {
        guard !editingPaused, !recoveryOnly else { throw StoreFailure(.corruption,operation:"read only workspace") }
        try await worker.restoreTrash(id)
        metadata = Dictionary(uniqueKeysWithValues:try await worker.documents().map { ($0.id,$0) })
        titles = metadata.mapValues(\.title)
        try await reopen(id)
    }
    func updatePreferences(_ value: WorkspacePresentation) async throws {
        guard !editingPaused, !recoveryOnly else { throw StoreFailure(.corruption,operation:"read only workspace") }
        try await worker.saveTabs(order.map { sessions[$0]?.tab ?? states[$0] ?? TabState(documentID:$0) },active:active,presentation:value)
        presentation = value
        try await worker.configureBackupBudget(mebibytes:value.backupBudgetMiB)
        onChange?()
    }
    func rename(_ id: UUID, title: String) async throws {
        guard !editingPaused, !recoveryOnly else { return }
        try await worker.rename(id, title: title); titles[id] = title; sessions[id]?.title = title; onChange?()
    }
    func move(_ id: UUID, by delta: Int) {
        guard !editingPaused, !recoveryOnly, let i = order.firstIndex(of: id), order.indices.contains(i + delta) else { return }
        order.swapAt(i,i + delta); metadataChanged(); onChange?()
    }
    func snapshot(_ session: DocumentSession) -> TextSnapshot { TextSnapshot(documentID: session.id, revision: session.storage.revision, text: session.storage.string) }
    var searchDocuments: [SearchDocument] {
        order.map { SearchDocument(id:$0,revision:sessions[$0]?.storage.revision ?? metadata[$0]?.durableRevision ?? 0) }
    }
    func searchSnapshot(_ id: UUID) async throws -> TextSnapshot {
        guard order.contains(id) else { throw TextError.invalidRange }
        if let session = sessions[id] { return snapshot(session) }
        let recovered = try await worker.restore(id)
        // A user may have opened/edited this cold document during the read.
        guard order.contains(id) else { throw TextError.invalidRange }
        if let session = sessions[id] { return snapshot(session) }
        guard recovered.isComplete, let snapshot = recovered.snapshot else { throw TextError.invalidRange }
        return snapshot
    }
    func saveFile(_ session: DocumentSession, to url: URL, encoding: FileEncoding, bom: Bool, saveAs: Bool) async throws {
        let snapshot = snapshot(session), prior = saveAs ? nil : session.binding
        try await saves.ensureDurable([session.id: snapshot.revision])
        let binding = try await files.save(snapshot, to: url, expected: prior, encoding: encoding, bom: bom, replacingAllowed: saveAs)
        // Only acknowledge file state after both independent operations succeed.
        try await worker.saveFileBinding(session.id, binding: binding)
        session.binding = binding; onChange?()
    }
    func updateState(_ session: DocumentSession, selection: NSRange, scroll: NSPoint, anchor: Int) {
        session.selection = selection; session.scrollOrigin = scroll
        session.tab.selectionStart = selection.location; session.tab.selectionLength = selection.length
        session.tab.scrollAnchor = max(0,anchor); session.tab.scrollOffset = scroll.y
        states[session.id] = session.tab; metadataChanged()
    }
    private func metadataChanged() {
        guard metadataTimer == nil else { return }
        guard opened, !recoveryOnly, !editingPaused else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { guard let self else { return }; self.metadataTimer = nil; Task { do { try await self.persistPresentation() } catch { self.onError?("会话状态保存失败，标签暂未可靠保存。请重试。") } } }
        }
        metadataTimer = item; DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }
    func persistPresentation() async throws {
        let values = order.map { sessions[$0]?.tab ?? states[$0] ?? TabState(documentID: $0) }
        try await worker.saveTabs(values, active: active, presentation: presentation)
    }
    func prepareShutdown() async throws {
        let interval = signposter.beginInterval("Flush and shutdown")
        defer { signposter.endInterval("Flush and shutdown",interval) }
        metadataTimer?.cancel(); metadataTimer = nil; maintenanceTimer?.cancel(); maintenanceTimer = nil; maintenanceDeadline = nil; editingPaused = true
        if recoveryOnly { return } // Leave damaged/unclean source untouched.
        let versions = sessions.mapValues { $0.storage.revision }
        try await saves.ensureDurable(versions)
        try await persistPresentation()
        try await worker.shutdown(requiredRevisions: versions)
        opened = false
    }
    func resumeAfterCancelledQuit() { editingPaused = false; saves.retry(); armMaintenance(); onChange?() }
    private func armMaintenance(after delay: Double = 2.1) {
        let deadline = ProcessInfo.processInfo.systemUptime + delay
        if let existing = maintenanceDeadline, existing <= deadline { return }
        maintenanceTimer?.cancel(); maintenanceDeadline = deadline
        guard !editingPaused, !recoveryOnly else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
            guard let self else { return }; self.maintenanceTimer = nil; self.maintenanceDeadline = nil; Task {
                do {
                    _ = try await self.worker.maintain(truncateWhenIdle: self.saves.scheduler.allSaved())
                    if let delay = try await self.worker.maintenanceDelay() { self.armMaintenance(after:delay) }
                }
                catch { self.onError?("后台备份或整理未完成。草稿保留，请检查可用空间或权限。") }
            }
        } }
        maintenanceTimer = item; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}
