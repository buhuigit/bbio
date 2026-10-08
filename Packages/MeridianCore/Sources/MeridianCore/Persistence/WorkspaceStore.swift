import Foundation
import CryptoKit
import CSQLite

public struct DocumentMetadata: Sendable, Equatable {
    public let id: DocumentID
    public let title: String
    public let durableRevision: Int64
    public let closed: Bool
    public let closedAt: Double?
    public let utf16Length: Int
}
public struct RestoredDocument: Sendable {
    public let snapshot: TextSnapshot?
    public let durableRevision: Int64
    public let failure: StoreFailure?
    public var isComplete: Bool { failure == nil && snapshot?.revision == durableRevision }
}
public struct WorkspaceRecovery: Sendable {
    public let wasClean: Bool
    public let documents: [DocumentMetadata]
    public let openTabs: [DocumentID]
    public let active: DocumentID?
    public let activeDocument: RestoredDocument?
    public let integrityFailure: StoreFailure?
}
public struct CommitACK: Sendable, Equatable {
    public let revisions: [DocumentID: Int64]
    public init(_ revisions: [DocumentID: Int64]) { self.revisions = revisions }
}
public enum StoreFault: Sendable {
    case beforeCommit(Int32), afterCommit(Int32), compactionBeforeCommit, backupBeforePublish
}
public struct CheckpointResult: Sendable {
    public let busy: Bool
    public let walPages: Int
    public let checkpointedPages: Int
    public let walBytes: Int64
}
public struct MaintenanceCandidate: Sendable {
    public let documentID: DocumentID
    public let logCount: Int64
    public let logBytes: Int64
    public let lastEditTime: Double
    public let firstEditTime: Double
    public func shouldCompact(at time: Double) -> Bool {
        (logCount >= 1000 || logBytes >= 2 * 1024 * 1024) && (time - lastEditTime >= 2 || time - firstEditTime >= 30)
    }
}

/// Synchronous core; call through StoreWorker outside the main thread in the app.
/// Each operation has a scoped SQLite handle, and serialization spans all connections.
/// The lifetime lock prevents other instances opening this workspace for writing.
public final class WorkspaceStore: @unchecked Sendable {
    public static let schemaVersion = 3
    public let paths: WorkspacePaths
    private let workspaceLock: WorkspaceLock
    private let mutex = NSLock()
    public let recovery: WorkspaceRecovery
    private var recoveryOnly = false
    public var isRecoveryOnly: Bool { mutex.lock(); defer { mutex.unlock() }; return recoveryOnly }

