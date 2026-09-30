import Foundation
import Darwin

public struct WorkspacePaths: Sendable {
    public let root: URL
    public let caches: URL
    public var database: URL { root.appendingPathComponent("workspace.sqlite") }
    public var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }
    public init(root: URL, caches: URL? = nil) { self.root = root; self.caches = caches ?? root.appendingPathComponent("cache") }
    public static func standard(fileManager: FileManager = .default) throws -> Self {
        Self(root: try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Meridian", isDirectory: true),
             caches: try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Meridian", isDirectory: true))
    }
    func prepare() throws {
        for directory in [root, caches, backups] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Self.protect(directory, mode: 0o700)
        }
    }
    static func protect(_ url: URL, mode: Int) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw StoreFailure(.permission, operation: "symbolic workspace path") }
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        let actual = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        guard actual?.intValue == mode else { throw StoreFailure(.permission, operation: "permissions") }
    }
    func protectDatabaseFiles() throws {
        for suffix in ["", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: database.path + suffix)
            if FileManager.default.fileExists(atPath: file.path) { try Self.protect(file, mode: 0o600) }
        }
    }
}

final class WorkspaceLock: @unchecked Sendable {
    private let descriptor: Int32
    init(_ root: URL) throws {
        descriptor = Darwin.open(root.appendingPathComponent("workspace.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw StoreFailure(.permission, operation: "workspace lock") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw StoreFailure(.workspaceLocked, operation: "workspace lock")
        }
        guard fchmod(descriptor, mode_t(0o600)) == 0 else {
            Darwin.close(descriptor); throw StoreFailure(.permission, operation: "lock permissions")
        }
    }
    deinit { flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
}
