import Foundation

public struct JSONNode: Sendable {
    public let kind: String
    public var range: NSRange
    public var keyRange: NSRange?
    public var children: [Int] = []
}
public struct JSONDocument: Sendable {
    public struct Token: Sendable {
        public let range: NSRange
        public let kind: UInt16 // structural ASCII, s string, n number, l literal
    }
    public var tokens: [Token] = []
    public var nodes: [JSONNode] = []
    public var diagnostics: [LanguageDiagnostic] = []
    public var limited = false
    public var valid: Bool { !limited && !diagnostics.contains { !$0.warning } }
    public static func parse(_ snapshot: TextSnapshot) throws -> Self {
        var parser = Parser(units:snapshot.codeUnits)
        do { try parser.lex(); _ = try parser.value(depth:0); if parser.position != parser.result.tokens.count { try parser.fail("根值之后有多余内容") } }
        catch is ParseFailure { }
        return parser.result
    }
    public func formatted(_ snapshot: TextSnapshot, compact: Bool) -> String {
        var result = "", depth = 0
        let source = snapshot.foundationText
        func newline(_ depth: Int) -> String { "\n" + String(repeating:"  ",count:max(0,depth)) }
        for (i,t) in tokens.enumerated() {
            let previous = i > 0 ? tokens[i-1].kind : 0
            if !compact && (t.kind == 125 || t.kind == 93) { depth -= 1; if previous != 123 && previous != 91 { result += newline(depth) } }
            result += source.substring(with:t.range)
            if !compact {
                if t.kind == 123 || t.kind == 91 { depth += 1; if i+1 < tokens.count && tokens[i+1].kind != 125 && tokens[i+1].kind != 93 { result += newline(depth) } }
                else if t.kind == 44 { result += newline(depth) }
                else if t.kind == 58 { result += " " }
            }
        }
        return result
    }
    private struct ParseFailure: Error {}
    private struct Parser {
        let units: [UInt16]
        var result = JSONDocument()
        var position = 0
        mutating func fail(_ message: String, at offset: Int? = nil, limited: Bool = false) throws -> Never {
            let range = offset.map { NSRange(location:$0,length:$0 < units.count ? 1 : 0) } ?? (position < result.tokens.count ? result.tokens[position].range : NSRange(location:units.count,length:0))
            result.diagnostics.append(.init(range,message)); result.limited = limited; throw ParseFailure()
        }
        mutating func lex() throws {
            var i = 0
            while i < units.count {
                if i.isMultiple(of:1024) { try Task.checkCancellation() }
                let u = units[i], start = i
                if [9,10,13,32].contains(u) { i += 1; continue }
                var kind = u
                if [123,125,91,93,58,44].contains(u) { i += 1 }
                else if u == 34 {
                    kind = 115; i += 1; var closed = false
                    while i < units.count {
                        let c = units[i]; i += 1
                        if c == 34 { closed = true; break }
                        if c < 32 { try fail("字符串含未转义控制字符",at:i-1) }
                        if c == 92 {
                            guard i < units.count else { try fail("字符串转义未完成",at:i) }
                            let escaped = units[i]; i += 1
                            if escaped == 117 {
                                for _ in 0..<4 {
                                    guard i < units.count, (48...57).contains(units[i]) || (65...70).contains(units[i]) || (97...102).contains(units[i]) else { try fail("需要四位十六进制 Unicode 转义",at:i) }; i += 1
                                }
                            } else if ![34,92,47,98,102,110,114,116].contains(escaped) { try fail("无效字符串转义",at:i-1) }
                        }
                    }
                    if !closed { try fail("字符串未闭合",at:start) }
                } else if u == 45 || (48...57).contains(u) {
                    kind = 110
                    if units[i] == 45 { i += 1 }
                    guard i < units.count else { try fail("数字未完成",at:start) }
                    if units[i] == 48 { i += 1; if i < units.count && (48...57).contains(units[i]) { try fail("数字不能有前导零",at:i) } }
                    else { guard (49...57).contains(units[i]) else { try fail("需要数字",at:i) }; while i < units.count && (48...57).contains(units[i]) { i += 1 } }
                    if i < units.count && units[i] == 46 { i += 1; let digits = i; while i < units.count && (48...57).contains(units[i]) { i += 1 }; if i == digits { try fail("小数点后需要数字",at:i) } }
                    if i < units.count && (units[i] == 101 || units[i] == 69) { i += 1; if i < units.count && (units[i] == 43 || units[i] == 45) { i += 1 }; let digits = i; while i < units.count && (48...57).contains(units[i]) { i += 1 }; if i == digits { try fail("指数需要数字",at:i) } }
                } else {
                    kind = 108
                    let word: [UInt16] = u == 116 ? Array("true".utf16) : u == 102 ? Array("false".utf16) : u == 110 ? Array("null".utf16) : []
                    guard !word.isEmpty, i+word.count <= units.count, Array(units[i..<i+word.count]) == word else { try fail("无法识别的 JSON 值",at:i) }; i += word.count
                }
                result.tokens.append(.init(range:NSRange(location:start,length:i-start),kind:kind))
                if result.tokens.count > AnalysisLimits.nodes * 4 { try fail("超过 token 解析限制",at:start,limited:true) }
            }
        }
        mutating func value(depth: Int) throws -> Int {
            try Task.checkCancellation()
            guard depth <= 256 else { try fail("超过 256 层解析限制",limited:true) }
            guard position < result.tokens.count else { try fail("值未完成") }
            guard result.nodes.count < AnalysisLimits.nodes else { try fail("超过节点解析限制",limited:true) }
            let token = result.tokens[position], index = result.nodes.count
            let container = token.kind == 123 || token.kind == 91
            guard container || [115,110,108].contains(token.kind) else { try fail("此处需要 JSON 值") }
            result.nodes.append(.init(kind:token.kind == 123 ? "对象" : token.kind == 91 ? "数组" : "值",range:token.range)); position += 1
            if container {
                if depth == 256 { try fail("超过 256 层解析限制",limited:true) }
                let end: UInt16 = token.kind == 123 ? 125 : 93
                var keys = Set<String>()
                if position < result.tokens.count && result.tokens[position].kind == end { result.nodes[index].range.length = NSMaxRange(result.tokens[position].range)-token.range.location; position += 1; return index }
                while true {
                    var key: NSRange?
                    if token.kind == 123 {
                        guard position < result.tokens.count, result.tokens[position].kind == 115 else { try fail("对象需要字符串键") }
                        key = result.tokens[position].range
                        let raw = String(decoding:units[key!.location..<NSMaxRange(key!)],as:UTF16.self)
                        // Decode only a key for duplicate comparison, never numbers or the document.
                        let decoded = (try? JSONDecoder().decode(String.self,from:Data(raw.utf8))) ?? raw
                        if !keys.insert(decoded).inserted && result.diagnostics.count < 200 { result.diagnostics.append(.init(key!,"重复键，保留全部值",warning:true)) }
                        position += 1
                        guard position < result.tokens.count, result.tokens[position].kind == 58 else { try fail("键后需要冒号") }; position += 1
                    }
                    let child = try value(depth:depth+1); result.nodes[child].keyRange = key; result.nodes[index].children.append(child)
                    guard position < result.tokens.count else { try fail("容器未闭合") }
                    let next = result.tokens[position]; position += 1
                    if next.kind == end { result.nodes[index].range.length = NSMaxRange(next.range)-token.range.location; break }
                    guard next.kind == 44 else { position -= 1; try fail("值后需要逗号或容器结束符") }
                }
            }
            return index
        }
    }
}