    public init(paths: WorkspacePaths, beginSession: Bool = true, migrationFailure: Bool = false) throws {
        self.paths = paths
        do { try paths.prepare() }
        catch let e as StoreFailure { throw e }
        catch { throw StoreFailure(.permission, operation: "workspace directories") }
        workspaceLock = try WorkspaceLock(paths.root)
        let exists = FileManager.default.fileExists(atPath: paths.database.path)
        var version: Int64 = 0
        if exists {
            let inspect = try StoreDatabase(paths.database, readOnly: true, configure: false)
            version = try inspect.query("PRAGMA user_version")[0][0].integer ?? -1
            guard version <= Int64(Self.schemaVersion), version >= 0 else { throw StoreFailure(.incompatibleVersion, operation: "schema version") }
            if version == 0, !(try inspect.query("SELECT name FROM sqlite_master WHERE type='table'")).isEmpty {
                throw StoreFailure(.incompatibleVersion, operation: "unversioned database")
            }
        }
        if exists && version > 0 && version < Int64(Self.schemaVersion) {
            let target = paths.backups.appendingPathComponent("migration-\(UUID().uuidString).sqlite")
            try Self.copyDatabase(from: paths.database, to: target)
            try Self.validateBackup(target)
        }
        let db = try StoreDatabase(paths.database)
        if version < Int64(Self.schemaVersion) { try db.transaction {
            if version == 0 { try db.execute(Self.schemaV1) }
            if version < 2 {
                try db.execute("ALTER TABLE documents ADD COLUMN durable_sha256 BLOB NOT NULL DEFAULT X'0000000000000000000000000000000000000000000000000000000000000000' CHECK(length(durable_sha256)=32);")
                try db.execute("ALTER TABLE edits ADD COLUMN record_sha256 BLOB NOT NULL DEFAULT X'0000000000000000000000000000000000000000000000000000000000000000' CHECK(length(record_sha256)=32);")
                try db.execute("CREATE INDEX closed_documents ON documents(closed_at); CREATE INDEX edit_age ON edits(created_at);")
                try db.execute("CREATE TABLE commit_receipts(batch_id TEXT PRIMARY KEY, digest BLOB NOT NULL CHECK(length(digest)=32));")
                // Validate legacy content and populate hashes, never repair by skipping records.
                for row in try db.query("SELECT id FROM documents") {
                    guard let id = row[0].text.flatMap(UUID.init(uuidString:)) else { throw StoreFailure(.invalidData, operation: "migration identity") }
                    let restored = try Self.restore(id, db: db, checkDurableHash: false)
                    guard restored.isComplete, let snapshot = restored.snapshot else { throw StoreFailure(.corruption, operation: "migration replay") }
                    try db.write("UPDATE documents SET durable_sha256=? WHERE id=?", [.blob(Self.hash(snapshot.utf16LE)), .text(id.uuidString)])
                }
                for row in try db.query("SELECT doc_id,revision,location_utf16,removed_length_utf16,inserted_utf16 FROM edits") {
                    guard let id = row[0].text.flatMap(UUID.init(uuidString:)), let revision = row[1].integer, let location = row[2].integer, let length = row[3].integer, let blob = row[4].blob else { throw StoreFailure(.corruption, operation: "migration edit") }
                    let edit = EditOperation(documentID: id, revision: revision, range: NSRange(location: Int(location), length: Int(length)), replacement: try TextSnapshot.decodeUTF16LE(blob))
                    try db.write("UPDATE edits SET record_sha256=? WHERE doc_id=? AND revision=?", [.blob(Self.batchDigest([edit])), .text(id.uuidString), .integer(revision)])
                }
                if migrationFailure { throw StoreFailure(.io, operation: "injected migration failure") }
            }
            if version < 3 { try db.execute("ALTER TABLE documents ADD COLUMN language_options_json TEXT NOT NULL DEFAULT '{}';") }
            if migrationFailure { throw StoreFailure(.io, operation:"injected migration failure") }
            try db.execute("PRAGMA user_version=3")
        } }
        let previousClean = try db.query("SELECT last_clean_shutdown FROM workspace_state WHERE id=1")[0][0].integer == 1
        var integrityFailure: StoreFailure?
        if !previousClean {
            if try db.query("PRAGMA quick_check").first?.first?.text != "ok" { integrityFailure = StoreFailure(.corruption, operation: "quick check") }
        }
        let metadata = try Self.metadata(db)
        let tabs = try db.query("SELECT doc_id FROM tabs ORDER BY position,doc_id").compactMap { $0[0].text.flatMap(UUID.init(uuidString:)) }
        let active = try db.query("SELECT active_doc_id FROM workspace_state WHERE id=1")[0][0].text.flatMap(UUID.init(uuidString:))
        let activeDocument = try active.map { try Self.restore($0, db: db) }
        recoveryOnly = integrityFailure != nil || activeDocument?.isComplete == false
        // A damaged session is a recovery view. Do not mutate the corrupt source;
        // healthy sessions are marked dirty durably before an editor can begin.
        if beginSession && !recoveryOnly { try db.transaction { try db.execute("UPDATE workspace_state SET last_clean_shutdown=0 WHERE id=1") } }
        recovery = WorkspaceRecovery(wasClean: previousClean, documents: metadata, openTabs: tabs, active: active,
                                     activeDocument: activeDocument, integrityFailure: integrityFailure)
        try paths.protectDatabaseFiles()
    }

