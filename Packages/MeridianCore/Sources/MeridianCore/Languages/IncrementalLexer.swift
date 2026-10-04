import Foundation

public struct LexicalState: Equatable, Sendable {
    public var quote: UInt16 = 0
    public var commentDepth = 0
    public var dollar: [UInt16] = []
    public var fence: UInt16 = 0
    public var fenceCount = 0
    public init() {}
}
public enum SQLScanner {
    public struct Result: Sendable {
        public var tokens: [LanguageToken] = []
        public var outline: [OutlineEntry] = []
        public var diagnostics: [LanguageDiagnostic] = []
        public var state = LexicalState()
        public var separators: [Int] = []
    }
    private static let keywords: Set<String> = Set("SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE ALTER DROP TABLE VIEW INDEX JOIN INNER LEFT RIGHT FULL OUTER ON AS AND OR NOT NULL TRUE FALSE IS IN EXISTS DISTINCT GROUP BY ORDER HAVING LIMIT OFFSET UNION ALL WITH CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK PRIMARY KEY REFERENCES RETURNING ASC DESC OVER PARTITION".split(separator:" ").map(String.init))
    public static func scan(_ u: [UInt16], dialect: SQLDialect, initial: LexicalState = .init(), final: Bool = true) throws -> Result {
        var result = Result(), state = initial, i = 0
        func token(_ start: Int, _ style: TokenStyle) { if result.tokens.count < AnalysisLimits.nodes { result.tokens.append(.init(NSRange(location:start,length:i-start),style)) } }
        func matches(_ value: [UInt16], _ offset: Int) -> Bool { !value.isEmpty && offset+value.count <= u.count && u[offset..<offset+value.count].elementsEqual(value) }
        while i < u.count {
            if i.isMultiple(of:256) { try Task.checkCancellation() }
            let start = i
            if state.commentDepth > 0 || (i+1 < u.count && u[i] == 47 && u[i+1] == 42) {
                if state.commentDepth == 0 { state.commentDepth = 1; i += 2 }
                while i < u.count {
                    if i+1 < u.count && u[i] == 42 && u[i+1] == 47 { state.commentDepth -= 1; i += 2; if state.commentDepth == 0 { break } }
                    else if dialect == .postgresql && i+1 < u.count && u[i] == 47 && u[i+1] == 42 { state.commentDepth += 1; i += 2 }
                    else { i += 1 }
                }; token(start,.comment); continue
            }
            if state.quote != 0 {
                let quote = state.quote
                while i < u.count {
                    let c = u[i]; i += 1
                    if c == quote { if i < u.count && u[i] == quote { i += 1 } else { state.quote = 0; break } }
                    else if c == 92 && dialect == .mysql && i < u.count { i += 1 }
                }; token(start,.string); continue
            }
            if !state.dollar.isEmpty {
                while i < u.count { if matches(state.dollar,i) { i += state.dollar.count; state.dollar = []; break }; i += 1 }; token(start,.string); continue
            }
            let c = u[i]
            if c == 39 || c == 34 || (c == 96 && dialect == .mysql) {
                state.quote = c; i += 1
                while i < u.count {
                    let v = u[i]; i += 1
                    if v == c { if i < u.count && u[i] == c { i += 1 } else { state.quote = 0; break } }
                    else if v == 92 && dialect == .mysql && i < u.count { i += 1 }
                }; token(start,.string)
            } else if c == 45 && i+1 < u.count && u[i+1] == 45 {
                while i < u.count && u[i] != 10 && u[i] != 13 { i += 1 }; token(start,.comment)
            } else if c == 36 && dialect == .postgresql {
                var end = i+1
                while end < u.count && (letter(u[end]) || (end > i+1 && (48...57).contains(u[end]))) { end += 1 }
                if end < u.count && u[end] == 36 {
                    state.dollar = Array(u[i...end]); i = end+1
                    while i < u.count { if matches(state.dollar,i) { i += state.dollar.count; state.dollar = []; break }; i += 1 }; token(start,.string)
                } else { i += 1 }
            } else if letter(c) || c >= 128 {
                i += 1; while i < u.count && (letter(u[i]) || u[i] >= 128 || (48...57).contains(u[i]) || u[i] == 36) { i += 1 }
                if keywords.contains(String(decoding:u[start..<i],as:UTF16.self).uppercased()) { token(start,.keyword) }
            } else if (48...57).contains(c) { i += 1; while i < u.count && ((48...57).contains(u[i]) || u[i] == 46) { i += 1 }; token(start,.number) }
            else { if c == 59 { result.separators.append(i) }; i += 1 }
        }
        if final {
            var start = 0
            for end in result.separators.map({ $0+1 }) + [u.count] {
                let value = String(decoding:u[start..<end].prefix(120),as:UTF16.self).trimmingCharacters(in:.whitespacesAndNewlines)
                if !value.isEmpty && result.outline.count < 2000 { result.outline.append(.init(value,NSRange(location:start,length:end-start))) }; start = end
            }
            if state.commentDepth > 0 || state.quote != 0 || !state.dollar.isEmpty { result.diagnostics.append(.init(NSRange(location:u.count,length:0),"字符串、标识符或注释尚未闭合")) }
        }
        result.state = state; return result
    }
    private static func letter(_ u: UInt16) -> Bool { (65...90).contains(u) || (97...122).contains(u) || u == 95 }
}

