import XCTest
@testable import MeridianCore

final class MarkdownPreviewTests: XCTestCase {
    func testASTRendersHeadingsListsFencesAndTables() {
        let html = MarkdownPreview.html("# 标题\n\n- 项目\n\n```sql\nselect 1;\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |")
        for tag in ["<h1>", "<ul>", "<li>", "<pre><code>", "<table>", "<td>"] { XCTAssertTrue(html.contains(tag), tag) }
        XCTAssertTrue(html.contains("select 1;"))
    }

    func testUntrustedHTMLAndResourcesCannotIntroduceExecutableNodes() {
        let html = MarkdownPreview.html("<script>alert(1)</script>\n\n![x](https://example.com/x.png)\n\n[x](javascript:alert(1))\n\n<img src='file:///etc/passwd' onerror='alert(1)'>")
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertFalse(html.contains("href=\"javascript:"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertTrue(html.contains("［图片已阻止］"))
        XCTAssertTrue(html.contains("script-src 'none'"))
        for url in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,x", "//example.com", "https://user:secret@example.com"] {
            XCTAssertNil(MarkdownPreview.allowedExternalURL(url))
        }
        XCTAssertNotNil(MarkdownPreview.allowedExternalURL("https://example.com/path"))
    }
}
