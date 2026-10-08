import Foundation
import Darwin
import MeridianCore

private let documentID = UUID(uuidString: "B0C11A52-9147-4E84-90C9-1A90FD4B46CA")!
private let backgroundID = UUID(uuidString: "B0C11A52-9147-4E84-90C9-1A90FD4B46CB")!
private let phases = ["write-before-commit", "write-after-ack", "compact-before-commit", "compact-after-commit", "backup-during-copy", "backup-after-publish", "close-before-commit", "close-after-commit", "format-before-commit", "format-after-commit", "file-replaced-before-binding-ack"]

private func units(seed: UInt64, revision: Int) -> [UInt16] {
    let values = ["中", "🙂", "e\u{301}", "👩‍💻", "\r\n", "x\ny", "İß"]
    return Array(values[Int((seed &+ UInt64(revision)) % UInt64(values.count))].utf16)
}
private func expected(seed: UInt64, through revision: Int) -> [UInt16] { (1...revision).flatMap { units(seed: seed, revision: $0) } }
private func pause(_ directory: URL) throws {
    try Data("ready".utf8).write(to: directory.appendingPathComponent("ready"), options: .atomic)
    while true { Thread.sleep(forTimeInterval: 0.1) }
}
private func child(_ directory: URL, phase: String, seed: UInt64) async throws {
    let store = try WorkspaceStore(paths: WorkspacePaths(root: directory.appendingPathComponent("workspace")))
    _ = try store.createDocument(id: documentID)
    if phase.hasPrefix("backup") {
        _ = try store.createDocument(id: backgroundID, codeUnits: Array(String(repeating: "xy\n", count: 100_000).utf16))
    }
    var location = 0
    for revision in 1...10 {
        let inserted = units(seed: seed, revision: revision)
        let edit = EditOperation(documentID: documentID, revision: Int64(revision), range: NSRange(location: location, length: 0), replacement: inserted)
        let ack = try store.commit([edit]); guard ack.revisions[documentID] == Int64(revision) else { throw StoreFailure(.invalidData, operation: "child ACK") }
        location += inserted.count
    }
    if phase.hasPrefix("format") {
        _ = try store.createDocument(id:backgroundID,codeUnits:Array("{ \"n\" : 1e400, \"n\": -0 }".utf16))
    }
    switch phase {
    case "write-before-commit":
        try store.commit([EditOperation(documentID: documentID, revision: 11, range: NSRange(location: location, length: 0), replacement: units(seed: seed, revision: 11))], beforeCommit: { try pause(directory) })
    case "write-after-ack":
        try store.commit([EditOperation(documentID: documentID, revision: 11, range: NSRange(location: location, length: 0), replacement: units(seed: seed, revision: 11))])
        try pause(directory)
    case "compact-before-commit": try store.compact(documentID, through: 5, beforeCommit: { try pause(directory) })
    case "compact-after-commit": try store.compact(documentID); try pause(directory)
    case "backup-during-copy": _ = try store.backup(progress: { try pause(directory) })
    case "backup-after-publish": _ = try store.backup(); try pause(directory)
    case "close-before-commit": try store.closeDocument(documentID,requiredRevision:10,beforeCommit:{ try pause(directory) })
    case "close-after-commit": try store.closeDocument(documentID,requiredRevision:10); try pause(directory)
    case "format-before-commit", "format-after-commit":
        let snapshot = try store.restore(backgroundID).snapshot!
        let json = try JSONDocument.parse(snapshot)
        let formatted = json.formatted(snapshot,compact:false)
        let edit = EditOperation(documentID:backgroundID,revision:1,range:NSRange(location:0,length:snapshot.codeUnits.count),replacement:Array(formatted.utf16))
        if phase == "format-before-commit" { try store.commit([edit],beforeCommit:{ try pause(directory) }) }
        else { try store.commit([edit]); try pause(directory) }
    case "file-replaced-before-binding-ack":
        let url=directory.appendingPathComponent("original.txt"), access=TextFileAccess()
        try Data("原文".utf8).write(to:url)
        let read=try await access.read(url); try store.saveFileBinding(documentID,binding:read.binding)
        _ = try await access.save(try store.restore(documentID).snapshot!,to:url,expected:read.binding)
        try pause(directory)
    default: throw StoreFailure(.invalidData, operation: "child phase")
    }
}

