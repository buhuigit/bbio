import Foundation
import MeridianCore

/// S0 mechanism only: isolated append/replay, no retries, compaction or production guarantees.
public final class ProbeWriter: Sendable {
    private let queue = DispatchQueue(label: "Meridian.S0.SQLite")
    public let database: URL
    private let delay: TimeInterval

    public init(database: URL, delay: TimeInterval = 0) {
        self.database = database
        self.delay = delay
    }

    public func append(_ edit: EditOperation,
                       completion: @escaping @MainActor @Sendable (Result<Int64, SQLiteProbeError>) -> Void) {
        queue.async { [database, delay] in
            precondition(!Thread.isMainThread)
            do {
                let db = try SQLiteConnection(url: database)
                try Self.createSchema(db)
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                try Self.append(edit, to: db)
                // ACK consumers may immediately reopen or delete the temporary database.
                // Do not race their work with this connection's final WAL cleanup.
                try db.close()
                Task { @MainActor in completion(.success(edit.revision)) }
            } catch let error as SQLiteProbeError {
                Task { @MainActor in completion(.failure(error)) }
            } catch {
                Task { @MainActor in completion(.failure(SQLiteProbeError(code: -1, operation: "probe write"))) }
            }
        }
    }

    public static func createSchema(_ db: SQLiteConnection) throws {
        try db.execute("CREATE TABLE IF NOT EXISTS probe_edits(doc_id TEXT NOT NULL, revision INTEGER NOT NULL, location INTEGER NOT NULL, length INTEGER NOT NULL, inserted BLOB NOT NULL, PRIMARY KEY(doc_id,revision))")
    }

    public static func append(_ edit: EditOperation, to db: SQLiteConnection) throws {
        try db.execute("BEGIN IMMEDIATE")
        do {
            let previous = try db.rows("SELECT COALESCE(MAX(revision),0) FROM probe_edits WHERE doc_id=?", text: edit.documentID.uuidString)
            guard previous.first?.first.flatMap(Int64.init) == edit.revision - 1 else {
                throw SQLiteProbeError(code: -2, operation: "revision continuity")
            }
            let inserted = TextSnapshot(codeUnits: edit.replacement).utf16LE
            try db.write("INSERT INTO probe_edits VALUES (?,?,?,?,?)", text: edit.documentID.uuidString,
                         integers: [edit.revision, Int64(edit.range.location), Int64(edit.range.length)], blob: inserted)
            try db.execute("COMMIT")
        } catch {
            // Report rollback failure; this probe never pretends it has retained a retry queue.
            do { try db.execute("ROLLBACK") } catch { throw error }
            throw error
        }
    }

    public static func recover(documentID: UUID, from db: SQLiteConnection) throws -> TextSnapshot {
        var snapshot = TextSnapshot(documentID: documentID, text: "")
        for (revision, location, length, data) in try db.editRows(documentID: documentID.uuidString) {
            try snapshot.apply(EditOperation(documentID: documentID, revision: revision,
                                             range: NSRange(location: location, length: length),
                                             replacement: TextSnapshot.decodeUTF16LE(data)))
        }
        return snapshot
    }
}
