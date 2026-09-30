import XCTest

final class ProbeLaunchTests: XCTestCase {
    @MainActor
    func testProbeLaunchesWithWarningAndEditor() {
        let app = XCUIApplication()
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-UITest-\(UUID().uuidString)")
        app.launchEnvironment["MERIDIAN_PROBE_WORKSPACE"] = workspace.path
        defer { try? FileManager.default.removeItem(at: workspace) }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["S0 验证小样：仅写入隔离实验库，尚无正式恢复和保存保证。请勿输入重要文稿。"].exists)
        XCTAssertTrue(app.textViews["probe-editor"].exists)
        app.terminate()
    }
}
