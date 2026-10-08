import Foundation
import os

public struct SaveBatch: Sendable, Equatable {
    public let id: UUID
    public let edits: [EditOperation]
    public init(id: UUID = UUID(), edits: [EditOperation]) { self.id=id; self.edits=edits }
    public var revisions: [DocumentID: Int64] {
        edits.reduce(into: [:]) { $0[$1.documentID] = max($0[$1.documentID] ?? 0, $1.revision) }
    }
}
public struct SaveStatus: Sendable, Equatable {
    public let revision: Int64
    public let persistedRevision: Int64
    public let failure: StoreFailure?
    public var isSaved: Bool { revision == persistedRevision }
}

/// Deterministic state machine. Time is monotonic seconds supplied by the caller.
/// Pending edits remain owned here until an exact batch ACK; all failures retain them.
public struct SaveScheduler: Sendable {
    public static let idleDelay = 0.250
    public static let maximumDelay = 1.000
    public static let immediateBytes = 256 * 1024
    public static let warningBytes = 32 * 1024 * 1024
    public static let maximumPendingBytes = 64 * 1024 * 1024
    private struct Entry: Sendable { let edit: EditOperation; let time: Double; let bytes: Int }
    private var entries: [Entry] = []
    private var current: [DocumentID: Int64] = [:]
    private var persisted: [DocumentID: Int64] = [:]
    public private(set) var inFlight: SaveBatch?
    private var failedBatch: SaveBatch?
    private var retryTime: Double?
    private var failures = 0
    public private(set) var failure: StoreFailure?
    public private(set) var pendingBytes = 0
    private var closing: Set<DocumentID> = []
    public init() {}
    public var backlogDeadline: Double? { entries.first.map { $0.time + 3 } }
    public var pendingCount: Int { entries.count }
    public var hasPending: Bool { !entries.isEmpty }
    public var needsManualRetry: Bool { failure != nil && retryTime == nil && inFlight == nil }
    public var documentIDs: [DocumentID] { Array(current.keys) }
    public mutating func register(_ id: DocumentID, persistedRevision: Int64) throws {
        guard persistedRevision >= 0, current[id] == nil else { throw StoreFailure(.invalidData, operation: "register save state") }
        current[id] = persistedRevision; persisted[id] = persistedRevision
    }
    public func canAccept(replacementCodeUnits: Int) -> Bool {
        replacementCodeUnits >= 0 && replacementCodeUnits <= TextLimits.maximumEditCodeUnits &&
        replacementCodeUnits <= (Self.maximumPendingBytes - pendingBytes - 64) / 2 &&
        pendingBytes < Self.maximumPendingBytes
    }
    public mutating func enqueue(_ edit: EditOperation, at time: Double) throws {
        guard let prior = current[edit.documentID], prior < Int64.max, edit.revision == prior + 1,
              edit.range.location >= 0, edit.range.length >= 0, edit.range.location <= Int.max - edit.range.length,
              time.isFinite, canAccept(replacementCodeUnits: edit.replacement.count), !closing.contains(edit.documentID) else {
            throw StoreFailure(.invalidData, operation: "enqueue edit")
        }
        let bytes = edit.replacement.count * 2 + 64
        entries.append(Entry(edit: edit, time: time, bytes: bytes)); pendingBytes += bytes
        current[edit.documentID] = edit.revision
    }
    public func isBacklogged(at time: Double) -> Bool {
        pendingBytes >= Self.warningBytes || entries.first.map { time - $0.time >= 3 } == true
    }
    public func status(_ id: DocumentID) -> SaveStatus? {
        guard let revision = current[id], let durable = persisted[id] else { return nil }
        return SaveStatus(revision: revision, persistedRevision: durable, failure: revision == durable ? nil : failure)
    }
    public func nextDeadline(at time: Double) -> Double? {
        guard inFlight == nil, let first = entries.first, let last = entries.last else { return nil }
        if failure != nil { return retryTime }
        if pendingBytes >= Self.immediateBytes { return time }
        return min(first.time + Self.maximumDelay, last.time + Self.idleDelay)
    }
    public mutating func takeBatch(at time: Double, force: Bool = false) -> SaveBatch? {
        guard inFlight == nil, !entries.isEmpty, force || nextDeadline(at: time).map({ $0 <= time }) == true else { return nil }
        // The exact failing batch retains its id and bytes across uncertain COMMITs.
        let batch = failedBatch ?? SaveBatch(id: UUID(), edits: entries.map(\.edit))
        inFlight = batch; retryTime = nil
        return batch
    }
    @discardableResult
    public mutating func acknowledge(batchID: UUID, ack: CommitACK, at time: Double) -> Bool {
        guard let batch = inFlight, batch.id == batchID else { return false }
        guard ack.revisions == batch.revisions,
              entries.prefix(batch.edits.count).map(\.edit) == batch.edits else {
            fail(batchID: batchID, error: StoreFailure(.revisionConflict, operation: "invalid ACK"), at: time)
            return false
        }
        for (id, revision) in ack.revisions { persisted[id] = max(persisted[id] ?? 0, revision) }
        let removed = entries.prefix(batch.edits.count).reduce(0) { $0 + $1.bytes }
        entries.removeFirst(batch.edits.count); pendingBytes -= removed
        inFlight = nil; failedBatch = nil; failure = nil; failures = 0; retryTime = nil
        return true
    }
    public mutating func fail(batchID: UUID, error: StoreFailure, at time: Double) {
        guard let batch = inFlight, batch.id == batchID else { return }
        failedBatch = batch; inFlight = nil; failure = error
        let delays: [Double] = [0.25, 0.5, 1, 2, 4]
        let retryable = error.kind == .busy || error.kind == .io || error.kind == .full || error.kind == .permission
        retryTime = retryable && failures < delays.count ? time + delays[failures] : nil
        failures += 1
    }
    public mutating func retry(at time: Double) { guard failure != nil, inFlight == nil else { return }; failures = 0; retryTime = time }
    /// S2 can close metadata only after readyToClose becomes true. Edits then stop.
    public mutating func requestClose(_ id: DocumentID) { if current[id] != nil { closing.insert(id) } }
    public mutating func cancelClose(_ id: DocumentID) { closing.remove(id) }
    public mutating func forgetSavedDocument(_ id: DocumentID) throws {
        guard status(id)?.isSaved == true, !entries.contains(where:{ $0.edit.documentID == id }), inFlight?.revisions[id] == nil else { throw StoreFailure(.revisionConflict,operation:"forget pending document") }
        current.removeValue(forKey:id); persisted.removeValue(forKey:id); closing.remove(id)
    }
    public func readyToClose(_ id: DocumentID) -> Bool { closing.contains(id) && status(id)?.isSaved == true }
    public func allSaved() -> Bool { !hasPending && inFlight == nil && current == persisted }
}

