import Foundation

public struct TabState: Codable, Equatable, Sendable {
    public var documentID: UUID
    public var selectionStart = 0
    public var selectionLength = 0
    public var scrollAnchor = 0
    public var scrollOffset = 0.0
    public var wrapEnabled = true
    public var language = "text"
    public var languageOptions = LanguageOptions()
    public init(documentID: UUID) { self.documentID = documentID }
}
public struct WorkspacePresentation: Codable, Sendable {
    public var width = 1240.0
    public var height = 800.0
    public var theme = "system"
    public var sidebar = true
    public var inspector = true
    public var fontSize = 14.0
    public var indentWidth = 4
    public var defaultWrap = true
    public var typesEnabled = true
    public var backupBudgetMiB = 512
    public init() {}
    private enum CodingKeys: String, CodingKey { case width,height,theme,sidebar,inspector,fontSize,indentWidth,defaultWrap,typesEnabled,backupBudgetMiB }
    public init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy:CodingKeys.self)
        width = try c.decodeIfPresent(Double.self,forKey:.width) ?? width
        height = try c.decodeIfPresent(Double.self,forKey:.height) ?? height
        theme = try c.decodeIfPresent(String.self,forKey:.theme) ?? theme
        sidebar = try c.decodeIfPresent(Bool.self,forKey:.sidebar) ?? sidebar
        inspector = try c.decodeIfPresent(Bool.self,forKey:.inspector) ?? inspector
        fontSize = min(28,max(10,try c.decodeIfPresent(Double.self,forKey:.fontSize) ?? fontSize))
        indentWidth = min(8,max(1,try c.decodeIfPresent(Int.self,forKey:.indentWidth) ?? indentWidth))
        defaultWrap = try c.decodeIfPresent(Bool.self,forKey:.defaultWrap) ?? defaultWrap
        typesEnabled = try c.decodeIfPresent(Bool.self,forKey:.typesEnabled) ?? typesEnabled
        backupBudgetMiB = min(8192,max(64,try c.decodeIfPresent(Int.self,forKey:.backupBudgetMiB) ?? backupBudgetMiB))
    }
}
extension WorkspaceStore {
    public func tabStates() throws -> [TabState] {
        try withDatabase(readOnly: true) { db in
            try db.query("SELECT t.doc_id,t.selection_start,t.selection_length,t.scroll_anchor_utf16,t.scroll_offset,t.wrap_enabled,d.language_id,d.language_options_json FROM tabs t JOIN documents d ON d.id=t.doc_id ORDER BY position,t.doc_id").map { row in
                guard let id = row[0].text.flatMap(UUID.init(uuidString:)), let start = row[1].integer, let length = row[2].integer, let anchor = row[3].integer else { throw StoreFailure(.invalidData, operation: "tab state") }
                var state = TabState(documentID: id)
                state.selectionStart = Int(start); state.selectionLength = Int(length); state.scrollAnchor = Int(anchor)
                if case .real(let v) = row[4] { state.scrollOffset = v }
                else { state.scrollOffset = Double(row[4].integer ?? 0) }
                state.wrapEnabled = row[5].integer == 1; state.language = row[6].text ?? "text"
                if let text = row[7].text, text != "{}" { state.languageOptions = (try? JSONDecoder().decode(LanguageOptions.self,from:Data(text.utf8))) ?? .init() }
                return state
            }
        }
    }
    public func languageOptions(_ id: UUID) throws -> LanguageOptions {
        try withDatabase(readOnly:true) { db in
            guard let text = try db.query("SELECT language_options_json FROM documents WHERE id=?",[.text(id.uuidString)]).first?.first?.text, text != "{}" else { return .init() }
            return (try? JSONDecoder().decode(LanguageOptions.self,from:Data(text.utf8))) ?? .init()
        }
    }
    public func saveTabs(_ states: [TabState], active: UUID?, presentation: WorkspacePresentation) throws {
        let encoded = String(decoding: try JSONEncoder().encode(presentation), as: UTF8.self)
        try withDatabase { db in try db.transaction {
            for (position, state) in states.enumerated() {
                guard state.selectionStart >= 0, state.selectionLength >= 0, state.scrollAnchor >= 0, state.scrollOffset.isFinite else { throw StoreFailure(.invalidData, operation: "tab coordinates") }
                try db.write("UPDATE tabs SET position=?,selection_start=?,selection_length=?,scroll_anchor_utf16=?,scroll_offset=?,wrap_enabled=? WHERE doc_id=?", [.integer(Int64(position)), .integer(Int64(state.selectionStart)), .integer(Int64(state.selectionLength)), .integer(Int64(state.scrollAnchor)), .real(state.scrollOffset), .integer(state.wrapEnabled ? 1 : 0), .text(state.documentID.uuidString)])
                try db.write("UPDATE documents SET language_id=?,language_options_json=? WHERE id=?", [.text(state.language), .text(String(decoding:try JSONEncoder().encode(state.languageOptions),as:UTF8.self)), .text(state.documentID.uuidString)])
            }
            if let active, !(try db.query("SELECT doc_id FROM tabs WHERE doc_id=?", [.text(active.uuidString)])).isEmpty {
                try db.write("UPDATE workspace_state SET active_doc_id=?,window_state_json=? WHERE id=1", [.text(active.uuidString), .text(encoded)])
            } else { try db.write("UPDATE workspace_state SET active_doc_id=NULL,window_state_json=? WHERE id=1", [.text(encoded)]) }
        } }
    }
    public func presentation() throws -> WorkspacePresentation {
        try withDatabase(readOnly: true) { db in
            guard let text = try db.query("SELECT window_state_json FROM workspace_state WHERE id=1")[0][0].text else { throw StoreFailure(.invalidData, operation: "presentation") }
            if text == "{}" { return WorkspacePresentation() }
            return try JSONDecoder().decode(WorkspacePresentation.self, from: Data(text.utf8))
        }
    }
    public func renameDocument(_ id: UUID, title: String) throws {
        guard !title.isEmpty, title.utf8.count <= 1024 else { throw StoreFailure(.invalidData, operation: "document title") }
        try withDatabase { try $0.write("UPDATE documents SET title=? WHERE id=?", [.text(title), .text(id.uuidString)]) }
    }
    public func fileBinding(_ id: UUID) throws -> FileBinding? {
        try withDatabase(readOnly: true) { db in
            guard let row = try db.query("SELECT file_url,file_identity,base_file_sha256,file_encoding,bom_policy,newline_policy,file_written_revision FROM documents WHERE id=?", [.text(id.uuidString)]).first else { throw StoreFailure(.invalidData, operation: "file binding") }
            guard let path = row[0].text else { return nil }
            guard let identity = row[1].blob, let hash = row[2].blob, let encoding = row[3].text.flatMap(FileEncoding.init(rawValue:)), let revision = row[6].integer else { throw StoreFailure(.invalidData, operation: "file binding fields") }
            return FileBinding(url: URL(fileURLWithPath: path), identity: String(decoding: identity, as: UTF8.self), hash: hash, encoding: encoding, hasBOM: row[4].text == "bom", newline: row[5].text ?? "LF", writtenRevision: revision)
        }
    }
    public func saveFileBinding(_ id: UUID, binding: FileBinding) throws {
        try withDatabase { db in try db.transaction {
            guard try db.query("SELECT durable_revision FROM documents WHERE id=?", [.text(id.uuidString)]).first?.first?.integer.map({ $0 >= binding.writtenRevision }) == true else { throw StoreFailure(.revisionConflict, operation: "file version not durable") }
            try db.write("UPDATE documents SET file_url=?,file_identity=?,base_file_sha256=?,file_encoding=?,bom_policy=?,newline_policy=?,file_written_revision=? WHERE id=?", [.text(binding.url.path), .blob(Data(binding.identity.utf8)), .blob(binding.hash), .text(binding.encoding.rawValue), .text(binding.hasBOM ? "bom" : "none"), .text(binding.newline), .integer(binding.writtenRevision), .text(id.uuidString)])
        } }
    }
}
extension StoreWorker {
    public func languageOptions(_ id: UUID) async throws -> LanguageOptions { try await use { try $0.languageOptions(id) } }
    public func tabStates() async throws -> [TabState] { try await use { try $0.tabStates() } }
    public func documents() async throws -> [DocumentMetadata] { try await use { try $0.documents() } }
    public func presentation() async throws -> WorkspacePresentation { try await use { try $0.presentation() } }
    public func saveTabs(_ states: [TabState], active: UUID?, presentation: WorkspacePresentation) async throws { try await mutate { try $0.saveTabs(states, active: active, presentation: presentation) } }
    public func rename(_ id: UUID, title: String) async throws { try await mutate { try $0.renameDocument(id, title: title) } }
    public func activate(_ id: UUID) async throws { try await mutate { try $0.activate(id) } }
    public func fileBinding(_ id: UUID) async throws -> FileBinding? { try await use { try $0.fileBinding(id) } }
    public func saveFileBinding(_ id: UUID, binding: FileBinding) async throws { try await mutate { try $0.saveFileBinding(id, binding: binding) } }
}
