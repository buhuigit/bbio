import Foundation

public enum TextError: Error, Equatable {
    case invalidRange
    case invalidUTF16ByteCount
    case revisionMismatch
    case revisionOverflow
    case resourceLimit
    case invalidUnicode
}

public struct EditOperation: Equatable, Sendable {
    public let documentID: UUID
    public let revision: Int64
    public let range: NSRange
    public let replacement: [UInt16]

    public init(documentID: UUID, revision: Int64, range: NSRange, replacement: [UInt16]) {
        self.documentID = documentID
        self.revision = revision
        self.range = range
        self.replacement = replacement
    }
}

/// The code units are authoritative. String conversion is only for display/search.
public struct TextSnapshot: Equatable, Sendable {
    public let documentID: UUID
    public private(set) var revision: Int64
    public private(set) var codeUnits: [UInt16]

    public init(documentID: UUID = UUID(), revision: Int64 = 0, codeUnits: [UInt16]) {
        self.documentID = documentID
        self.revision = revision
        self.codeUnits = codeUnits
    }

    public init(documentID: UUID = UUID(), revision: Int64 = 0, text: String) {
        self.init(documentID: documentID, revision: revision, codeUnits: Array(text.utf16))
    }

    public var text: String { String(decoding: codeUnits, as: UTF16.self) }

    /// Foundation copies UTF-16 directly; avoid a generic Swift decode/bridge per scan.
    public var foundationText: NSString {
        guard !codeUnits.isEmpty else { return "" as NSString }
        return codeUnits.withUnsafeBufferPointer { NSString(characters: $0.baseAddress!, length: $0.count) }
    }

    public var utf16LE: Data {
        var data = Data(count: codeUnits.count * 2)
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for (i, unit) in codeUnits.enumerated() {
                bytes[i * 2] = UInt8(truncatingIfNeeded: unit)
                bytes[i * 2 + 1] = UInt8(truncatingIfNeeded: unit >> 8)
            }
        }
        return data
    }

    public static func decodeUTF16LE(_ data: Data) throws -> [UInt16] {
        guard data.count <= TextLimits.maximumCodeUnits * 2 else { throw TextError.resourceLimit }
        guard data.count.isMultiple(of: 2) else { throw TextError.invalidUTF16ByteCount }
        let bytes = Array(data)
        return stride(from: 0, to: bytes.count, by: 2).map {
            UInt16(bytes[$0]) | (UInt16(bytes[$0 + 1]) << 8)
        }
    }

    public mutating func apply(_ edit: EditOperation) throws {
        guard revision < Int64.max else { throw TextError.revisionOverflow }
        guard edit.documentID == documentID, edit.revision == revision + 1 else {
            throw TextError.revisionMismatch
        }
        guard edit.range.location >= 0, edit.range.length >= 0,
              edit.range.location <= codeUnits.count,
              edit.range.length <= codeUnits.count - edit.range.location else {
            throw TextError.invalidRange
        }
        guard edit.replacement.count <= TextLimits.maximumEditCodeUnits else { throw TextError.resourceLimit }
        try TextLimits.validateSize(codeUnits.count - edit.range.length + edit.replacement.count)
        codeUnits.replaceSubrange(
            edit.range.location..<(edit.range.location + edit.range.length),
            with: edit.replacement
        )
        revision = edit.revision
    }

    /// Logical lines: CRLF is one newline, lone CR and LF also end a line.
    public var lineStarts: [Int] {
        var starts = [0]
        var i = 0
        while i < codeUnits.count {
            if codeUnits[i] == 13 {
                i += 1
                if i < codeUnits.count, codeUnits[i] == 10 { i += 1 }
                starts.append(i)
            } else if codeUnits[i] == 10 {
                i += 1
                starts.append(i)
            } else {
                i += 1
            }
        }
        return starts
    }
}
