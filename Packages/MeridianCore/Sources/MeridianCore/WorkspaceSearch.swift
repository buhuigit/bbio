import Foundation

public struct SearchDocument: Equatable, Sendable {
    public let id: UUID
    public let revision: Int64
    public init(id: UUID, revision: Int64) { self.id = id; self.revision = revision }
}
public struct SearchResult: Equatable, Sendable {
    public let hit: SearchHit
    public let line: Int
    public let snippet: String
    public let generation: Int
}
public struct DocumentSearchResults: Sendable {
    public let document: SearchDocument
    public let results: [SearchResult]
    public let truncated: Bool
}

/// One scanner actor bounds CPU concurrency even when obsolete requests are cancelled.
public actor SearchScanner {
    public init() {}
    public func scan(_ snapshot: TextSnapshot, query: String, sensitive: Bool, limit: Int,
                     generation: Int, cancellation: SearchCancellation) -> DocumentSearchResults {
        let source = snapshot.foundationText
        let hits = LiteralSearch.find(query, in: source, documentID: snapshot.documentID,
                                      revision: snapshot.revision, caseSensitive: sensitive, limit: limit + 1,
                                      isCancelled: { cancellation.isCancelled })
        var position = 0, line = 1
        var results: [SearchResult] = []
        for hit in hits.prefix(limit) {
            if cancellation.isCancelled { break }
            while position < hit.range.location {
                if position.isMultiple(of:4096), cancellation.isCancelled { break }
                let unit = source.character(at: position)
                if unit == 13 { if position + 1 == source.length || source.character(at:position + 1) != 10 { line += 1 } }
                else if unit == 10 { line += 1 }
                position += 1
            }
            if cancellation.isCancelled { break }
            // Bound work even for a match spanning the entire document; expand to composed boundaries.
            let start = max(0,hit.range.location - 80)
            let end = min(source.length,hit.range.location + min(hit.range.length,80) + 80)
            let context = source.rangeOfComposedCharacterSequences(for: NSRange(location:start,length:end-start))
            let text = source.substring(with:context).replacingOccurrences(of:"\r",with:"↵").replacingOccurrences(of:"\n",with:"↵")
            results.append(SearchResult(hit:hit,line:line,snippet:String(text.prefix(120)),generation:generation))
        }
        return DocumentSearchResults(document:SearchDocument(id:snapshot.documentID,revision:snapshot.revision),results:results,truncated:hits.count > limit)
    }
}

/// Main-actor orchestration only; immutable snapshots are scanned off the UI thread.
@MainActor public final class WorkspaceSearch {
    public private(set) var generation = 0
    public private(set) var query = ""
    public private(set) var caseSensitive = false
    public private(set) var batches: [UUID:DocumentSearchResults] = [:]
    public private(set) var pending: Set<UUID> = []
    public private(set) var failed: Set<UUID> = []
    public private(set) var truncated = false
    public private(set) var documents: [SearchDocument] = []
    public var onChange: (() -> Void)?
    private let scanner = SearchScanner()
    private var task: Task<Void,Never>?
    private var flag = SearchCancellation()
    private var run = 0
    private var limits: [UUID:Int] = [:]
    private var totalLimit = 2000
    private var active: UUID?
    private let snapshot: @MainActor (UUID) async throws -> TextSnapshot
    public init(snapshot: @escaping @MainActor (UUID) async throws -> TextSnapshot) { self.snapshot = snapshot }
    public var results: [SearchResult] { documents.flatMap { batches[$0.id]?.results ?? [] } }
    public var isSearching: Bool { !pending.isEmpty }
    public func update(query: String, caseSensitive: Bool, documents: [SearchDocument], active: UUID?) {
        let changed = self.query != query || self.caseSensitive != caseSensitive
        guard changed || self.documents != documents else {
            let prioritize = self.active != active && active.map { pending.contains($0) } == true
            self.active = active
            if prioritize { schedule() }
            return
        }
        if changed {
            generation += 1; batches = [:]; limits = [:]; totalLimit = 2000
        }
        self.query = query; self.caseSensitive = caseSensitive; self.documents = documents; self.active = active
        let versions = Dictionary(uniqueKeysWithValues: documents.map { ($0.id,$0.revision) })
        batches = batches.filter { versions[$0.key] == $0.value.document.revision }
        if batches.values.reduce(0, { $0 + $1.results.count }) >= totalLimit,
           documents.contains(where: { batches[$0.id] == nil }) {
            for document in documents.reversed() where batches[document.id] != nil {
                batches.removeValue(forKey:document.id)
                if batches.values.reduce(0, { $0 + $1.results.count }) <= totalLimit - 200 { break }
            }
        }
        schedule()
    }
    public func loadMore(_ id: UUID) {
        guard documents.contains(where: { $0.id == id }) else { return }
        limits[id] = min(20_000,(limits[id] ?? 200) + 200)
        totalLimit = min(20_000,totalLimit + 200)
        batches.removeValue(forKey:id); schedule(preferred:id)
    }
    public func retry() { schedule() }
    private func schedule(preferred: UUID? = nil) {
        task?.cancel(); flag.cancel(); flag = SearchCancellation(); run += 1
        failed = []; pending = []; truncated = false
        guard !query.isEmpty else { batches = [:]; onChange?(); return }
        let priority = preferred ?? active
        let work = documents.filter { batches[$0.id] == nil }.sorted { $0.id == priority && $1.id != priority }
        pending = Set(work.map(\.id)); onChange?()
        let token = run, generation = generation, query = query, sensitive = caseSensitive, flag = flag
        task = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(150))
            guard let self, !Task.isCancelled, self.run == token else { return }
            for document in work {
                guard !Task.isCancelled, !flag.isCancelled, self.run == token else { return }
                let room = self.totalLimit - self.batches.values.reduce(0) { $0 + $1.results.count }
                if room <= 0 { self.truncated = true; break }
                do {
                    let snapshot = try await self.snapshot(document.id)
                    guard !Task.isCancelled, self.run == token else { return }
                    guard snapshot.revision == document.revision else { self.failed.insert(document.id); self.pending.remove(document.id); continue }
                    let batch = await self.scanner.scan(snapshot,query:query,sensitive:sensitive,
                        limit:min(room,self.limits[document.id] ?? 200),generation:generation,cancellation:flag)
                    guard !Task.isCancelled, self.run == token else { return }
                    self.batches[document.id] = batch
                } catch { guard self.run == token else { return }; self.failed.insert(document.id) }
                self.pending.remove(document.id); self.onChange?()
            }
            guard self.run == token else { return }
            self.pending = []; self.truncated = self.truncated || self.batches.values.contains { $0.truncated }
            self.onChange?()
        }
    }
}

