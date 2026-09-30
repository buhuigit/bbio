import Foundation
import Darwin
import CSQLite

public enum StoreFailureKind: String, Codable, Sendable {
    case busy, full, permission, corruption, io, incompatibleVersion, workspaceLocked, invalidData, revisionConflict, backupBudget, other
}
public struct StoreFailure: Error, Equatable, Sendable, CustomStringConvertible {
    public let kind: StoreFailureKind
    public let code: Int32
    public let operation: String
    public let ambiguousCommit: Bool
    public init(_ kind: StoreFailureKind, code: Int32 = 0, operation: String, ambiguousCommit: Bool = false) {
        self.kind = kind; self.code = code; self.operation = operation; self.ambiguousCommit = ambiguousCommit
    }
    public var description: String { "\(kind.rawValue): \(operation) (\(code))" }
    public static func sqlite(_ code: Int32, operation: String, ambiguous: Bool = false) -> Self {
        let kind: StoreFailureKind
        switch code & 0xff {
        case SQLITE_BUSY, SQLITE_LOCKED: kind = .busy
        case SQLITE_FULL: kind = .full
        case SQLITE_READONLY, SQLITE_PERM, SQLITE_AUTH: kind = .permission
        case SQLITE_CORRUPT, SQLITE_NOTADB: kind = .corruption
        case SQLITE_IOERR, SQLITE_CANTOPEN: kind = .io
        case SQLITE_CONSTRAINT, SQLITE_MISMATCH, SQLITE_TOOBIG: kind = .invalidData
        default: kind = .other
        }
        return Self(kind, code: code, operation: operation, ambiguousCommit: ambiguous)
    }
}

enum SQLValue: Equatable {
    case integer(Int64), real(Double), text(String), blob(Data), null
    var integer: Int64? { if case .integer(let value) = self { value } else { nil } }
    var text: String? { if case .text(let value) = self { value } else { nil } }
    var blob: Data? { if case .blob(let value) = self { value } else { nil } }
}

/// One scoped connection on one thread. WorkspaceStore's exclusive serial worker
/// opens and closes it in the same operation, including reconnection after errors.
final class StoreDatabase {
    let handle: OpaquePointer
    private var closed = false
    private let thread = pthread_self()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(_ url: URL, readOnly: Bool = false, configure: Bool = true) throws {
        var pointer: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        // macOS /var -> /private/var is a normal parent alias. Resolve only
        // the directory; retain the database leaf so NOFOLLOW rejects a DB symlink.
        guard let parent = url.deletingLastPathComponent().path.withCString({ realpath($0, nil) }) else {
            throw StoreFailure(.io, operation: "database directory")
        }
        defer { free(parent) }
        // Foundation normalizes some macOS aliases back to /var. POSIX realpath
        // gives the actual directory spelling required by SQLite NOFOLLOW.
        let canonical = String(cString: parent) + "/" + url.lastPathComponent
        let code = sqlite3_open_v2(canonical, &pointer, flags, nil)
        guard code == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw StoreFailure.sqlite(code, operation: "open")
        }
        handle = pointer
        sqlite3_extended_result_codes(handle, 1)
        do {
            if configure {
                try execute("PRAGMA foreign_keys=ON; PRAGMA busy_timeout=1000;")
                if !readOnly {
                    try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON; PRAGMA wal_autocheckpoint=0;")
                    let expected: [(String, SQLValue)] = [("journal_mode", .text("wal")), ("synchronous", .integer(2)), ("fullfsync", .integer(1)), ("foreign_keys", .integer(1)), ("wal_autocheckpoint", .integer(0)), ("busy_timeout", .integer(1000))]
                    for (key, value) in expected {
                        guard try query("PRAGMA \(key)").first?.first == value else {
                            throw StoreFailure(.invalidData, operation: "configuration")
                        }
                    }
                }
            }
        } catch { sqlite3_close(handle); closed = true; throw error }
    }
    deinit { precondition(pthread_equal(thread, pthread_self()) != 0); if !closed { sqlite3_close(handle) } }
    func close() throws {
        check()
        guard !closed else { return }
        let code = sqlite3_close(handle)
        guard code == SQLITE_OK else { throw StoreFailure.sqlite(code, operation: "close") }
        closed = true
    }
    private func check() { precondition(pthread_equal(thread, pthread_self()) != 0) }
    func execute(_ sql: String) throws {
        check()
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw StoreFailure.sqlite(code, operation: "execute") }
    }
    private func statement(_ sql: String, _ values: [SQLValue]) throws -> OpaquePointer {
        check()
        var stmt: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard code == SQLITE_OK, let stmt else { throw StoreFailure.sqlite(code, operation: "prepare") }
        do {
            guard Int(sqlite3_bind_parameter_count(stmt)) == values.count else { throw StoreFailure(.invalidData, operation: "parameter count") }
            for (i, value) in values.enumerated() {
                let index = Int32(i + 1), bound: Int32
                switch value {
                case .integer(let v): bound = sqlite3_bind_int64(stmt, index, v)
                case .real(let v): bound = sqlite3_bind_double(stmt, index, v)
                case .text(let v):
                    guard v.utf8.count <= Int(Int32.max) else { throw StoreFailure(.invalidData, operation: "text limit") }
                    bound = v.withCString { sqlite3_bind_text(stmt, index, $0, Int32(v.utf8.count), Self.transient) }
                case .blob(let v):
                    guard v.count <= Int(Int32.max) else { throw StoreFailure(.invalidData, operation: "blob limit") }
                    bound = v.isEmpty ? sqlite3_bind_zeroblob(stmt, index, 0) : v.withUnsafeBytes { sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32(v.count), Self.transient) }
                case .null: bound = sqlite3_bind_null(stmt, index)
                }
                guard bound == SQLITE_OK else { throw StoreFailure.sqlite(bound, operation: "bind") }
            }
        } catch { sqlite3_finalize(stmt); throw error }
        return stmt
    }
    func write(_ sql: String, _ values: [SQLValue] = []) throws {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        let code = sqlite3_step(stmt)
        guard code == SQLITE_DONE else { throw StoreFailure.sqlite(code, operation: "write") }
    }
    func query(_ sql: String, _ values: [SQLValue] = []) throws -> [[SQLValue]] {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        var result: [[SQLValue]] = []
        var code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(stmt)).map { i in
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: return .integer(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: return .real(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT:
                    guard let p = sqlite3_column_text(stmt, i) else { return .text("") }
                    return .text(String(decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(stmt, i))), as: UTF8.self))
                case SQLITE_BLOB:
                    guard let p = sqlite3_column_blob(stmt, i) else { return .blob(Data()) }
                    return .blob(Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i))))
                default: return .null
                }
            }); code = sqlite3_step(stmt)
        }
        guard code == SQLITE_DONE else { throw StoreFailure.sqlite(code, operation: "read") }
        return result
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            do { try execute("COMMIT") }
            catch let error as StoreFailure { throw StoreFailure(error.kind, code: error.code, operation: "commit", ambiguousCommit: true) }
            return value
        } catch {
            let original = error
            if sqlite3_get_autocommit(handle) == 0 {
                do { try execute("ROLLBACK") }
                catch { throw StoreFailure(.io, operation: "rollback", ambiguousCommit: true) }
            }
            throw original
        }
    }
}
