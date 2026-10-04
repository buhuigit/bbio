import Foundation

public struct CSVField: Sendable {
    public let range: NSRange
    public let quoted: Bool
    public func value(in source: NSString) -> String {
        let raw = source.substring(with:range)
        guard quoted, raw.count >= 2, raw.hasSuffix("\"") else { return raw }
        return String(raw.dropFirst().dropLast()).replacingOccurrences(of:"\"\"",with:"\"")
    }
}
public struct CSVDocument: Sendable {
    public var rows: [[CSVField]] = []
    public var diagnostics: [LanguageDiagnostic] = []
    public var truncated = false
    public var columnCount: Int { rows.map(\.count).max() ?? 0 }
    public static func parse(_ snapshot: TextSnapshot, delimiter: UInt16 = 44, rowLimit: Int = 10_000, columnLimit: Int = 100, unitLimit: Int = 1_048_576) throws -> Self {
        enum State { case start, unquoted, quoted, afterQuote }
        let units = snapshot.codeUnits, delimiter: UInt16 = [44,9,59].contains(delimiter) ? delimiter : 44
        var result = Self(), state = State.start, row: [CSVField] = []
        var start = 0, i = 0, quoted = false, fields = 0, expected: Int?
        func finishField(_ end: Int) {
            if row.count < columnLimit { row.append(.init(range:NSRange(location:start,length:end-start),quoted:quoted)) }
            else { result.truncated = true }
            fields += 1; quoted = false; state = .start
        }
        func finishRow(_ end: Int) {
            if let expected, expected != fields, result.diagnostics.count < 200 { result.diagnostics.append(.init(NSRange(location:row.first?.range.location ?? end,length:0),"列数不一致：此行 \(fields) 列，首行 \(expected) 列",warning:true)) }
            if expected == nil { expected = fields }
            result.rows.append(row); row = []; fields = 0
        }
        while i < units.count {
            if i.isMultiple(of:1024) { try Task.checkCancellation() }
            if i >= unitLimit || result.rows.count >= rowLimit { result.truncated = true; return result }
            let u = units[i]
            if state == .quoted {
                if u == 34 { state = .afterQuote }; i += 1; continue
            }
            if state == .afterQuote && u == 34 { state = .quoted; i += 1; continue }
            if u == delimiter { finishField(i); i += 1; start = i; continue }
            if u == 10 || u == 13 {
                finishField(i); finishRow(i); i += 1
                if u == 13 && i < units.count && units[i] == 10 { i += 1 }; start = i; continue
            }
            switch state {
            case .start: if u == 34 { quoted = true; state = .quoted } else { state = .unquoted }
            case .unquoted: if u == 34 && result.diagnostics.count < 200 { result.diagnostics.append(.init(NSRange(location:i,length:1),"未引用字段中出现引号")) }
            case .afterQuote:
                if result.diagnostics.count < 200 { result.diagnostics.append(.init(NSRange(location:i,length:1),"闭引号后需要分隔符或换行")) }; state = .unquoted
            case .quoted: break
            }
            i += 1
        }
        if state == .quoted { result.diagnostics.append(.init(NSRange(location:start,length:i-start),"引用字段未闭合")) }
        if start < units.count || !row.isEmpty { finishField(i); finishRow(i) }
        return result
    }
}