public struct ReplacementPlan: Sendable {
    public let documentID: UUID
    public let baseRevision: Int64
    public let count: Int
    public let range: NSRange
    public let replacement: String
    public let finalUnits: Int
    /// Compose descending, nonoverlapping ranges into one atomic captured edit. This avoids
    /// partially replacing text if an intermediate paragraph would exceed the native limit.
    public static func make(snapshot: TextSnapshot, query: String, replacement: String,
                            sensitive: Bool, selectedRange: NSRange? = nil) throws -> ReplacementPlan {
        let hits: [SearchHit]
        if let selectedRange {
            let source = snapshot.foundationText
            guard !query.isEmpty, selectedRange.location >= 0, selectedRange.length > 0,
                  selectedRange.location <= source.length, selectedRange.length <= source.length-selectedRange.location,
                  source.range(of:query,options:sensitive ? [.literal] : [.literal,.caseInsensitive],range:selectedRange) == selectedRange else { throw TextError.invalidRange }
            hits = [SearchHit(documentID:snapshot.documentID,revision:snapshot.revision,range:selectedRange)]
        } else {
            hits = LiteralSearch.find(query,in:snapshot,caseSensitive:sensitive,limit:100_001)
            guard hits.count <= 100_000 else { throw TextError.resourceLimit }
        }
        guard let first = hits.first, let last = hits.last else { throw TextError.invalidRange }
        let insertedCount = replacement.utf16.count
        let finalUnits = snapshot.codeUnits.count + hits.reduce(0) { $0 + insertedCount - $1.range.length }
        try TextLimits.validateSize(finalUnits)
        let range = NSRange(location:first.range.location,length:NSMaxRange(last.range)-first.range.location)
        let source = snapshot.foundationText
        var pieces: [String] = [], cursor = NSMaxRange(range)
        for hit in hits.reversed() {
            pieces.append(source.substring(with:NSRange(location:NSMaxRange(hit.range),length:cursor-NSMaxRange(hit.range))))
            pieces.append(replacement); cursor = hit.range.location
        }
        let changed = pieces.reversed().joined()
        let full = NSMutableString(string:snapshot.text); full.replaceCharacters(in:range,with:changed)
        try TextLimits.validateParagraphs(Array((full as String).utf16))
        return ReplacementPlan(documentID:snapshot.documentID,baseRevision:snapshot.revision,count:hits.count,range:range,replacement:changed,finalUnits:finalUnits)
    }
}
