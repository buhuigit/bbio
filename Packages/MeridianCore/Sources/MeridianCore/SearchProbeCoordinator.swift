import Foundation

public final class SearchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var requestedAt: UInt64?
    public init() {}

    public func cancel() { lock.withLock {
        if !cancelled { requestedAt = DispatchTime.now().uptimeNanoseconds }
        cancelled = true
    } }
    public var isCancelled: Bool { lock.withLock { cancelled } }
    public var cancellationRequestedAt: UInt64? { lock.withLock { requestedAt } }
}

public struct ProbeSearchBatch: Sendable {
    public let generation: Int
    public let hits: [SearchHit]
}

/// S0 consistency harness, not the S3 scheduling/streaming service.
@MainActor
public final class SearchProbeCoordinator {
    public private(set) var generation = 0
    private var cancellation = SearchCancellation()
    public init() {}

    public func invalidate() {
        cancellation.cancel()
        generation += 1
    }

    public func request(_ query: String, snapshots: [TextSnapshot]) -> Task<ProbeSearchBatch?, Never> {
        cancellation.cancel()
        cancellation = SearchCancellation()
        generation += 1
        let requestGeneration = generation
        let flag = cancellation
        return Task.detached {
            var hits: [SearchHit] = []
            for snapshot in snapshots {
                guard !flag.isCancelled else { return nil }
                hits += LiteralSearch.find(query, in: snapshot, limit: min(200, 2000 - hits.count),
                                           isCancelled: { flag.isCancelled })
                if hits.count >= 2000 { break }
            }
            guard !flag.isCancelled else { return nil }
            return ProbeSearchBatch(generation: requestGeneration, hits: hits)
        }
    }

    public func accepts(_ result: ProbeSearchBatch) -> Bool { result.generation == generation }

    public static func validRange(_ hit: SearchHit, in snapshot: TextSnapshot, query: String) -> NSRange? {
        guard snapshot.documentID == hit.documentID, snapshot.revision == hit.revision,
              LiteralSearch.find(query, in: snapshot).contains(where: { $0.range == hit.range }) else { return nil }
        return hit.range
    }
}
