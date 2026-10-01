import Foundation
import CryptoKit
import Darwin

public enum FileEncoding: String, Codable, CaseIterable, Sendable {
    case utf8, utf16LE, utf16BE, latin1
    public var label: String { switch self { case .utf8: return "UTF-8"; case .utf16LE: return "UTF-16LE"; case .utf16BE: return "UTF-16BE"; case .latin1: return "ISO-8859-1" } }
}
public enum TextFileFailure: String, Error, Sendable {
    case encodingRequired, binary, limit, unrepresentable, conflict, missing, permission, io, hardLinks, destinationExists, metadata
}
public struct FileBinding: Codable, Equatable, Sendable {
    public let url: URL
    public let identity: String
    public let hash: Data
    public let encoding: FileEncoding
    public let hasBOM: Bool
    public let newline: String
    public let writtenRevision: Int64
    public init(url: URL, identity: String, hash: Data, encoding: FileEncoding, hasBOM: Bool, newline: String, writtenRevision: Int64) {
        self.url = url; self.identity = identity; self.hash = hash; self.encoding = encoding; self.hasBOM = hasBOM; self.newline = newline; self.writtenRevision = writtenRevision
    }
}
public struct ImportedText: Sendable {
    public let codeUnits: [UInt16]
    public let binding: FileBinding
}
public enum TextFileCodec {
    public static let maximumFileBytes = 40 * 1024 * 1024
    public static func decode(_ data: Data, chosenEncoding: FileEncoding? = nil) throws -> (units: [UInt16], encoding: FileEncoding, bom: Bool) {
        guard data.count <= maximumFileBytes else { throw TextFileFailure.limit }
        let prefix = Array(data.prefix(3))
        var bytes = data, bom = false
        let encoding: FileEncoding
        if prefix.starts(with: [0xEF,0xBB,0xBF]) { encoding = .utf8; bytes.removeFirst(3); bom = true }
        else if prefix.starts(with: [0xFF,0xFE]) { encoding = .utf16LE; bytes.removeFirst(2); bom = true }
        else if prefix.starts(with: [0xFE,0xFF]) { encoding = .utf16BE; bytes.removeFirst(2); bom = true }
        else { encoding = chosenEncoding ?? .utf8 }
        let units: [UInt16]
        switch encoding {
        case .utf8:
            guard let text = String(data: bytes, encoding: .utf8) else { throw TextFileFailure.encodingRequired }
            units = Array(text.utf16)
        case .latin1: units = bytes.map(UInt16.init)
        case .utf16LE, .utf16BE:
            guard bytes.count.isMultiple(of: 2) else { throw TextFileFailure.encodingRequired }
            if encoding == .utf16BE {
                var little = Data(count: bytes.count)
                for i in stride(from: 0, to: bytes.count, by: 2) { little[i] = bytes[bytes.startIndex + i + 1]; little[i + 1] = bytes[bytes.startIndex + i] }
                bytes = little
            }
            do { units = try TextSnapshot.decodeUTF16LE(Data(bytes)) }
            catch { throw TextFileFailure.limit }
        }
        do { _ = try UTF8Coordinates(units) } catch { throw TextFileFailure.encodingRequired }
        guard !units.contains(0) else { throw TextFileFailure.binary }
        let controls = units.filter { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 }.count
        guard controls == 0 || controls * 100 <= max(units.count, 1) else { throw TextFileFailure.binary }
        do { try TextLimits.validateSize(units.count); try TextLimits.validateParagraphs(units) }
        catch { throw TextFileFailure.limit }
        return (units, encoding, bom)
    }
    public static func encode(_ units: [UInt16], encoding: FileEncoding, bom: Bool) throws -> Data {
        do { _ = try UTF8Coordinates(units) } catch { throw TextFileFailure.unrepresentable }
        var result: Data
        switch encoding {
        case .utf8: result = Data(String(decoding: units, as: UTF16.self).utf8)
        case .utf16LE: result = TextSnapshot(codeUnits: units).utf16LE
        case .utf16BE:
            let little = TextSnapshot(codeUnits: units).utf16LE
            result = Data(count: little.count)
            for i in stride(from: 0, to: little.count, by: 2) { result[i] = little[i + 1]; result[i + 1] = little[i] }
        case .latin1:
            guard units.allSatisfy({ $0 <= 255 }) else { throw TextFileFailure.unrepresentable }
            result = Data(units.map { UInt8($0) })
        }
        if bom {
            switch encoding {
            case .utf8: result.insert(contentsOf: [0xEF,0xBB,0xBF], at: 0)
            case .utf16LE: result.insert(contentsOf: [0xFF,0xFE], at: 0)
            case .utf16BE: result.insert(contentsOf: [0xFE,0xFF], at: 0)
            case .latin1: break
            }
        }
        return result
    }
    public static func newline(_ units: [UInt16]) -> String {
        var crlf = 0, cr = 0, lf = 0, i = 0
        while i < units.count {
            if units[i] == 13 {
                if i + 1 < units.count && units[i + 1] == 10 { crlf += 1; i += 1 } else { cr += 1 }
            } else if units[i] == 10 { lf += 1 }
            i += 1
        }
        if [crlf,cr,lf].filter({ $0 > 0 }).count > 1 { return "混合" }
        return crlf > 0 ? "CRLF" : (cr > 0 ? "CR" : "LF")
    }
    public static func preferredNewline(_ units: [UInt16]) -> String {
        var counts = ["\n": 0, "\r": 0, "\r\n": 0], i = 0
        while i < units.count {
            if units[i] == 13 {
                if i + 1 < units.count && units[i + 1] == 10 { counts["\r\n", default: 0] += 1; i += 1 } else { counts["\r", default: 0] += 1 }
            } else if units[i] == 10 { counts["\n", default: 0] += 1 }
            i += 1
        }
        return ["\n","\r\n","\r"].reduce("\n") { counts[$1]! > counts[$0]! ? $1 : $0 }
    }
}