    func withDatabase<T>(readOnly: Bool = false, _ body: (StoreDatabase) throws -> T) throws -> T {
        mutex.lock(); defer { mutex.unlock() }
        guard readOnly || !recoveryOnly else { throw StoreFailure(.corruption, operation: "recovery mode is read only") }
        let db = try StoreDatabase(paths.database, readOnly: readOnly)
        do {
            let result = try body(db)
            try paths.protectDatabaseFiles()
            return result
        } catch let e as StoreFailure {
            if e.kind == .corruption { recoveryOnly = true }
            throw e
        }
        catch let e as TextError { throw StoreFailure(.invalidData, operation: "text \(e)") }
        catch { throw StoreFailure(.io, operation: "workspace operation") }
    }
    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    private static func metadata(_ db: StoreDatabase) throws -> [DocumentMetadata] {
        try db.query("SELECT id,title,durable_revision,closed_at,length(snapshot_utf16)/2 + COALESCE((SELECT SUM(length(inserted_utf16)/2-removed_length_utf16) FROM edits WHERE doc_id=documents.id),0) FROM documents WHERE deleted_at IS NULL ORDER BY created_at,id").map { row in
            guard let id = row[0].text.flatMap(UUID.init(uuidString:)), let title = row[1].text, let revision = row[2].integer else { throw StoreFailure(.invalidData, operation: "metadata") }
            let closedAt: Double?
            if case .real(let time) = row[3] { closedAt = time } else { closedAt = row[3].integer.map(Double.init) }
            return DocumentMetadata(id: id, title: title, durableRevision: revision, closed: row[3] != .null, closedAt: closedAt, utf16Length: Int(row[4].integer ?? 0))
        }
    }
    public func documents() throws -> [DocumentMetadata] { try withDatabase(readOnly: true, Self.metadata) }
    public func createDocument(id: DocumentID = UUID(), title: String = "未命名", codeUnits: [UInt16] = [], time: Double = Date().timeIntervalSince1970) throws -> DocumentID {
        try TextLimits.validateSize(codeUnits.count); try TextLimits.validateParagraphs(codeUnits)
        let data = TextSnapshot(codeUnits: codeUnits).utf16LE
        return try withDatabase { db in
            try db.transaction {
                try db.write("INSERT INTO documents(id,title,language_id,created_at,updated_at,snapshot_utf16,snapshot_sha256,file_encoding,bom_policy,newline_policy,durable_sha256) VALUES(?,?,'text',?,?,?,?,'UTF-8','none','preserve',?)",
                             [.text(id.uuidString), .text(title), .real(time), .real(time), .blob(data), .blob(Self.hash(data)), .blob(Self.hash(data))])
                try db.write("INSERT INTO tabs(doc_id,position,selection_start,selection_length,scroll_anchor_utf16,scroll_offset,wrap_enabled,preview_mode) VALUES(?,(SELECT COALESCE(MAX(position),-1)+1 FROM tabs),0,0,0,0,1,'none')", [.text(id.uuidString)])
                try db.write("UPDATE workspace_state SET active_doc_id=? WHERE id=1", [.text(id.uuidString)])
            }
            return id
        }
    }
    public func restore(_ id: DocumentID) throws -> RestoredDocument {
        try withDatabase(readOnly: true) {
            let result = try Self.restore(id, db: $0)
            if !result.isComplete { recoveryOnly = true }
            return result
        }
    }
    static func restore(_ id: DocumentID, db: StoreDatabase, checkDurableHash: Bool = true) throws -> RestoredDocument {
        let hashColumn = checkDurableHash ? ",durable_sha256" : ""
        guard let row = try db.query("SELECT snapshot_revision,durable_revision,snapshot_utf16,snapshot_sha256\(hashColumn) FROM documents WHERE id=?", [.text(id.uuidString)]).first,
              let revision = row[0].integer, let durable = row[1].integer, let data = row[2].blob, let checksum = row[3].blob else { throw StoreFailure(.invalidData, operation: "document identity") }
        guard Self.hash(data) == checksum, revision >= 0, durable >= revision else {
            return RestoredDocument(snapshot: nil, durableRevision: durable, failure: StoreFailure(.corruption, operation: "snapshot checksum"))
        }
        var snapshot: TextSnapshot
        do { snapshot = TextSnapshot(documentID: id, revision: revision, codeUnits: try TextSnapshot.decodeUTF16LE(data)) }
        catch { return RestoredDocument(snapshot: nil, durableRevision: durable, failure: StoreFailure(.corruption, operation: "snapshot bytes")) }
        let recordColumn = checkDurableHash ? ",record_sha256" : ""
        for edit in try db.query("SELECT revision,location_utf16,removed_length_utf16,inserted_utf16\(recordColumn) FROM edits WHERE doc_id=? AND revision>? ORDER BY revision", [.text(id.uuidString), .integer(revision)]) {
            do {
                guard let r = edit[0].integer, let location = edit[1].integer, let length = edit[2].integer, let blob = edit[3].blob, r <= durable,
                      let l = Int(exactly: location), let n = Int(exactly: length) else { throw TextError.invalidRange }
                let operation = EditOperation(documentID: id, revision: r, range: NSRange(location: l, length: n), replacement: try TextSnapshot.decodeUTF16LE(blob))
                if checkDurableHash && edit[4].blob != Self.batchDigest([operation]) { throw TextError.invalidUnicode }
                try snapshot.apply(operation)
            } catch { return RestoredDocument(snapshot: snapshot, durableRevision: durable, failure: StoreFailure(.corruption, operation: "edit replay")) }
        }
        guard snapshot.revision == durable else { return RestoredDocument(snapshot: snapshot, durableRevision: durable, failure: StoreFailure(.corruption, operation: "durable revision")) }
        if checkDurableHash && row[4].blob != Self.hash(snapshot.utf16LE) {
            // Valid ranges alone cannot prove altered log bytes. Keep only the verified base.
            let base = TextSnapshot(documentID: id, revision: revision, codeUnits: try TextSnapshot.decodeUTF16LE(data))
            return RestoredDocument(snapshot: base, durableRevision: durable, failure: StoreFailure(.corruption, operation: "durable checksum"))
        }
        return RestoredDocument(snapshot: snapshot, durableRevision: durable, failure: nil)
    }
    private static func batchDigest(_ edits: [EditOperation]) -> Data {
        var hasher = SHA256()
        for edit in edits {
            hasher.update(data: Data(edit.documentID.uuidString.utf8))
            for value in [edit.revision, Int64(edit.range.location), Int64(edit.range.length), Int64(edit.replacement.count)] {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { hasher.update(data: Data($0)) }
            }
            hasher.update(data: TextSnapshot(codeUnits: edit.replacement).utf16LE)
        }
        return Data(hasher.finalize())
    }
    @discardableResult public func commit(_ edits: [EditOperation], batchID: UUID = UUID(), time: Double = Date().timeIntervalSince1970, fault: StoreFault? = nil, beforeCommit: (() throws -> Void)? = nil) throws -> CommitACK {
        guard !edits.isEmpty else { return CommitACK([:]) }
        for edit in edits {
            guard edit.revision > 0, edit.range.location >= 0, edit.range.length >= 0,
                  edit.range.location <= TextLimits.maximumCodeUnits,
                  edit.range.length <= TextLimits.maximumCodeUnits - edit.range.location,
                  edit.replacement.count <= TextLimits.maximumEditCodeUnits else {
                throw StoreFailure(.invalidData, operation: "commit edit bounds")
            }
        }
        let digest = Self.batchDigest(edits)
        return try withDatabase { db in
            let ack = try db.transaction {
                if let receipt = try db.query("SELECT digest FROM commit_receipts WHERE batch_id=?", [.text(batchID.uuidString)]).first {
                    guard receipt[0].blob == digest else { throw StoreFailure(.revisionConflict, operation: "batch identity") }
                    let versions = edits.reduce(into: [UUID: Int64]()) { $0[$1.documentID] = max($0[$1.documentID] ?? 0, $1.revision) }
                    for (id, revision) in versions {
                        let recovered = try Self.restore(id, db: db)
                        guard recovered.isComplete, recovered.durableRevision >= revision else { throw StoreFailure(.corruption, operation: "receipt recovery") }
                    }
                    return CommitACK(versions)
                }
                var snapshots: [UUID: TextSnapshot] = [:]
                for edit in edits {
                    if snapshots[edit.documentID] == nil {
                        let restored = try Self.restore(edit.documentID, db: db)
                        guard restored.isComplete, let snapshot = restored.snapshot else { throw StoreFailure(.corruption, operation: "commit recovery") }
                        snapshots[edit.documentID] = snapshot
                    }
                    let id = edit.documentID.uuidString
                    let blob = TextSnapshot(codeUnits: edit.replacement).utf16LE
                    if edit.revision <= snapshots[edit.documentID]!.revision {
                        let prior = try db.query("SELECT location_utf16,removed_length_utf16,inserted_utf16 FROM edits WHERE doc_id=? AND revision=?", [.text(id), .integer(edit.revision)]).first
                        guard prior == [.integer(Int64(edit.range.location)), .integer(Int64(edit.range.length)), .blob(blob)] else { throw StoreFailure(.revisionConflict, operation: "duplicate revision") }
                        continue
                    }
                    try snapshots[edit.documentID]!.apply(edit)
                    // This core accepts raw code units, including intermediate IME states,
                    // but enforces the frozen paragraph budget before persisting a batch.
                    try TextLimits.validateParagraphs(snapshots[edit.documentID]!.codeUnits)
                    try db.write("INSERT INTO edits(doc_id,revision,location_utf16,removed_length_utf16,inserted_utf16,created_at,record_sha256) VALUES(?,?,?,?,?,?,?)", [.text(id), .integer(edit.revision), .integer(Int64(edit.range.location)), .integer(Int64(edit.range.length)), .blob(blob), .real(time), .blob(Self.batchDigest([edit]))])
                }
                for (id, snapshot) in snapshots {
                    try db.write("UPDATE documents SET durable_revision=?,durable_sha256=?,updated_at=? WHERE id=?", [.integer(snapshot.revision), .blob(Self.hash(snapshot.utf16LE)), .real(time), .text(id.uuidString)])
                }
                try db.write("INSERT INTO commit_receipts VALUES(?,?)", [.text(batchID.uuidString), .blob(digest)])
                try beforeCommit?()
                if case .beforeCommit(let code) = fault { throw StoreFailure.sqlite(code, operation: "injected write") }
                return CommitACK(edits.reduce(into: [UUID: Int64]()) { $0[$1.documentID] = max($0[$1.documentID] ?? 0, $1.revision) })
            }
            if case .afterCommit(let code) = fault { throw StoreFailure.sqlite(code, operation: "injected commit result", ambiguous: true) }
            return ack
        }
    }
    /// Safe only after edits ACK. Closing hides a draft; it never deletes its content.
    public func closeDocument(_ id: DocumentID, requiredRevision: Int64, beforeCommit: (() throws -> Void)? = nil) throws {
        try withDatabase { db in try db.transaction {
            guard try db.query("SELECT durable_revision FROM documents WHERE id=?", [.text(id.uuidString)]).first?.first?.integer == requiredRevision else { throw StoreFailure(.revisionConflict, operation: "close pending document") }
            try db.write("DELETE FROM tabs WHERE doc_id=?", [.text(id.uuidString)])
            try db.write("UPDATE documents SET closed_at=? WHERE id=?", [.real(Date().timeIntervalSince1970), .text(id.uuidString)])
            try db.write("UPDATE workspace_state SET active_doc_id=(SELECT doc_id FROM tabs ORDER BY position LIMIT 1) WHERE active_doc_id=?", [.text(id.uuidString)])
            try beforeCommit?()
        } }
    }
    public func activate(_ id: DocumentID, selection: NSRange = NSRange(location: 0, length: 0), scrollAnchor: Int = 0) throws {
        try withDatabase { db in try db.transaction {
            guard try db.query("SELECT id FROM documents WHERE id=? AND deleted_at IS NULL", [.text(id.uuidString)]).count == 1 else { throw StoreFailure(.invalidData, operation: "document is in trash") }
            let restored = try Self.restore(id, db: db)
            guard restored.isComplete, let count = restored.snapshot?.codeUnits.count, selection.location >= 0, selection.length >= 0, scrollAnchor >= 0 else { throw StoreFailure(.invalidData, operation: "tab state") }
            let start = min(selection.location, count), length = min(selection.length, count - start)
            try db.write("INSERT INTO tabs VALUES(?,(SELECT COALESCE(MAX(position),-1)+1 FROM tabs),?,?,?,0,1,'none') ON CONFLICT(doc_id) DO UPDATE SET selection_start=excluded.selection_start,selection_length=excluded.selection_length,scroll_anchor_utf16=excluded.scroll_anchor_utf16", [.text(id.uuidString), .integer(Int64(start)), .integer(Int64(length)), .integer(Int64(min(scrollAnchor, count)))])
            try db.write("UPDATE documents SET closed_at=NULL WHERE id=?", [.text(id.uuidString)])
            try db.write("UPDATE workspace_state SET active_doc_id=? WHERE id=1", [.text(id.uuidString)])
        } }
    }
    public func markClean(requiredRevisions: [DocumentID: Int64]) throws {
        try withDatabase { db in try db.transaction {
            for (id, revision) in requiredRevisions {
                guard try db.query("SELECT durable_revision FROM documents WHERE id=?", [.text(id.uuidString)]).first?.first?.integer == revision else { throw StoreFailure(.revisionConflict, operation: "shutdown pending edits") }
            }
            try db.execute("UPDATE workspace_state SET last_clean_shutdown=1 WHERE id=1")
        } }
    }
    public func diagnostics() throws -> Data {
        try withDatabase(readOnly: true) { db in
            let counts = try db.query("SELECT (SELECT COUNT(*) FROM documents),(SELECT COUNT(*) FROM edits)")[0].compactMap(\.integer)
            return try JSONSerialization.data(withJSONObject: ["schema_version": Self.schemaVersion, "documents": counts[0], "edits": counts[1], "sqlite_version": String(cString: sqlite3_libversion())], options: [.sortedKeys])
        }
    }
    static let schemaV1 = """
    CREATE TABLE documents(
      id TEXT PRIMARY KEY, title TEXT NOT NULL, language_id TEXT NOT NULL,
      created_at REAL NOT NULL, updated_at REAL NOT NULL, closed_at REAL, deleted_at REAL,
      snapshot_revision INTEGER NOT NULL DEFAULT 0 CHECK(snapshot_revision>=0),
      durable_revision INTEGER NOT NULL DEFAULT 0 CHECK(durable_revision>=snapshot_revision),
      snapshot_utf16 BLOB NOT NULL CHECK(length(snapshot_utf16)%2=0 AND length(snapshot_utf16)<=20971520),
      snapshot_sha256 BLOB NOT NULL CHECK(length(snapshot_sha256)=32),
      file_url TEXT, file_identity BLOB, bookmark BLOB,
      file_encoding TEXT NOT NULL, bom_policy TEXT NOT NULL, newline_policy TEXT NOT NULL,
      base_file_sha256 BLOB, file_written_revision INTEGER CHECK(file_written_revision>=0),
      recovery_flags INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE edits(doc_id TEXT NOT NULL REFERENCES documents(id), revision INTEGER NOT NULL CHECK(revision>0),
      location_utf16 INTEGER NOT NULL CHECK(location_utf16>=0), removed_length_utf16 INTEGER NOT NULL CHECK(removed_length_utf16>=0),
      inserted_utf16 BLOB NOT NULL CHECK(length(inserted_utf16)%2=0 AND length(inserted_utf16)<=20971520),
      created_at REAL NOT NULL, PRIMARY KEY(doc_id,revision));
    CREATE TABLE tabs(doc_id TEXT PRIMARY KEY REFERENCES documents(id), position INTEGER NOT NULL CHECK(position>=0),
      selection_start INTEGER NOT NULL CHECK(selection_start>=0), selection_length INTEGER NOT NULL CHECK(selection_length>=0),
      scroll_anchor_utf16 INTEGER NOT NULL CHECK(scroll_anchor_utf16>=0), scroll_offset REAL NOT NULL,
      wrap_enabled INTEGER NOT NULL CHECK(wrap_enabled IN(0,1)), preview_mode TEXT NOT NULL);
    CREATE TABLE workspace_state(id INTEGER PRIMARY KEY CHECK(id=1), active_doc_id TEXT REFERENCES documents(id),
      window_state_json TEXT NOT NULL, last_clean_shutdown INTEGER NOT NULL CHECK(last_clean_shutdown IN(0,1)));
    INSERT INTO workspace_state VALUES(1,NULL,'{}',1);
    """
}