/// Cache offsets are line-local, so an insertion does not invalidate the unchanged suffix.
/// A checkpoint is available at each line (including every 128th line).
public struct IncrementalLexer: Sendable {
    private struct Line: Sendable {
        let units: [UInt16]
        let entry: LexicalState
        let exit: LexicalState
        let tokens: [LanguageToken]
    }
    private var lines: [Line] = []
    private var identity: UUID?
    private var language: LanguageID = .text
    private var dialect: SQLDialect = .ansi
    public private(set) var scannedLines = 0
    public init() {}
    public mutating func scan(_ snapshot: TextSnapshot, language: LanguageID, dialect: SQLDialect = .ansi) async throws -> [LanguageToken] {
        let units = Array(snapshot.codeUnits.prefix(AnalysisLimits.lexicalUnits))
        var chunks: [[UInt16]] = [], start = 0, i = 0
        while i < units.count {
            if units[i] == 10 || units[i] == 13 || units[i] == 0x2029 {
                if units[i] == 13 && i+1 < units.count && units[i+1] == 10 { i += 1 }
                chunks.append(Array(units[start...i])); start = i+1
            }; i += 1
        }
        if start < units.count { chunks.append(Array(units[start...])) }
        let old = identity == snapshot.documentID && self.language == language && self.dialect == dialect ? lines : []
        var suffix = 0
        while suffix < min(old.count,chunks.count), old[old.count-1-suffix].units == chunks[chunks.count-1-suffix] { suffix += 1 }
        var updated: [Line] = [], state = LexicalState(), offset = 0, tokens: [LanguageToken] = []
        var slice = ContinuousClock.now; scannedLines = 0
        for (index,line) in chunks.enumerated() {
            try Task.checkCancellation()
            if slice.duration(to:.now) > .milliseconds(8) { await Task.yield(); slice = .now }
            let oldIndex = index >= chunks.count-suffix ? old.count-(chunks.count-index) : index
            let cached = old.indices.contains(oldIndex) ? old[oldIndex] : nil
            let value: Line
            if let cached, cached.units == line, cached.entry == state { value = cached }
            else {
                let pair = try Self.lex(line,language:language,dialect:dialect,state:state)
                value = Line(units:line,entry:state,exit:pair.1,tokens:pair.0); scannedLines += 1
            }
            updated.append(value); state = value.exit
            tokens += value.tokens.map { .init(NSRange(location:offset+$0.range.location,length:$0.range.length),$0.style) }; offset += line.count
        }
        try Task.checkCancellation()
        lines = updated; identity = snapshot.documentID; self.language = language; self.dialect = dialect
        return tokens
    }
    private static func lex(_ units: [UInt16], language: LanguageID, dialect: SQLDialect, state: LexicalState) throws -> ([LanguageToken],LexicalState) {
        if language == .sql { let result = try SQLScanner.scan(units,dialect:dialect,initial:state,final:false); return (result.tokens,result.state) }
        var state = state, tokens: [LanguageToken] = [], i = 0
        if language == .markdown {
            while i < units.count && units[i] == 32 && i < 4 { i += 1 }
            let start = i
            if i < units.count && (units[i] == 96 || units[i] == 126) && i <= 3 {
                let marker = units[i]; while i < units.count && units[i] == marker { i += 1 }
                let count = i-start
                if count >= 3 {
                    if state.fence == 0 { state.fence = marker; state.fenceCount = count }
                    else if state.fence == marker && count >= state.fenceCount && units[i...].allSatisfy({ [9,10,13,32].contains($0) }) { state.fence = 0; state.fenceCount = 0 }
                    return ([.init(NSRange(location:0,length:units.count),.string)],state)
                }
            }
            if state.fence != 0 { return ([.init(NSRange(location:0,length:units.count),.string)],state) }
            if start < units.count && units[start] == 35 { return ([.init(NSRange(location:start,length:units.count-start),.heading)],state) }
            else if start < units.count && [45,43,42,62].contains(units[start]) { tokens.append(.init(NSRange(location:start,length:1),.keyword)) }
            for (j,u) in units.enumerated() where [91,93,40,41,96].contains(u) { tokens.append(.init(NSRange(location:j,length:1),.punctuation)) }
            return (tokens,state)
        }
        while i < units.count {
            let start = i, u = units[i]
            if state.quote != 0 || u == 34 {
                if state.quote == 0 { state.quote = 34; i += 1 }
                while i < units.count { let c = units[i]; i += 1; if c == 92 && i < units.count { i += 1 } else if c == 34 { state.quote = 0; break } }
                tokens.append(.init(NSRange(location:start,length:i-start),.string))
            } else if u == 45 || (48...57).contains(u) { i += 1; while i < units.count && ((48...57).contains(units[i]) || [46,101,69,43,45].contains(units[i])) { i += 1 }; tokens.append(.init(NSRange(location:start,length:i-start),.number)) }
            else if (97...122).contains(u) { i += 1; while i < units.count && (97...122).contains(units[i]) { i += 1 }; tokens.append(.init(NSRange(location:start,length:i-start),.keyword)) }
            else { i += 1 }
        }
        return (tokens,state)
    }
}
