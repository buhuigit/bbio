import Foundation

public enum DraftList: Sendable { case retained, trash }
public struct DraftEntry: Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let date: Double
    public let units: Int
}
public struct DraftPage: Sendable {
    public let entries: [DraftEntry]
    public let hasMore: Bool
}
public struct WorkspaceUsage: Sendable {
    public let databaseBytes: Int64
    public let walBytes: Int64
    public let backupBytes: Int64
    public let retainedCount: Int
    public let trashCount: Int
    public let editCount: Int
    public let receiptCount: Int
    public let reclaimableBytes: Int64
}

extension WorkspaceStore {
    /// Fetch only one page of metadata; no document bodies are restored.
    public func draftPage(_ list: DraftList, offset: Int = 0, limit: Int = 50) throws -> DraftPage {
        guard offset >= 0, (1...100).contains(limit) else { throw StoreFailure(.invalidData, operation:"draft page bounds") }
        return try withDatabase(readOnly:true) { db in
            let filter = list == .trash ? "deleted_at IS NOT NULL" : "deleted_at IS NULL AND closed_at IS NOT NULL"
            let date = list == .trash ? "deleted_at" : "closed_at"
            let rows = try db.query("SELECT id,title,\(date),length(snapshot_utf16)/2+COALESCE((SELECT SUM(length(inserted_utf16)/2-removed_length_utf16) FROM edits WHERE doc_id=documents.id),0) FROM documents WHERE \(filter) ORDER BY \(date) DESC,id LIMIT ? OFFSET ?",[.integer(Int64(limit+1)),.integer(Int64(offset))])
            let entries = try rows.prefix(limit).map { row -> DraftEntry in
                guard let id = row[0].text.flatMap(UUID.init(uuidString:)), let title = row[1].text, let units = row[3].integer else { throw StoreFailure(.invalidData,operation:"draft metadata") }
                let time: Double
                if case .real(let value) = row[2] { time = value } else { time = Double(row[2].integer ?? 0) }
                return DraftEntry(id:id,title:title,date:time,units:Int(units))
            }
            return DraftPage(entries:entries,hasMore:rows.count > limit)
        }
    }
    /// A draft must be durably closed first. Moving to trash does not erase text.
    public func trashDocument(_ id: UUID, time: Double = Date().timeIntervalSince1970) throws {
        try withDatabase { db in try db.transaction {
            guard try db.query("SELECT id FROM documents WHERE id=? AND closed_at IS NOT NULL AND deleted_at IS NULL AND NOT EXISTS(SELECT 1 FROM tabs WHERE doc_id=?)",[.text(id.uuidString),.text(id.uuidString)]).count == 1 else { throw StoreFailure(.revisionConflict,operation:"trash requires closed draft") }
            try db.write("UPDATE documents SET deleted_at=? WHERE id=?",[.real(time),.text(id.uuidString)])
        } }
    }
    public func restoreTrash(_ id: UUID) throws {
        try withDatabase { db in try db.transaction {
            guard try db.query("SELECT id FROM documents WHERE id=? AND deleted_at IS NOT NULL",[.text(id.uuidString)]).count == 1 else { throw StoreFailure(.invalidData,operation:"trash identity") }
            try db.write("UPDATE documents SET deleted_at=NULL WHERE id=?",[.text(id.uuidString)])
        } }
    }
    /// Deletes exactly the reviewed IDs, never drafts added to trash afterwards.
    public func emptyTrash(_ ids: [UUID], beforeCommit: (() throws -> Void)? = nil) throws {
        try withDatabase { db in try db.transaction {
            for id in Set(ids) {
                guard try db.query("SELECT id FROM documents WHERE id=? AND deleted_at IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tabs WHERE doc_id=?)",[.text(id.uuidString),.text(id.uuidString)]).count == 1 else { throw StoreFailure(.revisionConflict,operation:"trash changed before deletion") }
                try db.write("DELETE FROM edits WHERE doc_id=?",[.text(id.uuidString)])
                try db.write("DELETE FROM documents WHERE id=?",[.text(id.uuidString)])
            }
            try beforeCommit?()
        } }
    }
    public func usage() throws -> WorkspaceUsage {
        try withDatabase(readOnly:true) { db in
            func size(_ url: URL) throws -> Int64 {
                guard FileManager.default.fileExists(atPath:url.path) else { return 0 }
                return (try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.int64Value ?? 0
            }
            let counts = try db.query("SELECT (SELECT COUNT(*) FROM documents WHERE closed_at IS NOT NULL AND deleted_at IS NULL),(SELECT COUNT(*) FROM documents WHERE deleted_at IS NOT NULL),(SELECT COUNT(*) FROM edits),(SELECT COUNT(*) FROM commit_receipts)")[0]
            let freePages = try db.query("PRAGMA freelist_count")[0][0].integer ?? 0
            let pageSize = try db.query("PRAGMA page_size")[0][0].integer ?? 0
            var backups: Int64 = 0
            for url in try FileManager.default.contentsOfDirectory(at:paths.backups,includingPropertiesForKeys:nil) where url.pathExtension == "sqlite" { backups += try size(url) }
            return WorkspaceUsage(databaseBytes:try size(paths.database),walBytes:try size(URL(fileURLWithPath:paths.database.path+"-wal")),backupBytes:backups,retainedCount:Int(counts[0].integer ?? 0),trashCount:Int(counts[1].integer ?? 0),editCount:Int(counts[2].integer ?? 0),receiptCount:Int(counts[3].integer ?? 0),reclaimableBytes:freePages*pageSize)
        }
    }
    /// Explicit idle cleanup; user drafts and historical backups are retained.
    public func reclaimSpace() throws {
        try withDatabase { db in try db.execute("VACUUM") }
        _ = try checkpoint(truncateWhenIdle:true)
    }
}
extension StoreWorker {
    public func draftPage(_ list: DraftList, offset: Int = 0, limit: Int = 50) async throws -> DraftPage { try await use { try $0.draftPage(list,offset:offset,limit:limit) } }
    public func trashDocument(_ id: UUID) async throws { try await mutate { try $0.trashDocument(id) } }
    public func restoreTrash(_ id: UUID) async throws { try await mutate { try $0.restoreTrash(id) } }
    public func emptyTrash(_ ids: [UUID]) async throws { try await mutate { try $0.emptyTrash(ids) } }
    public func usage() async throws -> WorkspaceUsage { try await use { try $0.usage() } }
    public func reclaimSpace() async throws { try await use { try $0.reclaimSpace() } }
}
