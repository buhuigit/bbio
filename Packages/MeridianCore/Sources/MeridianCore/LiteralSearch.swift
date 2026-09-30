import Foundation

public struct SearchHit: Equatable, Sendable {
    public let documentID: UUID
    public let revision: Int64
    public let range: NSRange
}

/// S0 synchronous mechanism probe. Scheduling, generations and cold recovery follow in S3.
public enum LiteralSearch {
    public static func find(_ query: String, in snapshot: TextSnapshot,
                            caseSensitive: Bool = false, limit: Int = 2000,
                            isCancelled: @Sendable () -> Bool = { false }) -> [SearchHit] {
        guard !query.isEmpty, limit > 0, !isCancelled() else { return [] }
        return find(query, in: snapshot.foundationText, documentID: snapshot.documentID, revision: snapshot.revision,
                    caseSensitive: caseSensitive, limit: limit, isCancelled: isCancelled)
    }

    /// For a thread-confined immutable Foundation snapshot, including the S0 scanner benchmark.
    public static func find(_ query: String, in source: NSString, documentID: UUID, revision: Int64,
                            caseSensitive: Bool = false, limit: Int = 2000,
                            isCancelled: @Sendable () -> Bool = { false }) -> [SearchHit] {
        guard !query.isEmpty, limit > 0, !isCancelled() else { return [] }
        let options: NSString.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        var hits: [SearchHit] = []
        var start = 0
        while start < source.length, hits.count < limit {
            if hits.count.isMultiple(of: 64), isCancelled() { break }
            let range = source.range(of: query, options: options,
                                     range: NSRange(location: start, length: source.length - start))
            guard range.location != NSNotFound, range.length > 0 else { break }
            hits.append(SearchHit(documentID: documentID, revision: revision, range: range))
            start = range.location + range.length
        }
        return hits
    }
}