@main struct ReliabilityMain {
    static func main() async {
        let args = CommandLine.arguments
        do {
            if args.count == 5 && args[1] == "--child" {
                try await child(URL(fileURLWithPath: args[2]), phase: args[3], seed: UInt64(args[4])!)
                return
            }
            let rounds = args.firstIndex(of: "--rounds").map { Int(args[$0 + 1])! } ?? 100
            let seed = args.firstIndex(of: "--seed").map { UInt64(args[$0 + 1])! } ?? 20260930
            let output = args.firstIndex(of: "--output").map { URL(fileURLWithPath: args[$0 + 1]) } ?? URL(fileURLWithPath: ".build/probe-results/s1-reliability.json")
            guard rounds > 0 && rounds <= 1000 else { throw StoreFailure(.invalidData, operation: "round count") }
            let fm = FileManager.default
            let root = URL(fileURLWithPath: ".build/reliability/\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var order = Array(phases.indices)
            var random = seed, results: [[String: Any]] = []
            for round in 0..<rounds {
                // Seeded shuffling selects crash positions, while each phase-count
                // block guarantees every boundary is exercised in a full matrix run.
                if round.isMultiple(of: phases.count) {
                    for index in stride(from: order.count - 1, through: 1, by: -1) {
                        random = random &* 6364136223846793005 &+ 1442695040888963407
                        order.swapAt(index, Int((random >> 32) % UInt64(index + 1)))
                    }
                }
                random = random &* 6364136223846793005 &+ 1442695040888963407
                let phase = phases[order[round % order.count]]
                let directory = root.appendingPathComponent("round-\(round)", isDirectory: true)
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let process = Process()
                process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                process.arguments = ["--child", directory.path, phase, String(random)]
                process.standardOutput = FileHandle.nullDevice
                let errorURL = directory.appendingPathComponent("child.stderr")
                _ = fm.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let errors = try FileHandle(forWritingTo: errorURL)
                process.standardError = errors
                let start = Date()
                try process.run()
                do {
                    let deadline = Date().addingTimeInterval(15)
                    while !fm.fileExists(atPath: directory.appendingPathComponent("ready").path) {
                        guard process.isRunning, Date() < deadline else { throw StoreFailure(.io, operation: "child readiness") }
                        try await Task.sleep(for:.milliseconds(5))
                    }
                    try await Task.sleep(for:.milliseconds(Int(random % 11)))
                    guard kill(process.processIdentifier, SIGKILL) == 0 else { throw StoreFailure(.io, operation: "owned child kill") }
                    process.waitUntilExit()
                    guard process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGKILL else { throw StoreFailure(.invalidData, operation: "owned child termination") }
                    let revision = phase == "write-after-ack" ? 11 : 10
                    do {
                        let store = try WorkspaceStore(paths: WorkspacePaths(root: directory.appendingPathComponent("workspace")))
                        guard !store.recovery.wasClean, store.recovery.integrityFailure == nil else { throw StoreFailure(.corruption, operation: "unclean recovery") }
                        let restored = try store.restore(documentID)
                        guard restored.isComplete, restored.snapshot?.revision == Int64(revision), restored.snapshot?.codeUnits == expected(seed: random, through: revision) else { throw StoreFailure(.corruption, operation: "kill replay") }
                        if phase.hasPrefix("backup") {
                            guard try store.restore(backgroundID).snapshot?.codeUnits.count == 300_000 else { throw StoreFailure(.corruption, operation: "background recovery") }
                        }
                        if phase.hasPrefix("close") {
                            guard store.recovery.openTabs.contains(documentID) == (phase == "close-before-commit") else { throw StoreFailure(.corruption,operation:"close transaction recovery") }
                        }
                        if phase.hasPrefix("format") {
                            let snapshot=try store.restore(backgroundID).snapshot!
                            guard snapshot.revision == (phase == "format-after-commit" ? 1 : 0), try JSONDocument.parse(snapshot).valid else { throw StoreFailure(.corruption,operation:"format transaction recovery") }
                        }
                        if phase == "file-replaced-before-binding-ack" {
                            let url=directory.appendingPathComponent("original.txt"), access=TextFileAccess()
                            try Data("外部新内容".utf8).write(to:url)
                            do {
                                _ = try await access.save(restored.snapshot!,to:url,expected:store.fileBinding(documentID))
                                throw StoreFailure(.corruption,operation:"overwrote external change")
                            } catch let error as TextFileFailure where error == .conflict { }
                            guard try String(contentsOf:url,encoding:.utf8) == "外部新内容" else { throw StoreFailure(.corruption,operation:"external content preserved") }
                        }
                        // Complete the full lifecycle after the crash, through an independent backup.
                        try store.compact(documentID)
                        _ = try store.checkpoint(truncateWhenIdle: true)
                        let backup = try store.backup()
                        let recoveredPaths = WorkspacePaths(root: directory.appendingPathComponent("restored-backup"))
                        try WorkspaceStore.recoverBackup(backup, into: recoveredPaths)
                        let backupStore = try WorkspaceStore(paths: recoveredPaths)
                        guard try backupStore.restore(documentID).snapshot == restored.snapshot else { throw StoreFailure(.corruption, operation: "independent backup restore") }
                    }
                    results.append(["round": round, "seed": String(random), "phase": phase, "signal": process.terminationStatus, "acknowledged_revision": revision, "restored_revision": revision, "backup_restore_matches": true, "seconds": Date().timeIntervalSince(start)])
                    try errors.close()
                    try fm.removeItem(at: directory)
                } catch {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
                    try errors.close()
                    let report: [String: Any] = ["passed": false, "initial_seed": String(seed), "failed_round": round, "failed_seed": String(random), "phase": phase, "error": String(describing: error), "completed": results, "failure_artifacts": root.lastPathComponent]
                    try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
                    throw error
                }
            }
            try fm.removeItem(at: root)
            let report: [String: Any] = ["passed": true, "rounds": rounds, "initial_seed": String(seed), "sqlite_scope": "system SQLite, WAL FULL/fullfsync; owned subprocess SIGKILL, not physical power loss", "phases": phases, "results": results]
            try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
            print("Reliability passed: \(rounds) isolated crash / replay / compaction / backup rounds, seed=\(seed)")
        } catch {
            // Store failures intentionally exclude paths and document content.
            FileHandle.standardError.write(Data("Reliability failed: \(error)\n".utf8)); exit(1)
        }
    }
}
