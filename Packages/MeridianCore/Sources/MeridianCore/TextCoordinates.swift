import Foundation

public typealias DocumentID = UUID

public enum TextLimits {
    public static let maximumCodeUnits = 10_485_760
    public static let maximumEditCodeUnits = 10_485_760
    public static let maximumParagraphCodeUnits = 4_096

    public static func validateSize(_ count: Int) throws {
        guard count >= 0, count <= maximumCodeUnits else { throw TextError.resourceLimit }
    }

    /// CR, LF and paragraph separator break a paragraph. Soft line separator does not.
    public static func validateParagraphs(_ units: [UInt16]) throws {
        var count = 0
        for unit in units {
            if unit == 10 || unit == 13 || unit == 0x2029 { count = 0 }
            else { count += 1; guard count <= maximumParagraphCodeUnits else { throw TextError.resourceLimit } }
        }
    }
}

/// Immutable logical line index. A trailing newline adds an empty logical line.
public struct LogicalLineIndex: Sendable {
    public let starts: [Int]
    public let length: Int
    public init(_ units: [UInt16]) {
        length = units.count
        var values = [0], i = 0
        while i < units.count {
            if units[i] == 13 {
                i += 1
                if i < units.count && units[i] == 10 { i += 1 }
                values.append(i)
            } else if units[i] == 10 { i += 1; values.append(i) }
            else { i += 1 }
        }
        starts = values
    }
    public func line(containing offset: Int) throws -> Int {
        guard offset >= 0, offset <= length else { throw TextError.invalidRange }
        var low = 0, high = starts.count
        while low < high {
            let mid = low + (high - low) / 2
            if starts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }
}

/// Mapping for strict UTF-8 parsers. Reject split scalars and malformed UTF-16;
/// never silently repair code units before mapping source positions.
public struct UTF8Coordinates: Sendable {
    private struct Boundary: Sendable { let byte: Int; let unit: Int }
    private let units: [UInt16]
    private let checkpoints: [Boundary]
    public let byteCount: Int
    public init(_ units: [UInt16]) throws {
        try TextLimits.validateSize(units.count)
        var points = [Boundary(byte: 0, unit: 0)], byteOffset = 0, i = 0, scalars = 0
        while i < units.count {
            let u = units[i]
            let width: Int, consumed: Int
            if (0xD800...0xDBFF).contains(u) {
                guard i + 1 < units.count, (0xDC00...0xDFFF).contains(units[i + 1]) else { throw TextError.invalidUnicode }
                width = 4; consumed = 2
            } else {
                guard !(0xDC00...0xDFFF).contains(u) else { throw TextError.invalidUnicode }
                width = u < 0x80 ? 1 : (u < 0x800 ? 2 : 3); consumed = 1
            }
            byteOffset += width; i += consumed; scalars += 1
            if scalars.isMultiple(of: 256) { points.append(Boundary(byte: byteOffset, unit: i)) }
        }
        self.units = units; checkpoints = points; byteCount = byteOffset
    }
    private func offset(_ byte: Int) -> Int? {
        var low = 0, high = checkpoints.count
        while low < high {
            let mid = low + (high - low) / 2
            if checkpoints[mid].byte <= byte { low = mid + 1 } else { high = mid }
        }
        var position = checkpoints[low - 1].byte, i = checkpoints[low - 1].unit
        while position < byte && i < units.count {
            let u = units[i]
            let pair = (0xD800...0xDBFF).contains(u)
            position += pair ? 4 : (u < 0x80 ? 1 : (u < 0x800 ? 2 : 3))
            i += pair ? 2 : 1
        }
        return position == byte ? i : nil
    }
    public func utf16Range(forByteRange range: NSRange) throws -> NSRange {
        guard range.location >= 0, range.length >= 0, range.location <= byteCount,
              range.length <= byteCount - range.location,
              let start = offset(range.location), let end = offset(range.location + range.length) else {
            throw TextError.invalidRange
        }
        return NSRange(location: start, length: end - start)
    }
}
