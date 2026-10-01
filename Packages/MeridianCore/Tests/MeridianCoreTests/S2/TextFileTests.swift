import Foundation
import XCTest
import Darwin
@testable import MeridianCore

final class TextFileTests: XCTestCase {
    func testStrictCodecsBOMAndMixedNewlinesRoundTrip() throws {
        let units=Array("中🙂e\u{301}\r\nA\rx\n".utf16)
        for encoding in [FileEncoding.utf8,.utf16LE,.utf16BE] {
            for bom in [false,true] {
                let data=try TextFileCodec.encode(units,encoding:encoding,bom:bom)
                let decoded=try TextFileCodec.decode(data,chosenEncoding:encoding)
                XCTAssertEqual(decoded.units,units); XCTAssertEqual(decoded.encoding,encoding); XCTAssertEqual(decoded.bom,bom)
                XCTAssertEqual(try TextFileCodec.encode(decoded.units,encoding:decoded.encoding,bom:decoded.bom),data)
            }
        }
        XCTAssertEqual(TextFileCodec.newline(units),"混合")
        XCTAssertEqual(TextFileCodec.preferredNewline([]),"\n")
        XCTAssertEqual(TextFileCodec.preferredNewline(Array("a\r\nb\r\nc\n".utf16)),"\r\n")
        XCTAssertThrowsError(try TextFileCodec.decode(Data([0xFF])))
        XCTAssertThrowsError(try TextFileCodec.decode(Data([0xFF,0xFE,0,0xD8])))
        XCTAssertThrowsError(try TextFileCodec.decode(Data([0,0,0,1,3])))
        XCTAssertThrowsError(try TextFileCodec.decode(Data(String(repeating:"a",count:4097).utf8)))
        XCTAssertEqual(try TextFileCodec.decode(Data([0xE9]),chosenEncoding:.latin1).units,[233])
        XCTAssertThrowsError(try TextFileCodec.encode(Array("中".utf16),encoding:.latin1,bom:false))
    }
    @MainActor func testFileIdentityConflictAndSaveAsDoNotLoseEitherVersion() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-Files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true); defer { try? FileManager.default.removeItem(at:root) }
        let original=root.appendingPathComponent("text.txt"),copy=root.appendingPathComponent("copy.txt"),access=TextFileAccess()
        let raw=try TextFileCodec.encode(Array("中\r\n🙂".utf16),encoding:.utf16BE,bom:true)
        try raw.write(to:original)
        let read=try await access.read(original)
        let untouched=TextSnapshot(codeUnits:read.codeUnits)
        let noChange=try await access.save(untouched,to:original,expected:read.binding,encoding:.utf16BE,bom:true)
        XCTAssertEqual(try Data(contentsOf:original),raw); XCTAssertEqual(noChange,read.binding)
        var changed=untouched
        try changed.apply(EditOperation(documentID:changed.documentID,revision:1,range:NSRange(location:changed.codeUnits.count,length:0),replacement:Array("!".utf16)))
        let binding=try await access.save(changed,to:original,expected:read.binding,encoding:.utf16BE,bom:true)
        XCTAssertEqual(binding.writtenRevision,1)
        try Data("external".utf8).write(to:original)
        do { _ = try await access.save(changed,to:original,expected:binding,encoding:.utf16BE,bom:true); XCTFail("overwrote external content") }
        catch { XCTAssertEqual(error as? TextFileFailure,.conflict) }
        _ = try await access.save(changed,to:copy,expected:nil)
        XCTAssertEqual(try String(contentsOf:original,encoding:.utf8),"external")
        let copied=try await access.read(copy)
        XCTAssertEqual(copied.codeUnits,changed.codeUnits)
    }
    @MainActor func testSymlinkTargetHardLinksPermissionsAndFinderMetadata() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-S2-Metadata-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true); defer { try? FileManager.default.removeItem(at:root) }
        let target=root.appendingPathComponent("target.txt"),link=root.appendingPathComponent("link.txt"),hard=root.appendingPathComponent("hard.txt"),access=TextFileAccess()
        try Data("a".utf8).write(to:target)
        try FileManager.default.setAttributes([.posixPermissions:0o640],ofItemAtPath:target.path)
        let tag=try PropertyListSerialization.data(fromPropertyList:["Test\n4"],format:.binary,options:0)
        let name="com.apple.metadata:_kMDItemUserTags"
        let tagResult=tag.withUnsafeBytes { setxattr(target.path,name,$0.baseAddress,$0.count,0,0) }
        XCTAssertEqual(tagResult,0)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        let read=try await access.read(link)
        XCTAssertEqual(read.binding.url.resolvingSymlinksInPath(),target.resolvingSymlinksInPath())
        var snapshot=TextSnapshot(codeUnits:read.codeUnits)
        try snapshot.apply(EditOperation(documentID:snapshot.documentID,revision:1,range:NSRange(location:1,length:0),replacement:[98]))
        let written=try await access.save(snapshot,to:read.binding.url,expected:read.binding)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath:link.path)[.type] as? FileAttributeType,.typeSymbolicLink)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:target.path)[.posixPermissions] as? NSNumber)?.intValue,0o640)
        var actual=Data(count:tag.count)
        let actualCount=actual.withUnsafeMutableBytes { getxattr(target.path,name,$0.baseAddress,$0.count,0,0) }
        XCTAssertEqual(actualCount,tag.count); XCTAssertEqual(actual,tag)
        try FileManager.default.linkItem(at:target,to:hard)
        do { _ = try await access.save(snapshot,to:target,expected:written); XCTFail("replaced a hard link") }
        catch { XCTAssertEqual(error as? TextFileFailure,.hardLinks) }
        XCTAssertEqual(try Data(contentsOf:target),try Data(contentsOf:hard))
        try FileManager.default.removeItem(at:hard)
        try snapshot.apply(EditOperation(documentID:snapshot.documentID,revision:2,range:NSRange(location:2,length:0),replacement:[99]))
        try FileManager.default.setAttributes([.posixPermissions:0o400],ofItemAtPath:target.path)
        do { _ = try await access.save(snapshot,to:target,expected:written); XCTFail("claimed a write to readonly file") }
        catch { XCTAssertEqual(error as? TextFileFailure,.permission) }
    }
}
