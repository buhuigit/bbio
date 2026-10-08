import AppKit
import MeridianCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var controller: MainWindowController?
    private var launching: Task<Void,Never>?
    private var terminating = false
    private var pendingFiles: [URL] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = MainWindowController(); configureRecovery(); installMenus()
        controller?.showWindow(nil); NSApp.activate(ignoringOtherApps:true)
        launching = Task {
            let env = ProcessInfo.processInfo.environment
            let injected = env["MERIDIAN_WORKSPACE"] ?? env["MERIDIAN_PROBE_WORKSPACE"]
            let testing = env.keys.contains { $0.hasPrefix("XCTest") || $0 == "XCInjectBundleInto" } || NSClassFromString("XCTestCase") != nil
            do {
                let paths: WorkspacePaths
                if let injected { paths = WorkspacePaths(root:URL(fileURLWithPath:injected,isDirectory:true)) }
                else if testing { paths = WorkspacePaths(root:FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-TestHost-\(UUID().uuidString)")) }
                else { paths = try WorkspacePaths.standard() }
                await controller?.start(paths:paths)
                if !pendingFiles.isEmpty { controller?.openURLs(pendingFiles); pendingFiles=[] }
            } catch { let alert=NSAlert(); alert.messageText="无法创建本机工作区"; alert.informativeText="请检查 Application Support 的权限与空间。原工作库不会被覆盖。"; alert.runModal() }
        }
    }
    private func configureRecovery() {
        controller?.onRecoveryCreated = { [weak self] paths in
            guard let self else { return }
            self.controller?.close()
            self.controller = MainWindowController(); self.configureRecovery(); self.installMenus()
            self.controller?.showWindow(nil)
            self.launching = Task { await self.controller?.start(paths:paths) }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication,hasVisibleWindows flag: Bool) -> Bool { controller?.showWindow(nil); return true }
    func application(_ sender: NSApplication,openFiles filenames: [String]) {
        let urls=filenames.map { URL(fileURLWithPath:$0) }
        if controller?.ready == true { controller?.openURLs(urls) } else { pendingFiles.append(contentsOf:urls) }
        sender.reply(toOpenOrPrint:.success)
    }
    func applicationDidBecomeActive(_ notification: Notification) { controller?.checkDiskChanges() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating=true; controller.editor.isEditable=false
        Task {
            await launching?.value
            controller.pauseForTermination()
            await finishTermination(sender,controller:controller)
        }
        return .terminateLater
    }
    private func finishTermination(_ sender: NSApplication,controller: MainWindowController) async {
        do { try await controller.model.prepareShutdown(); sender.reply(toApplicationShouldTerminate:true) }
        catch {
            let alert=NSAlert(); alert.messageText="退出前保存未完成"; alert.informativeText="仍有内容或会话状态未可靠保存。可以重试、取消退出，或先导出所有当前正文。明确退出可能丢失未提交修改。"
            for title in ["重试保存","取消退出","导出正文副本…","仍然退出"] { alert.addButton(withTitle:title) }
            let answer=alert.runModal()
            if answer == .alertFirstButtonReturn {
                controller.model.saves.retry(); await finishTermination(sender,controller:controller)
            } else if answer.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 2 {
                let panel=NSOpenPanel(); panel.canChooseDirectories=true; panel.canChooseFiles=false; panel.canCreateDirectories=true; panel.message="导出所有已加载正文；工作库保存状态仍需重试"
                if panel.runModal() == .OK,let folder=panel.url {
                    do {
                        for session in controller.model.sessions.values {
                            let name=session.title.replacingOccurrences(of:"/",with:"_")
                            let target=folder.appendingPathComponent("\(name)-\(session.id.uuidString.prefix(8)).txt")
                            _ = try await controller.model.files.save(controller.model.snapshot(session),to:target,expected:nil)
                        }
                    } catch { let failure=NSAlert(); failure.messageText="副本导出未全部完成"; failure.informativeText="请保留当前窗口，检查目标权限与可用空间后重试。"; failure.runModal() }
                }
                terminating=false; controller.resumeAfterTerminationCancellation(); sender.reply(toApplicationShouldTerminate:false)
            } else if answer.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3 { sender.reply(toApplicationShouldTerminate:true) }
            else { terminating=false; controller.resumeAfterTerminationCancellation(); sender.reply(toApplicationShouldTerminate:false) }
        }
    }
    private func installMenus() {
        let root=NSMenu()
        func group(_ title: String,_ entries: [(String,Selector,String)]) {
            let parent=NSMenuItem(); parent.title=title; let menu=NSMenu(title:title)
            for (label,action,key) in entries { let item=menu.addItem(withTitle:label,action:action,keyEquivalent:key); item.target=controller
                if key == key.uppercased() && !key.isEmpty && key.lowercased() != key { item.keyEquivalentModifierMask=[.command,.shift] }
            }
            parent.submenu=menu; root.addItem(parent)
        }
        let app=NSMenuItem(); let appMenu=NSMenu()
        let preferences=appMenu.addItem(withTitle:"设置与草稿整理…",action:#selector(MainWindowController.showWorkspacePanel(_:)),keyEquivalent:","); preferences.target=controller
        appMenu.addItem(.separator()); appMenu.addItem(withTitle:"退出 Meridian",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q"); app.submenu=appMenu; root.addItem(app)
        group("文件",[("新建",#selector(MainWindowController.newDocument(_:)),"n"),("打开…",#selector(MainWindowController.openDocument(_:)),"o"),("保存原文件",#selector(MainWindowController.saveDocument(_:)),"s"),("另存为…",#selector(MainWindowController.saveAs(_:)),"S"),("关闭标签",#selector(MainWindowController.closeDocument(_:)),"w"),("重命名文稿…",#selector(MainWindowController.renameDocument(_:)),""),("导出副本…",#selector(MainWindowController.exportCopy(_:)),"")])
        let editParent=NSMenuItem(); editParent.title="编辑"; let edit=NSMenu(title:"编辑")
        for (label,selector,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴纯文本","paste:","v"),("全选","selectAll:","a")] { let item=edit.addItem(withTitle:label,action:Selector(selector),keyEquivalent:key); if key == "Z" { item.keyEquivalentModifierMask=[.command,.shift] } }
        editParent.submenu=edit; root.addItem(editParent)
        group("搜索",[("当前文稿查找",#selector(MainWindowController.findCurrent(_:)),"f"),("全部打开标签查找",#selector(MainWindowController.findAllTabs(_:)),"F"),("下一处",#selector(MainWindowController.findNext(_:)),"g"),("上一处",#selector(MainWindowController.findPrevious(_:)),"G")])
        group("视图",[("显示/隐藏侧栏",#selector(MainWindowController.toggleSidebar(_:)),""),("显示/隐藏检查器",#selector(MainWindowController.toggleInspector(_:)),""),("自动折行",#selector(MainWindowController.toggleWrap(_:)),""),("主题…",#selector(MainWindowController.themeMenu(_:)),"")])
        group("标签",[("全部打开标签…",#selector(MainWindowController.allTabs(_:)),""),("保留的草稿…",#selector(MainWindowController.retainedMenu(_:)),""),("上一个标签",#selector(MainWindowController.previousTab(_:)),"{"),("下一个标签",#selector(MainWindowController.nextTab(_:)),"}"),("向左移动标签",#selector(MainWindowController.moveTabLeft(_:)),""),("向右移动标签",#selector(MainWindowController.moveTabRight(_:)),"")])
        let drafts=NSMenuItem(); drafts.title="草稿"; let draftMenu=NSMenu(title:"草稿")
        let trash=draftMenu.addItem(withTitle:"将当前草稿移到回收列表",action:#selector(MainWindowController.trashCurrent(_:)),keyEquivalent:""); trash.target=controller
        let organize=draftMenu.addItem(withTitle:"保留草稿与回收列表…",action:#selector(MainWindowController.showWorkspacePanel(_:)),keyEquivalent:""); organize.target=controller
        drafts.submenu=draftMenu; root.addItem(drafts)
        NSApp.mainMenu=root
    }
}