/// Dedicated actor; file coordination, hashing, encoding and syncing stay off UI.
public actor TextFileAccess {
    public init() {}
    private static func identity(_ url: URL) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return "\(attrs[.systemNumber] ?? ""):\(attrs[.systemFileNumber] ?? "")"
    }
    private static func canonical(_ url: URL) throws -> URL {
        guard let pointer = url.path.withCString({ realpath($0, nil) }) else { throw TextFileFailure.missing }
        defer { free(pointer) }; return URL(fileURLWithPath: String(cString: pointer))
    }
    private static func readBytes(_ url: URL) throws -> Data {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch { throw TextFileFailure.permission }
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 128 * 1024), !chunk.isEmpty {
            guard data.count <= TextFileCodec.maximumFileBytes - chunk.count else { throw TextFileFailure.limit }
            data.append(chunk)
        }
        return data
    }
    public func read(_ url: URL, encoding: FileEncoding? = nil) throws -> ImportedText {
        let target = try Self.canonical(url)
        var error: NSError?
        var outcome: Result<ImportedText, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: target, options: [], error: &error) { coordinated in
            outcome = Result {
                let before = try Self.identity(coordinated), bytes = try Self.readBytes(coordinated)
                guard try Self.identity(coordinated) == before else { throw TextFileFailure.conflict }
                let decoded = try TextFileCodec.decode(bytes, chosenEncoding: encoding)
                return ImportedText(codeUnits: decoded.units, binding: FileBinding(url: coordinated, identity: before, hash: Data(SHA256.hash(data: bytes)), encoding: decoded.encoding, hasBOM: decoded.bom, newline: TextFileCodec.newline(decoded.units), writtenRevision: 0))
            }
        }
        guard error == nil, let outcome else { throw TextFileFailure.io }
        return try outcome.get()
    }
    public func hasChanged(_ binding: FileBinding) -> Bool {
        do {
            let mode = (try FileManager.default.attributesOfItem(atPath:binding.url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            return try mode & 0o222 == 0 || Self.identity(binding.url) != binding.identity || Data(SHA256.hash(data: Self.readBytes(binding.url))) != binding.hash
        }
        catch { return true }
    }
    public func save(_ snapshot: TextSnapshot, to url: URL, expected: FileBinding?, encoding: FileEncoding = .utf8, bom: Bool = false, replacingAllowed: Bool = false) throws -> FileBinding {
        let data = try TextFileCodec.encode(snapshot.codeUnits, encoding: encoding, bom: bom)
        var coordinationError: NSError?
        var outcome: Result<FileBinding, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinated in
            outcome = Result {
                let exists = FileManager.default.fileExists(atPath: coordinated.path)
                let target = exists ? try Self.canonical(coordinated) : coordinated
                let attrs = exists ? try FileManager.default.attributesOfItem(atPath: target.path) : [:]
                if let links = attrs[.referenceCount] as? NSNumber, links.intValue > 1 { throw TextFileFailure.hardLinks }
                if let expected {
                    guard exists, target.standardizedFileURL == expected.url.standardizedFileURL,
                          try Self.identity(target) == expected.identity,
                          Data(SHA256.hash(data: try Self.readBytes(target))) == expected.hash else { throw TextFileFailure.conflict }
                    // Preserve exact original bytes when the document is untouched.
                    if snapshot.revision == expected.writtenRevision { return expected }
                } else if exists && !replacingAllowed { throw TextFileFailure.destinationExists }
                let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
                if exists && mode & 0o222 == 0 { throw TextFileFailure.permission }
                let temporary = target.deletingLastPathComponent().appendingPathComponent(".meridian-save-\(UUID().uuidString)")
                let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
                guard fd >= 0 else { throw TextFileFailure.permission }
                var descriptorClosed = false
                defer {
                    if !descriptorClosed { Darwin.close(fd) }
                    if FileManager.default.fileExists(atPath: temporary.path) { try? FileManager.default.removeItem(at: temporary) }
                }
                try data.withUnsafeBytes { buffer in
                    var position = 0
                    while position < buffer.count {
                        let written = Darwin.write(fd, buffer.baseAddress!.advanced(by: position), buffer.count - position)
                        if written < 0 && errno == EINTR { continue }
                        guard written > 0 else { throw TextFileFailure.io }; position += written
                    }
                }
                guard fchmod(fd, mode_t(mode)) == 0 else { throw TextFileFailure.io }
                if exists {
                    guard copyfile(target.path, temporary.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL)) == 0 else { throw TextFileFailure.metadata }
                }
                guard fcntl(fd, F_FULLFSYNC) == 0 else { throw TextFileFailure.io }
                guard Darwin.close(fd) == 0 else { descriptorClosed = true; throw TextFileFailure.io }; descriptorClosed = true
                // Recheck after writing/syncing the temporary file as well. The
                // coordinator also serializes other cooperating file presenters.
                if let expected {
                    guard try Self.identity(target) == expected.identity,
                          Data(SHA256.hash(data:try Self.readBytes(target))) == expected.hash else { throw TextFileFailure.conflict }
                }
                if exists { _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary) }
                else { try FileManager.default.moveItem(at: temporary, to: target) }
                guard Data(SHA256.hash(data: try Self.readBytes(target))) == Data(SHA256.hash(data: data)),
                      (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue == mode else { throw TextFileFailure.metadata }
                let directory = Darwin.open(target.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
                guard directory >= 0 else { throw TextFileFailure.io }; defer { Darwin.close(directory) }
                guard fsync(directory) == 0 else { throw TextFileFailure.io }
                return FileBinding(url: target, identity: try Self.identity(target), hash: Data(SHA256.hash(data: data)), encoding: encoding, hasBOM: bom, newline: TextFileCodec.newline(snapshot.codeUnits), writtenRevision: snapshot.revision)
            }
        }
        if coordinationError != nil { throw TextFileFailure.io }
        guard let outcome else { throw TextFileFailure.io }
        do { return try outcome.get() } catch let error as TextFileFailure { throw error } catch { throw TextFileFailure.io }
    }
}