/// One FIFO disk worker, including migration/reconnect, maintenance and shutdown.
/// Its store is never accessed by the UI; no async continuation moves a connection.
public final class StoreWorker: Sendable {
    private final class State: @unchecked Sendable {
        var store: WorkspaceStore?
        var changedSinceBackup = false
        var lastBackupTime = Date().timeIntervalSince1970
        var backupBudgetBytes: Int64 = 512 * 1024 * 1024
    }
    private let state = State()
    private let queue = DispatchQueue(label: "Meridian.WorkspaceStore", qos: .utility)
    private static let signposter = OSSignposter(subsystem:"com.buhuigit.bbio",category:"Persistence")
    public init() {}
    public func open(_ paths: WorkspacePaths) async throws -> WorkspaceRecovery {
        try await submit { state in
            guard state.store == nil else { throw StoreFailure(.invalidData, operation: "worker already open") }
            let store = try WorkspaceStore(paths: paths)
            if let backup = try WorkspaceStore.newestValidBackup(in: paths.backups) {
                state.lastBackupTime = try backup.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970 ?? 0
            } else { state.lastBackupTime = 0 }
            // Conservatively treat retained content as changed after a restart;
            // it is safe to take an extra idle backup, never skip an overdue one.
            state.changedSinceBackup = true
            state.store = store
            return store.recovery
        }
    }
    private func submit<T: Sendable>(_ operation: @escaping @Sendable (State) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [state] in
                do { continuation.resume(returning: try operation(state)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    func use<T: Sendable>(_ operation: @escaping @Sendable (WorkspaceStore) throws -> T) async throws -> T {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData, operation: "worker not open") }
            return try operation(store)
        }
    }
    func mutate<T: Sendable>(_ operation: @escaping @Sendable (WorkspaceStore) throws -> T) async throws -> T {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData,operation:"worker not open") }
            let result = try operation(store); state.changedSinceBackup = true; return result
        }
    }
    public func createDocument(id: UUID = UUID(), title: String = "未命名", codeUnits: [UInt16] = []) async throws -> UUID {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData, operation: "worker not open") }
            let id = try store.createDocument(id: id, title: title, codeUnits: codeUnits)
            state.changedSinceBackup = true
            return id
        }
    }
    public func commit(_ batch: SaveBatch) async throws -> CommitACK {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData, operation: "worker not open") }
            let interval = Self.signposter.beginInterval("Commit edits")
            defer { Self.signposter.endInterval("Commit edits",interval) }
            let ack = try store.commit(batch.edits, batchID: batch.id)
            state.changedSinceBackup = true
            return ack
        }
    }
    public func restore(_ id: UUID) async throws -> RestoredDocument { try await use { try $0.restore(id) } }
    public func closeDocument(_ id: UUID, requiredRevision: Int64) async throws { try await mutate { try $0.closeDocument(id, requiredRevision: requiredRevision) } }
    public func shutdown(requiredRevisions: [UUID: Int64]) async throws {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData, operation: "worker not open") }
            try store.markClean(requiredRevisions: requiredRevisions)
            state.store = nil
        }
    }
    /// Process one candidate then yield the queue. Call again only during idle time.
    public func maintain(at time: Double = Date().timeIntervalSince1970, truncateWhenIdle: Bool = false) async throws -> CheckpointResult {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData, operation: "worker not open") }
            if let candidate = try store.maintenanceCandidates().first(where: { $0.shouldCompact(at: time) }) { try store.compact(candidate.documentID) }
            else if state.changedSinceBackup && time - state.lastBackupTime >= 1800 {
                _ = try store.backup(budgetBytes:state.backupBudgetBytes); state.changedSinceBackup = false; state.lastBackupTime = time
            }
            return try store.checkpoint(truncateWhenIdle: truncateWhenIdle)
        }
    }
    /// Next actionable maintenance deadline, rather than a periodic polling loop.
    public func maintenanceDelay(at time: Double = Date().timeIntervalSince1970) async throws -> Double? {
        try await submit { state in
            guard let store = state.store else { return nil }
            var delays: [Double] = []
            if state.changedSinceBackup { delays.append(max(2.1,state.lastBackupTime + 1800 - time)) }
            for candidate in try store.maintenanceCandidates() where candidate.logCount >= 1000 || candidate.logBytes >= 2 * 1024 * 1024 {
                delays.append(max(2.1,min(candidate.lastEditTime + 2,candidate.firstEditTime + 30) - time))
            }
            return delays.min()
        }
    }
    public func configureBackupBudget(mebibytes: Int) async throws {
        guard (64...8192).contains(mebibytes) else { throw StoreFailure(.invalidData,operation:"backup budget") }
        try await submit { $0.backupBudgetBytes = Int64(mebibytes) * 1024 * 1024 }
    }
    public func backup() async throws -> URL {
        try await submit { state in
            guard let store = state.store else { throw StoreFailure(.invalidData,operation:"worker not open") }
            let result = try store.backup(budgetBytes:state.backupBudgetBytes)
            state.changedSinceBackup = false; state.lastBackupTime = Date().timeIntervalSince1970
            return result
        }
    }
}

