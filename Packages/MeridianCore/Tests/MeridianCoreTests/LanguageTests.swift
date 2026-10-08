import XCTest
@testable import MeridianCore

final class LanguageTests: XCTestCase, @unchecked Sendable {
    func testRegistryDefaultsOverrideAndDisable() {
        var options = LanguageOptions()
        XCTAssertEqual(LanguageRegistry.resolve(filename:nil,options:options),.text)
        XCTAssertEqual(LanguageRegistry.resolve(filename:"VALUE.JSON",options:options),.json)
        options.override = .csv
        XCTAssertEqual(LanguageRegistry.resolve(filename:"value.json",options:options),.csv)
        options.enabled = false
        XCTAssertEqual(LanguageRegistry.resolve(filename:"value.json",options:options),.text)
        XCTAssertFalse(LanguageRegistry.descriptor(.sql).capabilities.contains(.format))
    }
    func testJSONLosslessLexemesAndDuplicateKeys() throws {
        let text = #" {"n":9007199254740993,"n":1e400,"minus":-0,"\u006e":2,"s":"\u4e2d\/\n","a":[true,false,null]} "#
        let snapshot = TextSnapshot(text:text), parsed = try JSONDocument.parse(snapshot)
        XCTAssertTrue(parsed.valid); XCTAssertEqual(parsed.diagnostics.filter(\.warning).count,2)
        let original = parsed.tokens.map { snapshot.foundationText.substring(with:$0.range) }
        for compact in [true,false] {
            let formatted = parsed.formatted(snapshot,compact:compact), next = TextSnapshot(text:formatted)
            let result = try JSONDocument.parse(next)
            XCTAssertTrue(result.valid)
            XCTAssertEqual(result.tokens.map { next.foundationText.substring(with:$0.range) },original)
            XCTAssertTrue(formatted.contains("9007199254740993")); XCTAssertTrue(formatted.contains("1e400"))
        }
        XCTAssertEqual(parsed.nodes[0].children.count,6)
    }
    func testJSONRootsInvalidNumbersEscapesAndTruncation() throws {
        for source in ["null","true","false","-0","1e400",#""中🙂""#,"[]","{}"] { XCTAssertTrue(try JSONDocument.parse(.init(text:source)).valid,source) }
        for source in ["", "01", "-", "1.", "1e+", "+1", "NaN", "[1,]", "{\"x\":}", "true false", #""\q""#, #""\u123""#, "[1", "{", "\"a\nb\""] {
            let snapshot = TextSnapshot(text:source), result = try JSONDocument.parse(snapshot)
            XCTAssertFalse(result.valid,source); XCTAssertFalse(result.diagnostics.isEmpty)
            for diagnostic in result.diagnostics { XCTAssertLessThanOrEqual(NSMaxRange(diagnostic.range),snapshot.codeUnits.count) }
        }
    }
    func testJSONDepthLimitsAndLargeArrayRanges() throws {
        XCTAssertTrue(try JSONDocument.parse(.init(text:String(repeating:"[",count:256)+"0"+String(repeating:"]",count:256))).valid)
        let deep = try JSONDocument.parse(.init(text:String(repeating:"[",count:257)+"0"+String(repeating:"]",count:257)))
        XCTAssertTrue(deep.limited); XCTAssertFalse(deep.valid)
        let snapshot = TextSnapshot(text:"["+Array(repeating:"\"中🙂\"",count:450).joined(separator:",")+"]")
        let parsed = try JSONDocument.parse(snapshot)
        XCTAssertEqual(parsed.nodes[0].children.count,450)
        for id in parsed.nodes[0].children { XCTAssertEqual(snapshot.foundationText.substring(with:parsed.nodes[id].range),"\"中🙂\"") }
    }
    func testCSVQuotedFieldsCRLFEmptyTrailingAndLiteralFormula() throws {
        let snapshot = TextSnapshot(text:"a,b,c\r\n\"中,🙂\",\"a\r\nb\",\"say \"\"hi\"\"\"\r\n,=1+2,\r\n")
        let parsed = try CSVDocument.parse(snapshot)
        XCTAssertEqual(parsed.rows.count,3); XCTAssertEqual(parsed.columnCount,3); XCTAssertTrue(parsed.diagnostics.isEmpty)
        XCTAssertEqual(parsed.rows.map { $0.map { $0.value(in:snapshot.foundationText) } },[["a","b","c"],["中,🙂","a\r\nb","say \"hi\""],["","=1+2",""]])
        XCTAssertEqual(try CSVDocument.parse(.init(text:",")).rows[0].count,2)
        XCTAssertEqual(try CSVDocument.parse(.init(text:"\n")).rows.count,1)
        XCTAssertEqual(try CSVDocument.parse(.init(text:"")).rows.count,0)
    }
    func testCSVGeneratedRoundTripsAndLimits() throws {
        let values = ["", "中🙂", "00123", "=SUM(A1)", "x,y", "a\"b", "\r\n", "a;b", "\t"]
        for delimiter: UInt16 in [44,9,59] {
            for seed in 0..<80 {
                var rows: [[String]] = []
                for row in 0..<3 {
                    var fields: [String] = []
                    for column in 0..<5 {
                        let index = (seed + row * 5 + column * 3) % values.count
                        fields.append(values[index])
                    }
                    rows.append(fields)
                }
                let separator = String(UnicodeScalar(delimiter)!)
                let source = rows.map { $0.map { "\""+$0.replacingOccurrences(of:"\"",with:"\"\"")+"\"" }.joined(separator:separator) }.joined(separator:seed%2 == 0 ? "\r\n" : "\n")
                let snapshot = TextSnapshot(text:source), parsed = try CSVDocument.parse(snapshot,delimiter:delimiter)
                XCTAssertEqual(parsed.rows.map { $0.map { $0.value(in:snapshot.foundationText) } },rows)
            }
        }
        XCTAssertTrue(try CSVDocument.parse(.init(text:"a,b,c\n1,2,3\n4,5,6"),rowLimit:1).truncated)
        XCTAssertTrue(try CSVDocument.parse(.init(text:"a,b,c"),columnLimit:2).truncated)
        XCTAssertTrue(try CSVDocument.parse(.init(text:"abc"),unitLimit:1).truncated)
        XCTAssertFalse(try CSVDocument.parse(.init(text:"a,b\n1")).diagnostics.isEmpty)
        XCTAssertFalse(try CSVDocument.parse(.init(text:"\"unfinished")).diagnostics.isEmpty)
        XCTAssertFalse(try CSVDocument.parse(.init(text:"\"a\"x")).diagnostics.isEmpty)
    }
    func testSQLDialectsSemicolonsAndUnclosedInput() throws {
        let source = "SELECT 'a;''b', \"c;d\"; -- ignore;\nSELECT 2 /* ; */;"
        let ansi = try SQLScanner.scan(Array(source.utf16),dialect:.ansi)
        XCTAssertEqual(ansi.separators.count,2); XCTAssertTrue(ansi.diagnostics.isEmpty)
        let pg = try SQLScanner.scan(Array("SELECT $tag$a;b$tag$; /* a /* b */ c */ SELECT 2;".utf16),dialect:.postgresql)
        XCTAssertEqual(pg.separators.count,2); XCTAssertTrue(pg.diagnostics.isEmpty)
        XCTAssertEqual(try SQLScanner.scan(Array("SELECT `a;b`;".utf16),dialect:.mysql).separators.count,1)
        XCTAssertEqual(try SQLScanner.scan(Array("SELECT `a;b`;".utf16),dialect:.ansi).separators.count,2)
        for source in ["SELECT 'x", "/* x", "SELECT $tag$x", "/* a /* b */"] { XCTAssertFalse(try SQLScanner.scan(Array(source.utf16),dialect:.postgresql).diagnostics.isEmpty) }
    }
    func testIncrementalStatePropagationConvergenceAndShiftedSuffix() async throws {
        let id = UUID(); var lexer = IncrementalLexer()
        let original = TextSnapshot(documentID:id,text:"SELECT 1;\n/* start\nSELECT 2;\n*/ SELECT 3;\nSELECT 4;")
        _ = try await lexer.scan(original,language:.sql)
        let changed = TextSnapshot(documentID:id,revision:1,text:"SELECT 1;\n-- start\nSELECT 2;\n*/ SELECT 3;\nSELECT 4;")
        let tokens = try await lexer.scan(changed,language:.sql)
        XCTAssertLessThan(lexer.scannedLines,5)
        var fresh = IncrementalLexer(); let reference = try await fresh.scan(changed,language:.sql)
        XCTAssertEqual(tokens,reference)
        let shifted = TextSnapshot(documentID:id,revision:2,text:"\n"+changed.text)
        let shiftedTokens = try await lexer.scan(shifted,language:.sql)
        XCTAssertEqual(lexer.scannedLines,1)
        let shiftedReference = try await fresh.scan(shifted,language:.sql)
        XCTAssertEqual(shiftedTokens,shiftedReference)
        let md = TextSnapshot(documentID:id,text:"```sql\n# code\n```\n# heading")
        _ = try await lexer.scan(md,language:.markdown)
        let open = TextSnapshot(documentID:id,revision:3,text:"```sql\n# code\n\n# heading")
        let mdTokens = try await lexer.scan(open,language:.markdown)
        XCTAssertFalse(mdTokens.contains { $0.style == .heading })
    }
    func testMarkdownASTUTF16OutlineAndHostileResources() throws {
        let snapshot = TextSnapshot(text:"# 中🙂\n\n<script>alert(1)</script>\n\n![x](file:///etc/passwd)\n[bad](javascript:alert(1))\n[relative](../secret)\n[ok](https://example.com)\n")
        let result = try MarkdownPreview.analyze(snapshot,includeHTML:true)
        XCTAssertEqual(result.outline.first?.title,"中🙂")
        XCTAssertEqual(snapshot.foundationText.substring(with:try XCTUnwrap(result.outline.first?.range)),"# 中🙂")
        let html = try XCTUnwrap(result.html)
        XCTAssertFalse(html.contains("<script>")); XCTAssertFalse(html.contains("href=\"javascript:")); XCTAssertFalse(html.contains("href=\"../")); XCTAssertFalse(html.contains("<img"))
        XCTAssertTrue(html.contains("img-src 'none'")); XCTAssertTrue(html.contains("［图片已阻止］"))
        XCTAssertThrowsError(try MarkdownPreview.analyze(.init(text:String(repeating:"`",count:1025)),includeHTML:true))
    }
    func testAnalysisPlainReducedRevisionAndCancellation() async throws {
        let analyzer = LanguageAnalyzer(), snapshot = TextSnapshot(revision:42,text:String(repeating:"x",count:1025))
        let plain = try await analyzer.analyze(snapshot,language:.text,request:.init(preview:true,outline:true))
        XCTAssertEqual(plain.revision,42); XCTAssertTrue(plain.tokens.isEmpty); XCTAssertNil(plain.notice)
        let reduced = try await analyzer.analyze(snapshot,language:.json,request:.init(preview:true))
        XCTAssertNotNil(reduced.notice); XCTAssertNil(reduced.json)
        do { _ = try await analyzer.format(snapshot,compact:true); XCTFail("reduced formatting") } catch { }
        let task = Task { try Task.checkCancellation(); return try await analyzer.analyze(.init(text:"{}"),language:.json,request:.init()) }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled analysis") } catch is CancellationError { }
    }
    func testVersionTwoUpgradeBacksUpAndRollsBackOnFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S4-Migration-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let paths = WorkspacePaths(root:root); let id: UUID
        do {
            let store = try WorkspaceStore(paths:paths); id = try store.createDocument(title:"旧文稿",codeUnits:Array("中🙂".utf16))
            try store.markClean(requiredRevisions:[id:0])
        }
        do { let db = try StoreDatabase(paths.database); try db.execute("ALTER TABLE documents DROP COLUMN language_options_json; PRAGMA user_version=2;") }
        XCTAssertThrowsError(try WorkspaceStore(paths:paths,migrationFailure:true))
        do { let db = try StoreDatabase(paths.database,readOnly:true); XCTAssertEqual(try db.query("PRAGMA user_version")[0][0].integer,2) }
        do {
            let store = try WorkspaceStore(paths:paths)
            XCTAssertEqual(try store.restore(id).snapshot?.text,"中🙂")
            XCTAssertEqual(try store.languageOptions(id),LanguageOptions())
        }
        let backups = try FileManager.default.contentsOfDirectory(at:paths.backups,includingPropertiesForKeys:nil).filter { $0.pathExtension == "sqlite" }
        XCTAssertFalse(backups.isEmpty)
        for backup in backups { XCTAssertNoThrow(try WorkspaceStore.validateBackup(backup)) }
    }
    func testLanguageSettingsSurviveDatabaseAndCloseReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S4-Settings-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let paths = WorkspacePaths(root:root); let id: UUID
        var options = LanguageOptions(); options.override = .csv; options.delimiter = 59; options.header = true; options.dialect = .postgresql; options.enabled = false
        do {
            let store = try WorkspaceStore(paths:paths); id = try store.createDocument(title:"类型设置")
            var tab = TabState(documentID:id); tab.languageOptions = options
            try store.saveTabs([tab],active:id,presentation:.init())
            try store.closeDocument(id,requiredRevision:0)
            try store.activate(id)
            XCTAssertEqual(try store.languageOptions(id),options)
        }
        let store = try WorkspaceStore(paths:paths)
        XCTAssertEqual(try store.tabStates().first?.languageOptions,options)
    }
}
