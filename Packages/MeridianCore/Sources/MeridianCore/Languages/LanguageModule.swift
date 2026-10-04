import Foundation

public enum LanguageID: String, Codable, CaseIterable, Sendable {
    case text, json, markdown, csv, sql
    public var label: String { switch self { case .text: "普通文本"; case .json: "JSON"; case .markdown: "Markdown"; case .csv: "CSV"; case .sql: "SQL" } }
}
public enum SQLDialect: String, Codable, CaseIterable, Sendable { case ansi, mysql, postgresql }
public struct LanguageOptions: Codable, Equatable, Sendable {
    public var override: LanguageID?
    public var enabled = true
    public var delimiter: UInt16 = 44
    public var header = false
    public var dialect: SQLDialect = .ansi
    public init() {}
}
public struct LanguageCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let highlight = Self(rawValue: 1), outline = Self(rawValue: 2), preview = Self(rawValue: 4), format = Self(rawValue: 8)
}
public struct LanguageDescriptor: Sendable {
    public let id: LanguageID
    public let extensions: [String]
    public let capabilities: LanguageCapabilities
}
public enum LanguageRegistry {
    public static let descriptors: [LanguageDescriptor] = [
        .init(id:.text,extensions:["txt"],capabilities:[]),
        .init(id:.json,extensions:["json"],capabilities:[.highlight,.preview,.format]),
        .init(id:.markdown,extensions:["md","markdown"],capabilities:[.highlight,.outline,.preview]),
        .init(id:.csv,extensions:["csv","tsv"],capabilities:[.preview]),
        .init(id:.sql,extensions:["sql"],capabilities:[.highlight,.outline])]
    public static func resolve(filename: String?, options: LanguageOptions) -> LanguageID {
        guard options.enabled else { return .text }
        if let override = options.override { return override }
        let ext = filename.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        return descriptors.first { $0.extensions.contains(ext) }?.id ?? .text
    }
    public static func descriptor(_ id: LanguageID) -> LanguageDescriptor { descriptors.first { $0.id == id }! }
}
public enum TokenStyle: Sendable { case keyword, string, number, comment, heading, punctuation }
public struct LanguageToken: Equatable, Sendable {
    public let range: NSRange
    public let style: TokenStyle
    public init(_ range: NSRange, _ style: TokenStyle) { self.range = range; self.style = style }
}
public struct LanguageDiagnostic: Sendable {
    public let range: NSRange
    public let message: String
    public let warning: Bool
    public init(_ range: NSRange, _ message: String, warning: Bool = false) { self.range = range; self.message = message; self.warning = warning }
}
public struct OutlineEntry: Sendable {
    public let title: String
    public let range: NSRange
    public init(_ title: String, _ range: NSRange) { self.title = title; self.range = range }
}
public struct AnalysisRequest: Sendable {
    public var options = LanguageOptions()
    public var preview = false
    public var outline = false
    public init(options: LanguageOptions = .init(), preview: Bool = false, outline: Bool = false) { self.options = options; self.preview = preview; self.outline = outline }
}
public struct AnalysisResult: Sendable {
    public let documentID: UUID
    public let revision: Int64
    public var tokens: [LanguageToken] = []
    public var diagnostics: [LanguageDiagnostic] = []
    public var outline: [OutlineEntry] = []
    public var json: JSONDocument?
    public var csv: CSVDocument?
    public var html: String?
    public var notice: String?
    public init(_ snapshot: TextSnapshot) { documentID = snapshot.documentID; revision = snapshot.revision }
}
public struct EditPlan: Sendable {
    public let documentID: UUID
    public let baseRevision: Int64
    public let range: NSRange
    public let replacement: String
    public let title: String
    public init(snapshot: TextSnapshot, replacement: String, title: String) throws {
        let units = Array(replacement.utf16)
        try TextLimits.validateSize(units.count); try TextLimits.validateParagraphs(units)
        documentID = snapshot.documentID; baseRevision = snapshot.revision
        range = NSRange(location:0,length:snapshot.codeUnits.count); self.replacement = replacement; self.title = title
    }
}
public enum AnalysisLimits {
    public static let semanticUnits = 2_621_440
    public static let lexicalUnits = 262_144
    public static let nodes = 100_000
    public static func reduced(_ snapshot: TextSnapshot) -> Bool {
        if snapshot.codeUnits.count > semanticUnits { return true }
        var length = 0
        for u in snapshot.codeUnits {
            if u == 10 || u == 13 || u == 0x2029 { length = 0 }
            else { length += 1; if length > 1024 { return true } }
        }
        return false
    }
}

/// One worker per window, with only the active document's bounded lexer cache.
public actor LanguageAnalyzer {
    private var lexer = IncrementalLexer()
    public init() {}
    public func analyze(_ snapshot: TextSnapshot, language: LanguageID, request: AnalysisRequest) async throws -> AnalysisResult {
        var result = AnalysisResult(snapshot)
        guard language != .text else { lexer = IncrementalLexer(); return result }
        try Task.checkCancellation()
        let reduced = AnalysisLimits.reduced(snapshot)
        if language != .csv {
            var cache = lexer
            result.tokens = try await cache.scan(snapshot, language:language, dialect:request.options.dialect)
            try Task.checkCancellation(); lexer = cache
        }
        if reduced { result.notice = "精简模式：保留编辑、搜索和保存；暂停完整分析、预览与格式化。"; return result }
        if snapshot.codeUnits.count > AnalysisLimits.lexicalUnits { result.notice = "着色仅覆盖前 256K 码元。" }
        switch language {
        case .json:
            let parsed = try JSONDocument.parse(snapshot)
            result.diagnostics = parsed.diagnostics
            if request.preview { result.json = parsed }
            if parsed.limited { result.notice = "超过 JSON 深度或节点解析限制，正文保留。" }
        case .csv:
            let parsed = try CSVDocument.parse(snapshot, delimiter:request.options.delimiter)
            result.diagnostics = parsed.diagnostics
            result.notice = parsed.truncated ? "表格已截断：最多 10,000 行、100 列及 2 MiB 预览数据。" : "\(parsed.rows.count) 行 · 最多 \(parsed.columnCount) 列"
            if request.preview { result.csv = parsed }
        case .markdown:
            if request.preview || request.outline {
                let rendered = try MarkdownPreview.analyze(snapshot, includeHTML:request.preview)
                result.html = rendered.html; result.outline = rendered.outline
            }
        case .sql:
            let scanned = try SQLScanner.scan(snapshot.codeUnits, dialect:request.options.dialect)
            result.diagnostics = scanned.diagnostics
            if request.outline { result.outline = scanned.outline }
        case .text: break
        }
        try Task.checkCancellation(); return result
    }
    public func format(_ snapshot: TextSnapshot, compact: Bool) throws -> EditPlan {
        guard !AnalysisLimits.reduced(snapshot) else { throw TextError.resourceLimit }
        let json = try JSONDocument.parse(snapshot)
        guard json.valid else { throw TextError.invalidRange }
        return try EditPlan(snapshot:snapshot,replacement:json.formatted(snapshot,compact:compact),title:compact ? "压缩 JSON" : "格式化 JSON")
    }
}