/// Main-actor adapter with a single dispatch deadline, no periodic polling. Its
/// status callback also announces stalled queues after 3 seconds while disk is busy.
@MainActor public final class SaveCoordinator {
    public private(set) var scheduler = SaveScheduler()
    private let writer: @Sendable (SaveBatch) async throws -> CommitACK
    private let clock: @Sendable () -> Double
    private var timer: DispatchWorkItem?
    private var warningTimer: DispatchWorkItem?
    private var generation: UInt64 = 0
    private struct Waiter { let targets: [UUID: Int64]; let continuation: CheckedContinuation<Void, any Error>; let timeout: DispatchWorkItem }
    private var waiters: [UUID: Waiter] = [:]
    public var onStateChange: (() -> Void)?
    public init(worker: StoreWorker) {
        writer = { try await worker.commit($0) }
        clock = { ProcessInfo.processInfo.systemUptime }
    }
    public init(clock: @escaping @Sendable () -> Double, writer: @escaping @Sendable (SaveBatch) async throws -> CommitACK) {
        self.clock = clock; self.writer = writer
    }
    public func register(_ id: UUID, persistedRevision: Int64) throws { try scheduler.register(id, persistedRevision: persistedRevision) }
    public func enqueue(_ edit: EditOperation) throws { try scheduler.enqueue(edit, at: clock()); changed() }
    public func canAccept(replacementCodeUnits: Int) -> Bool { scheduler.canAccept(replacementCodeUnits: replacementCodeUnits) }
    public func retry() { scheduler.retry(at: clock()); changed() }
    public func flush() { pump(force: true) }
    public func requestClose(_ id: UUID) { scheduler.requestClose(id); flush() }
    public func cancelClose(_ id: UUID) { scheduler.cancelClose(id); changed() }
    public func forgetSavedDocument(_ id: UUID) throws { try scheduler.forgetSavedDocument(id); changed() }
    public func ensureDurable(_ targets: [UUID: Int64], timeout: Double = 5) async throws {
        if targets.allSatisfy({ (scheduler.status($0.key)?.persistedRevision ?? -1) >= $0.value }) { return }
        let token = UUID()
        try await withCheckedThrowingContinuation { continuation in
            let deadline = DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
                guard let self, let waiter = self.waiters.removeValue(forKey:token) else { return }
                waiter.continuation.resume(throwing:StoreFailure(.busy,operation:"save confirmation deadline"))
            } }
            waiters[token] = Waiter(targets: targets, continuation: continuation,timeout:deadline)
            DispatchQueue.main.asyncAfter(deadline:.now()+max(0.01,timeout),execute:deadline)
            flush()
        }
    }
    private func changed() {
        for (token, waiter) in waiters {
            if waiter.targets.allSatisfy({ (scheduler.status($0.key)?.persistedRevision ?? -1) >= $0.value }) {
                waiters.removeValue(forKey: token); waiter.timeout.cancel(); waiter.continuation.resume()
            } else if let failure = scheduler.failure {
                waiters.removeValue(forKey: token); waiter.timeout.cancel(); waiter.continuation.resume(throwing: failure)
            }
        }
        onStateChange?(); arm()
    }
    private func arm() {
        timer?.cancel(); timer = nil; generation &+= 1
        warningTimer?.cancel(); warningTimer = nil
        let expected = generation
        if let warning = scheduler.backlogDeadline, warning > clock() {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == expected else { return }
                    self.warningTimer = nil; self.onStateChange?()
                }
            }
            warningTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + warning - clock(), execute: work)
        }
        guard let deadline = scheduler.nextDeadline(at: clock()) else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { guard let self, self.generation == expected else { return }; self.timer = nil; self.pump() }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - clock()), execute: work)
    }
    private func pump(force: Bool = false) {
        timer?.cancel(); timer = nil
        guard let batch = scheduler.takeBatch(at: clock(), force: force) else { arm(); return }
        changed()
        Task { [weak self, writer] in
            let result: Result<CommitACK, StoreFailure>
            do { result = .success(try await writer(batch)) }
            catch let error as StoreFailure { result = .failure(error) }
            catch { result = .failure(StoreFailure(.io, operation: "save worker")) }
            guard let self else { return }
            switch result {
            case .success(let ack): self.scheduler.acknowledge(batchID: batch.id, ack: ack, at: self.clock())
            case .failure(let error): self.scheduler.fail(batchID: batch.id, error: error, at: self.clock())
            }
            self.changed()
        }
    }
}
