import Foundation
import Darwin
import MeridianCore
import MeridianProbeSupport

enum ProbeFailure: Error { case assertion(String), childTimeout }

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw ProbeFailure.assertion(message) }
}

func milliseconds(_ start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

func statistics(_ values: [Double]) -> [String: Any] {
    guard !values.isEmpty else { return ["samples_ms": [], "sample_count": 0] }
    let sorted = values.sorted()
    func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * p)) - 1))] }
    return ["samples_ms": values, "median_ms": percentile(0.5), "p95_ms": percentile(0.95), "p99_ms": percentile(0.99)]
}

func jsonData(_ value: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
}

@main
struct ProbeMain {
    static func main() async throws {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--crash-child"), args.count > index + 2 {
            try crashChild(database: URL(fileURLWithPath: args[index + 1]), id: UUID(uuidString: args[index + 2])!)
            return
        }
        let repetitions = args.firstIndex(of: "--repetitions").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 20
        guard repetitions > 0, repetitions <= 100 else { throw ProbeFailure.assertion("invalid repetitions") }
        let output = args.firstIndex(of: "--output").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? ".build/probe-results/mechanisms.json"
        let data = try await Task.detached {
            precondition(!Thread.isMainThread)
            let workspace = try ProbeWorkspace()
            defer { try? FileManager.default.removeItem(at: workspace.directory) }
            let storage = try storageReport(workspace: workspace, repetitions: repetitions)
            let search = try searchReport(workspace: workspace, repetitions: repetitions)
            return try jsonData([
                "date_utc": ISO8601DateFormatter().string(from: Date()),
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "repetitions": repetitions, "configuration": "Release required by scripts/probes.sh",
                "storage": storage, "search": search,
                "limitations": ["Synthetic S0 mechanisms, not application durability or physical power-loss proof.",
                                "Cold search rebuilds application snapshots; OS disk caches are not purged.",
                                "No real input-method, GUI latency or minimum-OS claims."]
            ])
        }.value
        let url = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        print("S0 mechanism probes passed; report: \(output)")
    }

    static func crashChild(database: URL, id: UUID) throws {
        let db = try SQLiteConnection(url: database)
        try ProbeWriter.createSchema(db)
        for revision in 1...20 {
            let text = "草稿🙂\(revision)"
            let length = revision == 1 ? 0 : Array("草稿🙂\(revision - 1)".utf16).count
            try ProbeWriter.append(EditOperation(documentID: id, revision: Int64(revision),
                                                 range: NSRange(location: 0, length: length),
                                                 replacement: Array(text.utf16)), to: db)
            FileHandle.standardOutput.write(Data("ACK \(revision)\n".utf8))
        }
        try db.execute("BEGIN IMMEDIATE")
        try db.write("INSERT INTO probe_edits VALUES (?,?,?,?,?)", text: id.uuidString,
                     integers: [21, 0, 0], blob: TextSnapshot(text: "未提交").utf16LE)
        FileHandle.standardOutput.write(Data("IN_TRANSACTION\n".utf8))
        Thread.sleep(forTimeInterval: 30)
    }

    static func readLine(_ pipe: Pipe, deadline: Date) throws -> String {
        var bytes: [UInt8] = []
        let fd = pipe.fileHandleForReading.fileDescriptor
        while Date() < deadline {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready < 0 { if errno == EINTR { continue }; throw ProbeFailure.assertion("child pipe poll") }
            if ready == 0 { continue }
            var byte: UInt8 = 0
            let count = Darwin.read(fd, &byte, 1)
            guard count == 1 else { throw ProbeFailure.assertion("child exited before ACK") }
            if byte == 10 { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(byte)
        }
        throw ProbeFailure.childTimeout
    }

    static func crashRecovery(workspace: ProbeWorkspace) throws -> [String: Any] {
        let id = UUID()
        let path = workspace.directory.appendingPathComponent("crash.sqlite")
        let pipe = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--crash-child", path.path, id.uuidString]
        child.standardOutput = pipe
        try child.run()
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit() }
        }
        let deadline = Date().addingTimeInterval(15)
        for revision in 1...20 { try require(try readLine(pipe, deadline: deadline) == "ACK \(revision)", "ACK sequence") }
        try require(try readLine(pipe, deadline: deadline) == "IN_TRANSACTION", "uncommitted boundary")
        guard kill(child.processIdentifier, SIGKILL) == 0 else { throw ProbeFailure.assertion("owned child kill failed") }
        child.waitUntilExit()
        let db = try SQLiteConnection(url: path)
        let restored = try ProbeWriter.recover(documentID: id, from: db)
        try require(restored.revision == 20 && restored.text == "草稿🙂20", "committed content recovery")
        let integrity = try db.rows("PRAGMA integrity_check")
        try require(integrity == [["ok"]], "database integrity")
        return ["acknowledged_revision": 20, "recovered_revision": restored.revision,
                "uncommitted_revision_absent": true, "integrity_check": "ok", "child_signal": child.terminationStatus]
    }

    static func benchmark(workspace: ProbeWorkspace, whole: Bool, repetition: Int) throws -> [String: Any] {
        let path = workspace.directory.appendingPathComponent("\(whole ? "whole" : "edits")-\(repetition).sqlite")
        let db = try SQLiteConnection(url: path)
        try db.execute("CREATE TABLE snapshots(id TEXT, revision INTEGER, body BLOB); CREATE TABLE increments(id TEXT, revision INTEGER, body BLOB);")
        var body = Data(repeating: 97, count: 1024 * 1024)
        try db.write("INSERT INTO snapshots VALUES (?,?,?)", text: "snapshot", integers: [0], blob: body)
        try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let inserted = Data(repeating: 120, count: 128)
        var samples: [Double] = []
        for revision in 1...100 {
            body.append(inserted)
            let start = DispatchTime.now().uptimeNanoseconds
            try db.execute("BEGIN IMMEDIATE")
            if whole {
                try db.write("UPDATE snapshots SET body=?3 WHERE id=?1 AND revision=?2", text: "snapshot", integers: [0], blob: body)
            } else {
                try db.write("INSERT INTO increments VALUES (?,?,?)", text: "snapshot", integers: [Int64(revision)], blob: inserted)
            }
            try db.execute("COMMIT")
            samples.append(milliseconds(start))
        }
        let size = try FileManager.default.attributesOfItem(atPath: path.path + "-wal")[.size] as! NSNumber
        return ["repetition": repetition, "timing": statistics(samples), "wal_bytes_before_checkpoint": size.int64Value]
    }

    static func storageReport(workspace: ProbeWorkspace, repetitions: Int) throws -> [String: Any] {
        let configuration: [String: String]
        do { configuration = try SQLiteConnection(url: workspace.database).configuration() }
        let crash = try crashRecovery(workspace: workspace)
        var whole: [[String: Any]] = []
        var edits: [[String: Any]] = []
        for repetition in 0..<repetitions {
            whole.append(try benchmark(workspace: workspace, whole: true, repetition: repetition))
            edits.append(try benchmark(workspace: workspace, whole: false, repetition: repetition))
        }
        return ["configuration": configuration, "background_thread": true, "crash_recovery": crash,
                "initial_bytes": 1024 * 1024, "bytes_per_edit": 128, "commits_per_repetition": 100,
                "whole_snapshot": whole, "append_edits": edits]
    }

    static func searchReport(workspace: ProbeWorkspace, repetitions: Int) throws -> [String: Any] {
        let db = try SQLiteConnection(url: workspace.directory.appendingPathComponent("search.sqlite"))
        try ProbeWriter.createSchema(db)
        var snapshots: [TextSnapshot] = []
        let payload = String(repeating: "a", count: 52_415) + "定位🙂%_[]\r\n"
        for _ in 0..<100 {
            let snapshot = TextSnapshot(revision: 1, text: payload)
            snapshots.append(snapshot)
            try ProbeWriter.append(EditOperation(documentID: snapshot.documentID, revision: 1,
                                                 range: NSRange(location: 0,length: 0),replacement: snapshot.codeUnits), to: db)
        }
        var warm: [Double] = [], cold: [Double] = [], first: [Double] = [], noHit: [Double] = []
        for _ in 0..<repetitions {
            var start = DispatchTime.now().uptimeNanoseconds
            let initial = LiteralSearch.find("定位", in: snapshots[0])
            first.append(milliseconds(start))
            try require(initial.count == 1, "first result")
            start = DispatchTime.now().uptimeNanoseconds
            let count = snapshots.reduce(0) { $0 + LiteralSearch.find("定位", in: $1).count }
            warm.append(milliseconds(start))
            try require(count == 100, "warm hits")
            start = DispatchTime.now().uptimeNanoseconds
            var coldCount = 0
            for snapshot in snapshots {
                let recovered = try ProbeWriter.recover(documentID: snapshot.documentID, from: db)
                try require(recovered == snapshot, "cold restoration")
                coldCount += LiteralSearch.find("定位", in: recovered).count
            }
            cold.append(milliseconds(start))
            try require(coldCount == 100, "cold hits")
        }
        let big = TextSnapshot(text: String(repeating: "a", count: 10 * 1024 * 1024))
        let bigSource = big.foundationText
        var cancelledLatencies: [Double] = []
        for _ in 0..<repetitions {
            let flag = SearchCancellation()
            let timer = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) { flag.cancel() }
            let hits = LiteralSearch.find("nonexistent", in: bigSource, documentID: big.documentID, revision: big.revision,
                                          isCancelled: { flag.isCancelled })
            let duration = milliseconds(timer)
            let completedAt = DispatchTime.now().uptimeNanoseconds
            noHit.append(duration)
            // Measure from the actual cancellation request, not from an assumed timer deadline.
            if let requestedAt = flag.cancellationRequestedAt, requestedAt <= completedAt {
                cancelledLatencies.append(Double(completedAt - requestedAt) / 1_000_000)
            }
            try require(hits.isEmpty, "no-hit scan")
        }
        let fixture = TextSnapshot(text: "İ ß é e\u{301} 保存 %_[]🙂\n下一行")
        var semantics: [[String: Any]] = []
        for query in ["i", "İ", "ß", "ss", "é", "e\u{301}", "保", "保存", "%_[]", "🙂", "🙂\n下"] {
            semantics.append(["synthetic_query": query, "ranges_utf16": LiteralSearch.find(query, in: fixture).map { ["location": $0.range.location, "length": $0.range.length] }])
        }
        return ["documents": 100, "total_utf16_bytes": snapshots.reduce(0) { $0 + $1.codeUnits.count * 2 },
                "first_batch": statistics(first), "warm_full_scan": statistics(warm), "cold_restore_and_scan": statistics(cold),
                "no_hit_20MiB_total": statistics(noHit), "cancellation_latency_upper_bound": statistics(cancelledLatencies),
                "unicode_semantics": semantics,
                "limits": "Cancellation is checked cooperatively; one NSString call and snapshot conversion remain non-interruptible."]
    }
}
