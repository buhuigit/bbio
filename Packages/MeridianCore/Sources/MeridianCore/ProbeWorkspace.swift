import Foundation

public struct ProbeWorkspace: Sendable {
    public let directory: URL

    /// S0 never defaults to the future production draft library.
    public init(override: URL? = nil) throws {
        directory = override ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("Meridian-S0-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        // Do not chmod an existing user-selected directory. New SQLite files use 0600 below.
    }

    public var database: URL { directory.appendingPathComponent("probe.sqlite") }
}
