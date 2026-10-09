import XCTest

final class ProbeLaunchTests: XCTestCase {
    @MainActor private func require(_ predicate: NSPredicate, on element: Any, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        let result = XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:predicate,object:element)],timeout:timeout)
        if result != .completed { print("UI expectation failed: \(predicate), value: \(String(describing:(element as? XCUIElement)?.value))") }
        XCTAssertEqual(result,.completed,file:file,line:line)
    }
    @MainActor func testAlphaLaunchEditQuitRecoverAndForceQuitReopen() {
        let app = XCUIApplication()
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-UITest-\(UUID().uuidString)")
        app.launchEnvironment["MERIDIAN_WORKSPACE"] = workspace.path
        defer { app.terminate(); try? FileManager.default.removeItem(at:workspace) }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout:15))
        let editor=app.textViews["workspace-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout:15))
        XCTAssertTrue(app.buttons["未命名 1"].firstMatch.waitForExistence(timeout:15))
        editor.click(); editor.typeText("S2 draft\nsecond line")
        app.typeKey("q",modifierFlags:.command)
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15))
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout:15))
        let restored=NSPredicate(format:"value CONTAINS %@","S2 draft\nsecond line")
        expectation(for:restored,evaluatedWith:editor)
        waitForExpectations(timeout:15)
        editor.click(); editor.typeText("\nforce quit recovery")
        let saved=app.descendants(matching:.any)["workspace-save-status"]
        require(NSPredicate(format:"value CONTAINS %@","已保存在本机"),on:saved)
        app.terminate() // Abrupt termination after a durable ACK, distinct from Cmd-Q.
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout:15))
        expectation(for:NSPredicate(format:"value CONTAINS %@","force quit recovery"),evaluatedWith:editor)
        waitForExpectations(timeout:15)
        app.typeKey("q",modifierFlags:.command)
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15))
    }

    @MainActor func testS5SettingsTabsRetainedTrashRestoreAndExplicitPurge() {
        continueAfterFailure=false
        let app=XCUIApplication()
        let workspace=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-UITest-\(UUID())")
        app.launchEnvironment["MERIDIAN_WORKSPACE"]=workspace.path
        defer { app.terminate(); try? FileManager.default.removeItem(at:workspace) }
        app.launch()
        let editor=app.textViews["workspace-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout:15))
        let first="S5 first draft keep this text", second="S5 disposable draft"
        editor.click(); editor.typeText("X")
        editor.typeKey("z",modifierFlags:.command)
        print("S5 initial undo value: \(String(describing:editor.value))")
        require(NSPredicate(format:"exists == true AND (value == nil OR value == '')"),on:editor)
        editor.typeKey("z",modifierFlags:[.command,.shift])
        require(NSPredicate(format:"value == %@","X"),on:editor)
        editor.typeKey("a",modifierFlags:.command)
        app.typeKey(",",modifierFlags:.command)
        let panel=app.windows["设置与草稿整理"]
        XCTAssertTrue(panel.waitForExistence(timeout:15))
        panel.popUpButtons["preference-font"].click(); app.menuItems["18"].click()
        panel.popUpButtons["preference-indent"].click(); app.menuItems["2"].click()
        panel.buttons["保存设置"].click()
        require(NSPredicate(format:"enabled == true"),on:panel.buttons["保存设置"])
        panel.buttons[XCUIIdentifierCloseWindow].click()
        // Typing replaces the prior selection, proving preferences retained it.
        editor.typeText("Y")
        require(NSPredicate(format:"value == %@","Y"),on:editor)
        editor.typeKey("z",modifierFlags:.command)
        require(NSPredicate(format:"value == %@","X"),on:editor)
        editor.typeKey("z",modifierFlags:.command)
        require(NSPredicate(format:"exists == true AND (value == nil OR value == '')"),on:editor)
        app.typeKey("z",modifierFlags:[.command,.shift])
        require(NSPredicate(format:"value == %@","X"),on:editor)
        app.typeKey("a",modifierFlags:.command); editor.typeText(first)
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.typeKey("n",modifierFlags:.command); editor.typeText(second)
        app.buttons["未命名 1"].firstMatch.click()
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.buttons["未命名 2"].firstMatch.click()
        require(NSPredicate(format:"value == %@",second),on:editor)
        app.typeKey("w",modifierFlags:.command)
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.typeKey("w",modifierFlags:.command)
        app.typeKey(",",modifierFlags:.command)
        let table=panel.tables["draft-catalog"]
        require(NSPredicate(format:"count == 2"),on:table.tableRows)
        let firstRow=table.staticTexts.containing(NSPredicate(format:"value BEGINSWITH %@","未命名 1 ·")).firstMatch
        firstRow.click(); panel.buttons["重新打开"].click()
        require(NSPredicate(format:"count == 1"),on:table.tableRows)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.menuBars.menuBarItems["草稿"].click()
        app.menuItems["将当前草稿移到回收列表"].click()
        app.typeKey(",",modifierFlags:.command)
        panel.descendants(matching:.any)["回收列表"].click()
        require(NSPredicate(format:"count == 1"),on:table.tableRows)
        table.tableRows.firstMatch.click(); panel.buttons["恢复并打开"].click()
        require(NSPredicate(format:"count == 0"),on:table.tableRows)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.typeKey(",",modifierFlags:.command)
        panel.descendants(matching:.any)["保留草稿"].click()
        require(NSPredicate(format:"count == 1"),on:table.tableRows)
        table.tableRows.firstMatch.click(); panel.buttons["移到回收列表"].click()
        require(NSPredicate(format:"count == 0"),on:table.tableRows)
        panel.descendants(matching:.any)["回收列表"].click()
        require(NSPredicate(format:"count == 1"),on:table.tableRows)
        panel.buttons["清空当前页…"].click(); app.dialogs.buttons["取消"].click()
        require(NSPredicate(format:"count == 1"),on:table.tableRows)
        panel.buttons["清空当前页…"].click(); app.dialogs.buttons["删除当前页"].click()
        require(NSPredicate(format:"count == 0"),on:table.tableRows)
        panel.buttons[XCUIIdentifierCloseWindow].click()
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.typeKey("q",modifierFlags:.command)
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15)); app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout:15))
        require(NSPredicate(format:"value == %@",first),on:editor)
        app.typeKey(",",modifierFlags:.command)
        XCTAssertEqual(panel.popUpButtons["preference-font"].value as? String,"18")
        XCTAssertEqual(panel.popUpButtons["preference-indent"].value as? String,"2")
        panel.buttons[XCUIIdentifierCloseWindow].click()
        app.typeKey("q",modifierFlags:.command)
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15))
    }
}
