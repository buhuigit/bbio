import XCTest

final class ProbeLaunchTests: XCTestCase {
    @MainActor
    func testProbeLaunchesWithWarningAndEditor() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["S0 验证小样：内容仅在内存中，退出会丢失。请勿输入重要文稿。"].exists)
        XCTAssertTrue(app.textViews["probe-editor"].exists)
        app.terminate()
    }
}
