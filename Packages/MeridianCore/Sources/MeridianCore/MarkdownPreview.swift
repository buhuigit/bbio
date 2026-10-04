import Foundation
import Markdown

public enum MarkdownPreview {
    public static let contentSecurityPolicy = "default-src 'none'; style-src 'unsafe-inline'; img-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"

    public static func html(_ source: String) -> String {
        let document = Document(parsing: source)
        return html(document)
    }

    private static func html(_ document: Document) -> String {
        var visitor = HTMLVisitor()
        let body = visitor.visit(document)
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <style>body{font:15px/1.7 -apple-system;margin:24px;color:#1d1d1f}pre,code{font-family:monospace}pre{white-space:pre-wrap}table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:6px}a{color:#007aff}</style>
        </head><body>\(body)</body></html>
        """
    }

    public static func analyze(_ snapshot: TextSnapshot, includeHTML: Bool) throws -> (html: String?, outline: [OutlineEntry]) {
        try Task.checkCancellation()
        guard !AnalysisLimits.reduced(snapshot) else { throw TextError.resourceLimit }
        let document = Document(parsing:snapshot.text)
        let coordinates = try UTF8Coordinates(snapshot.codeUnits)
        let bytes = Array(snapshot.text.utf8)
        var starts = [0], i = 0
        while i < bytes.count {
            if bytes[i] == 13 { i += 1; if i < bytes.count && bytes[i] == 10 { i += 1 }; starts.append(i) }
            else if bytes[i] == 10 { i += 1; starts.append(i) } else { i += 1 }
        }
        var stack: [(any Markup,Int)] = [(document,0)], count = 0, outline: [OutlineEntry] = []
        while let (node,depth) = stack.popLast() {
            try Task.checkCancellation(); count += 1
            guard depth <= 256, count <= AnalysisLimits.nodes else { throw TextError.resourceLimit }
            if let heading = node as? Heading, let range = heading.range,
               starts.indices.contains(range.lowerBound.line-1), starts.indices.contains(range.upperBound.line-1), outline.count < 2000 {
                let start = starts[range.lowerBound.line-1]+range.lowerBound.column-1
                let end = starts[range.upperBound.line-1]+range.upperBound.column-1
                if let sourceRange = try? coordinates.utf16Range(forByteRange:NSRange(location:start,length:max(0,end-start))) {
                    outline.append(.init(heading.plainText,sourceRange))
                }
            }
            for child in node.children.reversed() { stack.append((child,depth+1)) }
        }
        try Task.checkCancellation()
        return (includeHTML ? html(document) : nil, outline)
    }

    public static func allowedExternalURL(_ value: String) -> URL? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private struct HTMLVisitor: MarkupVisitor {
        typealias Result = String
        mutating func children(_ node: any Markup) -> String {
            var result = ""
            for child in node.children { result += visit(child) }
            return result
        }
        mutating func defaultVisit(_ markup: any Markup) -> String {
            // Unknown nodes never introduce tags, attributes or resources.
            escape(markup.format())
        }
        mutating func visitDocument(_ document: Document) -> String { children(document) }
        mutating func visitHeading(_ heading: Heading) -> String {
            let level = min(6, max(1, heading.level))
            return "<h\(level)>\(children(heading))</h\(level)>"
        }
        mutating func visitParagraph(_ paragraph: Paragraph) -> String { "<p>\(children(paragraph))</p>" }
        mutating func visitText(_ text: Markdown.Text) -> String { escape(text.string) }
        mutating func visitStrong(_ strong: Strong) -> String { "<strong>\(children(strong))</strong>" }
        mutating func visitEmphasis(_ emphasis: Emphasis) -> String { "<em>\(children(emphasis))</em>" }
        mutating func visitInlineCode(_ code: InlineCode) -> String { "<code>\(escape(code.code))</code>" }
        mutating func visitCodeBlock(_ block: CodeBlock) -> String { "<pre><code>\(escape(block.code))</code></pre>" }
        mutating func visitUnorderedList(_ list: UnorderedList) -> String { "<ul>\(children(list))</ul>" }
        mutating func visitOrderedList(_ list: OrderedList) -> String { "<ol>\(children(list))</ol>" }
        mutating func visitListItem(_ item: ListItem) -> String { "<li>\(children(item))</li>" }
        mutating func visitBlockQuote(_ block: BlockQuote) -> String { "<blockquote>\(children(block))</blockquote>" }
        mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String { "<hr>" }
        mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String { "\n" }
        mutating func visitLineBreak(_ lineBreak: LineBreak) -> String { "<br>" }
        mutating func visitHTMLBlock(_ html: HTMLBlock) -> String { "<pre>\(escape(html.rawHTML))</pre>" }
        mutating func visitInlineHTML(_ html: InlineHTML) -> String { escape(html.rawHTML) }
        mutating func visitImage(_ image: Image) -> String { "<span>［图片已阻止］</span>" }
        mutating func visitLink(_ link: Link) -> String {
            let label = children(link)
            guard let destination = link.destination, let url = allowedExternalURL(destination) else { return label }
            return "<a href=\"\(escape(url.absoluteString))\">\(label)</a>"
        }
        mutating func visitTable(_ table: Table) -> String { "<table>\(children(table))</table>" }
        mutating func visitTableHead(_ head: Table.Head) -> String { "<thead><tr>\(children(head))</tr></thead>" }
        mutating func visitTableBody(_ body: Table.Body) -> String { "<tbody>\(children(body))</tbody>" }
        mutating func visitTableRow(_ row: Table.Row) -> String { "<tr>\(children(row))</tr>" }
        mutating func visitTableCell(_ cell: Table.Cell) -> String { "<td>\(children(cell))</td>" }
    }
}
