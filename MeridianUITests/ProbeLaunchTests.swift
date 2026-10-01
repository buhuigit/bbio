import XCTest

final class ProbeLaunchTests: XCTestCase {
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
        let saved=app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@","已保存在本机")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout:10))
        app.terminate() // Abrupt termination after a durable ACK, distinct from Cmd-Q.
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout:15))
        expectation(for:NSPredicate(format:"value CONTAINS %@","force quit recovery"),evaluatedWith:editor)
        waitForExpectations(timeout:15)
        app.typeKey("q",modifierFlags:.command)
        XCTAssertTrue(app.wait(for:.notRunning,timeout:15))
    }
}
