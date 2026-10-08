import Foundation
import Darwin
import CryptoKit
import MeridianCore

private func corpus(_ index:Int, units:Int) -> [UInt16] {
    let lines=["中文写作 English e\u{301} 🙂 👩‍💻\r\n", "{\"数字\":9007199254740993,\"emoji\":\"🙂\"}\n", "# 标题中🙂\n- Markdown [link](https://example.com)\n", "名称,数值,备注\r\n中文,00123,\"a,b\"\r\n", "SELECT '中🙂;text', 42; /* comment */\n"]
    let line=Array(lines[index%lines.count].utf16)
    var result=Array("S5_NEEDLE\n".utf16)
    while result.count+line.count <= units { result.append(contentsOf:line) }
    // Keep valid Unicode and short paragraphs without splitting a surrogate.
    if result.count < units { result.append(contentsOf:Array(repeating:32,count:units-result.count)) }
    return result
}
private func now() -> Double { ProcessInfo.processInfo.systemUptime }
private func metric(_ values:[Double]) -> [String:Any] {
    let sorted=values.sorted()
    func p(_ q:Double) -> Double {
        let index = Int(ceil(q * Double(sorted.count))) - 1
        return sorted[min(sorted.count-1,max(0,index))]
    }
    return ["samples_ms":values,"median_ms":p(0.5),"p95_ms":p(0.95),"p99_ms":p(0.99)]
}
@main struct BenchmarkMain {
    static func main() async {
        do {
            let args=CommandLine.arguments
            let output=args.firstIndex(of:"--output").map { URL(fileURLWithPath:args[$0+1]) } ?? URL(fileURLWithPath:".build/probe-results/s5-core-performance.json")
            let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S5-Benchmark-\(UUID())")
            defer { try? FileManager.default.removeItem(at:root) }
            let paths=WorkspacePaths(root:root)
            var ids:[UUID]=[], snapshots:[UUID:TextSnapshot]=[:]
            do {
                let store=try WorkspaceStore(paths:paths)
                for index in 0..<100 {
                    let units=corpus(index,units:52_429), id=try store.createDocument(title:"Corpus \(index)",codeUnits:units)
                    ids.append(id); snapshots[id]=TextSnapshot(documentID:id,codeUnits:units)
                }
                try store.markClean(requiredRevisions:[:])
            }
            var restore:[Double]=[], coldFirst:[Double]=[],coldFull:[Double]=[],warmFirst:[Double]=[],warmFull:[Double]=[]
            let scanner=SearchScanner()
            for _ in 0..<20 {
                let start=now(), store=try WorkspaceStore(paths:paths)
                guard store.recovery.documents.count == 100, store.recovery.activeDocument?.isComplete == true else { throw StoreFailure(.corruption,operation:"benchmark restore") }
                restore.append((now()-start)*1000)
                let searchStart=now(); var count=0
                for (index,id) in ids.enumerated() {
                    let snapshot=try store.restore(id).snapshot!
                    let results=await scanner.scan(snapshot,query:"S5_NEEDLE",sensitive:true,limit:200,generation:1,cancellation:SearchCancellation())
                    count+=results.results.count
                    if index == 0 { coldFirst.append((now()-searchStart)*1000) }
                }
                guard count == 100 else { throw StoreFailure(.invalidData,operation:"cold search count") }
                coldFull.append((now()-searchStart)*1000)
                let warmStart=now(); count=0
                for (index,id) in ids.enumerated() {
                    let results=await scanner.scan(snapshots[id]!,query:"S5_NEEDLE",sensitive:true,limit:200,generation:2,cancellation:SearchCancellation())
                    count+=results.results.count
                    if index == 0 { warmFirst.append((now()-warmStart)*1000) }
                }
                guard count == 100 else { throw StoreFailure(.invalidData,operation:"warm search count") }
                warmFull.append((now()-warmStart)*1000)
                try store.markClean(requiredRevisions:[:])
            }
            let longLine=Array(repeating:UInt16(97),count:524_288)
            do { try TextLimits.validateParagraphs(longLine); throw StoreFailure(.invalidData,operation:"long line accepted") }
            catch TextError.resourceLimit { }
            let worker=StoreWorker(); _ = try await worker.open(paths)
            let active=ids[0]; var revision:Int64=0, ackSamples:[Double]=[]
            for _ in 0..<20 {
                revision+=1
                let edit=EditOperation(documentID:active,revision:revision,range:NSRange(location:0,length:0),replacement:[97])
                let schedulerStart=now()
                // This sample measures worker transaction service time; it excludes debounce.
                let ack=try await worker.commit(SaveBatch(id:UUID(),edits:[edit]))
                guard ack.revisions[active] == revision else { throw StoreFailure(.invalidData,operation:"benchmark ACK") }
                ackSamples.append((now()-schedulerStart)*1000)
            }
            let usage=try await worker.usage(); try await worker.shutdown(requiredRevisions:[active:revision])
            let report:[String:Any]=[
                "scope":"Release core services; excludes AppKit frame latency, UI launch, scheduling debounce, memory footprint and OS page-cache eviction",
                "system":ProcessInfo.processInfo.operatingSystemVersionString,"process_architecture":architecture(),"repeats":20,"seed":20261008,
                "corpus_documents":100,"corpus_utf16_bytes":100*52_429*2,"corpus_sha256":sha(snapshots,ids:ids),"needle_matches":100,
                "core_active_restore":metric(restore),"unloaded_document_search_first":metric(coldFirst),"unloaded_document_search_full":metric(coldFull),"memory_snapshot_search_first":metric(warmFirst),"memory_snapshot_search_full":metric(warmFull),"commit_service_time":metric(ackSamples),
                "one_mib_single_paragraph_rejected":true,"log_count":usage.editCount,"receipt_count":usage.receiptCount,
                "pass_targets":["core_active_restore_p95_lt_1500ms":restore.sorted()[18]<1500,"unloaded_search_full_p95_lt_800ms":coldFull.sorted()[18]<800,"memory_search_full_p95_lt_800ms":warmFull.sorted()[18]<800]
            ]
            try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:output,options:.atomic)
            print("S5 Release core measurements recorded: 20 repetitions, 100 documents / 10 MiB")
        } catch { FileHandle.standardError.write(Data("S5 core benchmark failed: \(error)\n".utf8)); exit(1) }
    }
    private static func architecture() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    private static func sha(_ snapshots:[UUID:TextSnapshot],ids:[UUID]) -> String {
        // Stable content identity independent of randomly assigned document IDs.
        return SHA256.hash(data:ids.reduce(into:Data()) { $0.append(snapshots[$1]!.utf16LE) }).map { String(format:"%02x",$0) }.joined()
    }
}
