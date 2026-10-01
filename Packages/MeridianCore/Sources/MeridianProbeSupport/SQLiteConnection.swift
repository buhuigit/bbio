import Foundation
import CSQLite

public struct SQLiteProbeError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let code: Int32
    public let operation: String
    public var description: String { "SQLite \(operation) failed (code \(code))" }
    public var errorDescription: String? { description }
}

/// Scoped probe connection. Construct, use and destroy on one queue/thread.
public final class SQLiteConnection {
    private var handle: OpaquePointer?
    private let owner: pthread_t = pthread_self()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let code = sqlite3_open_v2(url.path, &handle, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }
            handle = nil
            throw SQLiteProbeError(code: code, operation: "open")
        }
        do {
            try execute("PRAGMA busy_timeout=1000;")
            if !readOnly {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                try execute("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON; PRAGMA busy_timeout=1000; PRAGMA wal_autocheckpoint=0;")
            }
        } catch {
            sqlite3_close(handle)
            handle = nil
            throw error
        }
    }

    deinit {
        precondition(pthread_equal(owner, pthread_self()) != 0)
        if let handle { sqlite3_close(handle) }
    }

    private func checkThread() { precondition(pthread_equal(owner, pthread_self()) != 0) }

    /// Finish WAL cleanup before publishing completion or removing an isolated workspace.
    public func close() throws {
        checkThread()
        guard let handle else { return }
        let code = sqlite3_close(handle)
        guard code == SQLITE_OK else { throw SQLiteProbeError(code: code, operation: "close") }
        self.handle = nil
    }

    public static var runtimeVersion: String { String(cString: sqlite3_libversion()) }

    /// Only constant SQL is accepted by probe callers; content goes through bound methods.
    public func execute(_ sql: String) throws {
        checkThread()
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw SQLiteProbeError(code: code, operation: "execute") }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        checkThread()
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            throw SQLiteProbeError(code: code, operation: "prepare")
        }
        return statement
    }

    private func bind(_ value: String, at index: Int32, to statement: OpaquePointer) throws {
        let code = value.withCString { sqlite3_bind_text(statement, index, $0, -1, Self.transient) }
        guard code == SQLITE_OK else { throw SQLiteProbeError(code: code, operation: "bind text") }
    }

    private func bind(_ value: Data, at index: Int32, to statement: OpaquePointer) throws {
        guard value.count <= Int(Int32.max) else { throw SQLiteProbeError(code: SQLITE_TOOBIG, operation: "bind blob") }
        let code = value.isEmpty ? sqlite3_bind_zeroblob(statement, index, 0) : value.withUnsafeBytes {
            sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(value.count), Self.transient)
        }
        guard code == SQLITE_OK else { throw SQLiteProbeError(code: code, operation: "bind blob") }
    }

    public func write(_ sql: String, text: String = "", integers: [Int64] = [], blob: Data = Data()) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(text, at: 1, to: statement)
        for (i, value) in integers.enumerated() {
            let code = sqlite3_bind_int64(statement, Int32(i + 2), value)
            guard code == SQLITE_OK else { throw SQLiteProbeError(code: code, operation: "bind integer") }
        }
        try bind(blob, at: Int32(integers.count + 2), to: statement)
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else { throw SQLiteProbeError(code: code, operation: "write") }
    }

    public func rows(_ sql: String, text: String? = nil) throws -> [[String]] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        if let text { try bind(text, at: 1, to: statement) }
        var result: [[String]] = []
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            })
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else { throw SQLiteProbeError(code: code, operation: "read") }
        return result
    }

    public func editRows(documentID: String) throws -> [(Int64, Int, Int, Data)] {
        let statement = try prepare("SELECT revision,location,length,inserted FROM probe_edits WHERE doc_id=? ORDER BY revision")
        defer { sqlite3_finalize(statement) }
        try bind(documentID, at: 1, to: statement)
        var rows: [(Int64, Int, Int, Data)] = []
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            let count = Int(sqlite3_column_bytes(statement, 3))
            let blob = sqlite3_column_blob(statement, 3).map { Data(bytes: $0, count: count) } ?? Data()
            rows.append((sqlite3_column_int64(statement, 0), Int(sqlite3_column_int64(statement, 1)),
                         Int(sqlite3_column_int64(statement, 2)), blob))
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else { throw SQLiteProbeError(code: code, operation: "read edits") }
        return rows
    }

    public func configuration() throws -> [String: String] {
        var values: [String: String] = ["runtime": Self.runtimeVersion]
        for key in ["foreign_keys", "journal_mode", "synchronous", "fullfsync", "busy_timeout", "wal_autocheckpoint"] {
            values[key] = try rows("PRAGMA \(key)").first?.first
        }
        return values
    }
}
