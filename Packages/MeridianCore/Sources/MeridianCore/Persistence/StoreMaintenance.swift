import Foundation
import CSQLite
import Darwin

public struct BackupRecoveryCandidate: Sendable {
    public let url: URL
    public let rejectedBackupCount: Int
}

extension WorkspaceStore {
    public static func newestValidBackup(in directory: URL) throws -> BackupRecoveryCandidate? {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "sqlite" && ($0.lastPathComponent.hasPrefix("backup-") || $0.lastPathComponent.hasPrefix("migration-")) }
        var dated: [(URL, Date)] = []
        for file in files { dated.append((file, try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast)) }
        var rejected = 0
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }) {
            do { try validateBackup(file); return BackupRecoveryCandidate(url: file, rejectedBackupCount: rejected) }
            catch let error as StoreFailure where error.kind == .corruption || error.kind == .invalidData || error.kind == .incompatibleVersion { rejected += 1 }
        }
        return nil
    }

    public func maintenanceCandidates() throws -> [MaintenanceCandidate] {
        try withDatabase(readOnly: true) { db in
            try db.query("SELECT doc_id,COUNT(*),SUM(length(inserted_utf16)),MAX(created_at),MIN(created_at) FROM edits GROUP BY doc_id").map { row in
                func number(_ v: SQLValue) -> Double { switch v { case .real(let n): return n; case .integer(let n): return Double(n); default: return 0 } }
                guard let id = row[0].text.flatMap(UUID.init(uuidString:)), let count = row[1].integer, let bytes = row[2].integer else { throw StoreFailure(.invalidData, operation: "maintenance candidate") }
                return MaintenanceCandidate(documentID: id, logCount: count, logBytes: bytes, lastEditTime: number(row[3]), firstEditTime: number(row[4]))
            }
        }
    }
    /// R is an already committed version. Later revisions stay in the log.
    /// Progress is for isolated fault tests or cooperative maintenance cancellation.
    public func compact(_ id: DocumentID, through requested: Int64? = nil, fault: StoreFault? = nil,
                        beforeCommit: (() throws -> Void)? = nil) throws {
        try withDatabase { db in try db.transaction {
            let result = try Self.restore(id, db: db)
            guard result.isComplete, let current = result.snapshot else { throw StoreFailure(.corruption, operation: "compact recovery") }
            let target = requested ?? current.revision
            guard let base = try db.query("SELECT snapshot_revision,snapshot_utf16 FROM documents WHERE id=?", [.text(id.uuidString)]).first,
                  let baseRevision = base[0].integer, let bytes = base[1].blob, target >= baseRevision, target <= current.revision else { throw StoreFailure(.revisionConflict, operation: "compact revision") }
            var snapshot = TextSnapshot(documentID: id, revision: baseRevision, codeUnits: try TextSnapshot.decodeUTF16LE(bytes))
            for row in try db.query("SELECT revision,location_utf16,removed_length_utf16,inserted_utf16 FROM edits WHERE doc_id=? AND revision>? AND revision<=? ORDER BY revision", [.text(id.uuidString), .integer(baseRevision), .integer(target)]) {
                guard let r = row[0].integer, let l = row[1].integer, let n = row[2].integer, let b = row[3].blob else { throw StoreFailure(.corruption, operation: "compact edit") }
                try snapshot.apply(EditOperation(documentID: id, revision: r, range: NSRange(location: Int(l), length: Int(n)), replacement: TextSnapshot.decodeUTF16LE(b)))
            }
            guard snapshot.revision == target else { throw StoreFailure(.corruption, operation: "compact continuity") }
            let data = snapshot.utf16LE
            try db.write("UPDATE documents SET snapshot_revision=?,snapshot_utf16=?,snapshot_sha256=? WHERE id=?", [.integer(target), .blob(data), .blob(Self.hash(data)), .text(id.uuidString)])
            try db.write("DELETE FROM edits WHERE doc_id=? AND revision<=?", [.text(id.uuidString), .integer(target)])
            try beforeCommit?()
            if case .compactionBeforeCommit = fault { throw StoreFailure(.io, operation: "injected compaction") }
        } }
    }
    public func checkpoint(truncateWhenIdle: Bool = false) throws -> CheckpointResult {
        try withDatabase { db in
            var log: Int32 = 0, checkpointed: Int32 = 0
            let code = sqlite3_wal_checkpoint_v2(db.handle, nil, truncateWhenIdle ? SQLITE_CHECKPOINT_TRUNCATE : SQLITE_CHECKPOINT_PASSIVE, &log, &checkpointed)
            guard code == SQLITE_OK || code == SQLITE_BUSY else { throw StoreFailure.sqlite(code, operation: "checkpoint") }
            let wal = URL(fileURLWithPath: paths.database.path + "-wal")
            let bytes: Int64
            if FileManager.default.fileExists(atPath: wal.path) {
                bytes = (try FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? NSNumber)?.int64Value ?? 0
            } else { bytes = 0 }
            return CheckpointResult(busy: code == SQLITE_BUSY, walPages: Int(log), checkpointedPages: Int(checkpointed), walBytes: bytes)
        }
    }
    /// Backup budget pauses creation; it never deletes a sole valid backup to fit.
    public func backup(budgetBytes: Int64 = 512 * 1024 * 1024, retain: Int = 3, fault: StoreFault? = nil,
                       progress: (() throws -> Void)? = nil) throws -> URL {
        guard retain >= 1, budgetBytes > 0 else { throw StoreFailure(.backupBudget, operation: "backup configuration") }
        return try withDatabase { db in
            let fm = FileManager.default
            let existing = try fm.contentsOfDirectory(at: paths.backups, includingPropertiesForKeys: [.fileSizeKey]).filter { $0.lastPathComponent.hasPrefix("backup-") && $0.pathExtension == "sqlite" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            let databaseBytes = (try fm.attributesOfItem(atPath: paths.database.path)[.size] as? NSNumber)?.int64Value ?? 0
            let pages = try db.query("PRAGMA page_count")[0][0].integer ?? 0
            let pageSize = try db.query("PRAGMA page_size")[0][0].integer ?? 0
            let estimate = max(databaseBytes, pages * pageSize)
            var occupied: Int64 = 0
            for file in existing { occupied += Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
            guard estimate <= budgetBytes, occupied <= budgetBytes - estimate else { throw StoreFailure(.backupBudget, operation: "backup space budget") }
            let free = (try fm.attributesOfFileSystem(forPath: paths.root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            guard free > estimate + 16 * 1024 * 1024 else { throw StoreFailure(.full, operation: "backup free space") }
            let stamp = String(format: "%020.0f", Date().timeIntervalSince1970 * 1_000_000)
            let final = paths.backups.appendingPathComponent("backup-\(stamp)-\(UUID().uuidString).sqlite")
            let temporary = paths.backups.appendingPathComponent(".pending-\(UUID().uuidString).sqlite")
            do {
                try Self.copyDatabase(db: db, to: temporary, progress: progress)
                try Self.validateBackup(temporary)
                if case .backupBeforePublish = fault { throw StoreFailure(.io, operation: "injected backup publication") }
                // Never replace a known good file. Both paths are on this protected directory.
                guard Darwin.rename(temporary.path, final.path) == 0 else { throw StoreFailure(.io, operation: "backup publish") }
                try Self.syncDirectory(paths.backups)
                // Only independently validated backups count toward retention. Invalid old
                // artifacts remain for recovery/diagnostics, not as the sole good copy.
                var valid: [URL] = []
                for file in existing {
                    do { try Self.validateBackup(file); valid.append(file) }
                    catch let error as StoreFailure where error.kind == .corruption || error.kind == .incompatibleVersion || error.kind == .invalidData { /* keep the damaged artifact for diagnosis */ }
                }
                valid.append(final)
                for old in valid.dropLast(retain) { try fm.removeItem(at: old) }
                return final
            } catch {
                if fm.fileExists(atPath: temporary.path) {
                    do { try fm.removeItem(at: temporary) }
                    catch { throw StoreFailure(.io, operation: "backup temporary cleanup") }
                }
                throw error
            }
        }
    }
    static func syncDirectory(_ directory: URL) throws {
        let fd = Darwin.open(directory.path, O_RDONLY)
        guard fd >= 0 else { throw StoreFailure(.io, operation: "directory synchronization") }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw StoreFailure(.io, operation: "directory synchronization") }
    }
    static func copyDatabase(from source: URL, to target: URL) throws {
        let db = try StoreDatabase(source, readOnly: true)
        try copyDatabase(db: db, to: target)
    }
    static func copyDatabase(db: StoreDatabase, to target: URL, progress: (() throws -> Void)? = nil) throws {
        guard !FileManager.default.fileExists(atPath: target.path) else { throw StoreFailure(.invalidData, operation: "backup destination exists") }
        let destination = try StoreDatabase(target, configure: false)
        try WorkspacePaths.protect(target, mode: 0o600)
        guard let backup = sqlite3_backup_init(destination.handle, "main", db.handle, "main") else { throw StoreFailure.sqlite(sqlite3_errcode(destination.handle), operation: "backup initialize") }
        var finished = false
        defer { if !finished { sqlite3_backup_finish(backup) } }
        let deadline = Date().addingTimeInterval(5)
        while true {
            let code = sqlite3_backup_step(backup, 32)
            try progress?()
            if code == SQLITE_DONE { break }
            if code == SQLITE_BUSY || code == SQLITE_LOCKED {
                guard Date() < deadline else { throw StoreFailure.sqlite(code, operation: "backup deadline") }
                sqlite3_sleep(10)
            } else if code != SQLITE_OK { throw StoreFailure.sqlite(code, operation: "backup step") }
        }
        let code = sqlite3_backup_finish(backup); finished = true
        guard code == SQLITE_OK else { throw StoreFailure.sqlite(code, operation: "backup finish") }
        // backup copies the source WAL header; refresh the destination journal
        // state before switching to a self-contained rollback-journal file.
        try destination.execute("PRAGMA journal_mode=WAL; PRAGMA journal_mode=DELETE;")
        guard try destination.query("PRAGMA journal_mode")[0][0].text == "delete" else { throw StoreFailure(.invalidData, operation: "backup journal mode") }
        try destination.close()
        // Only this private, closed backup destination is eligible for cleanup.
        // journal_mode=DELETE has checkpointed its content into the main file.
        for suffix in ["-wal", "-shm", "-journal"] {
            let auxiliary = URL(fileURLWithPath: target.path + suffix)
            if FileManager.default.fileExists(atPath: auxiliary.path) { try FileManager.default.removeItem(at: auxiliary) }
        }
        let fd = Darwin.open(target.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw StoreFailure(.io, operation: "backup synchronization") }
        defer { Darwin.close(fd) }
        guard fcntl(fd, F_FULLFSYNC) == 0 else { throw StoreFailure(.io, operation: "backup synchronization") }
    }
    public static func validateBackup(_ url: URL) throws {
        let db = try StoreDatabase(url, readOnly: true)
        guard try db.query("PRAGMA integrity_check").first?.first?.text == "ok" else { throw StoreFailure(.corruption, operation: "backup integrity") }
        let version = try db.query("PRAGMA user_version")[0][0].integer ?? -1
        guard version == 1 || version == Int64(schemaVersion) else { throw StoreFailure(.incompatibleVersion, operation: "backup version") }
        guard try db.query("PRAGMA foreign_key_check").isEmpty,
              try db.query("SELECT id,last_clean_shutdown FROM workspace_state").count == 1 else { throw StoreFailure(.corruption, operation: "backup workspace") }
        _ = try db.query("SELECT doc_id,position,selection_start,selection_length,scroll_anchor_utf16,scroll_offset,wrap_enabled,preview_mode FROM tabs LIMIT 0")
        if version >= 2 { _ = try db.query("SELECT batch_id,digest FROM commit_receipts LIMIT 0") }
        for row in try db.query("SELECT id FROM documents") {
            guard let id = row[0].text.flatMap(UUID.init(uuidString:)) else { throw StoreFailure(.corruption, operation: "backup identity") }
            guard try restore(id, db: db, checkDurableHash: version >= 2).isComplete else { throw StoreFailure(.corruption, operation: "backup replay") }
        }
    }
    /// Recovery writes only to a new workspace; original DB and WAL stay untouched.
    public static func recoverBackup(_ backup: URL, into paths: WorkspacePaths) throws {
        try validateBackup(backup)
        guard !FileManager.default.fileExists(atPath: paths.root.path) else { throw StoreFailure(.invalidData, operation: "recovery destination exists") }
        try paths.prepare()
        let lock = try WorkspaceLock(paths.root)
        defer { withExtendedLifetime(lock) {} }
        try copyDatabase(from: backup, to: paths.database)
        try validateBackup(paths.database)
        try paths.protectDatabaseFiles()
    }
}
