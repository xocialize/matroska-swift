//
// EBMLReader.swift — EBMLCore
//
// RFC 8794 element reader over a `ByteReader`. The two VINT rules that matter:
//   • Element ID   — KEEP the marker bits (canonical IDs are written with them, e.g. 0x1A45DFA3).
//   • Element Size — STRIP the width/marker bits; a value with all VINT_DATA bits set = "unknown
//                    size" (valid only for master elements like Segment/Cluster in streaming).
//
// The walker reads `(id, size)` headers; callers recurse into masters or skip leaves/unknown IDs by
// seeking past `size` bytes — which is what keeps the parser forward-compatible and "always complete."
//

import Foundation

/// A parsed element header and its byte bounds within the source.
public struct EBMLElementHeader: Equatable {
    public let id: UInt32
    public let size: UInt64
    public let isUnknownSize: Bool
    /// Offset of the first byte of the ID.
    public let headerStart: Int
    /// Offset of the first byte of the element's *data* (just past the size VINT).
    public let dataStart: Int

    /// End offset of the data, or nil for unknown-size elements.
    public var dataEnd: Int? { isUnknownSize ? nil : dataStart + Int(size) }
}

public final class EBMLReader {
    public let reader: ByteReader

    public init(_ reader: ByteReader) {
        self.reader = reader
    }

    public convenience init(data: Data) {
        self.init(MemoryReader(data))
    }

    public var isAtEnd: Bool { reader.isAtEnd }
    public var position: Int { reader.position }
    public func seek(to p: Int) throws { try reader.seek(to: p) }

    // MARK: - VINT primitives

    /// Read an Element ID VINT (1–4 octets by default), KEEPING the marker bits.
    public func readElementID() throws -> UInt32 {
        let lead = try reader.peekByte()
        guard let len = vintLength(leadByte: lead), len <= 4 else { throw EBMLError.invalidVINT }
        let bytes = try reader.readBytes(len)
        var id: UInt32 = 0
        for b in bytes { id = (id << 8) | UInt32(b) }
        return id
    }

    /// Read an Element Data Size VINT (1–8 octets), STRIPPING the marker bits. Returns the size and
    /// whether it is the "unknown size" sentinel (all VINT_DATA bits set).
    public func readElementSize() throws -> (size: UInt64, isUnknown: Bool) {
        let lead = try reader.peekByte()
        guard let len = vintLength(leadByte: lead), len <= 8 else { throw EBMLError.invalidVINT }
        let bytes = try reader.readBytes(len)
        // Low (8 - len) bits of the first byte are data; len==8 ⇒ first byte is pure marker (0 data bits).
        let firstMask: UInt8 = len == 8 ? 0 : UInt8((1 << (8 - len)) - 1)
        var value = UInt64(bytes[bytes.startIndex] & firstMask)
        for i in 1..<len { value = (value << 8) | UInt64(bytes[bytes.startIndex + i]) }
        let dataBits = 7 * len                         // total VINT_DATA bits across `len` octets
        let allOnes = (UInt64(1) << dataBits) &- 1
        return (value, value == allOnes)
    }

    /// Read a size-style VINT, stripping marker bits (used for Block track numbers and lace sizes).
    public func readVIntValue() throws -> (value: UInt64, length: Int) {
        let lead = try reader.peekByte()
        guard let len = vintLength(leadByte: lead), len <= 8 else { throw EBMLError.invalidVINT }
        let bytes = try reader.readBytes(len)
        let firstMask: UInt8 = len == 8 ? 0 : UInt8((1 << (8 - len)) - 1)
        var value = UInt64(bytes[bytes.startIndex] & firstMask)
        for i in 1..<len { value = (value << 8) | UInt64(bytes[bytes.startIndex + i]) }
        return (value, len)
    }

    // MARK: - Element headers

    /// Read the `(id, size)` header at the current position.
    public func readElementHeader() throws -> EBMLElementHeader {
        let start = reader.position
        let id = try readElementID()
        let (size, unknown) = try readElementSize()
        return EBMLElementHeader(id: id, size: size, isUnknownSize: unknown,
                                 headerStart: start, dataStart: reader.position)
    }

    /// Seek past an element's data to its sibling (no-op for unknown-size — caller must detect end).
    public func skipData(of header: EBMLElementHeader) throws {
        guard !header.isUnknownSize else { return }
        try reader.skip(Int(header.size))
    }

    // MARK: - Leaf value readers (big-endian, per EBML element types)

    /// Unsigned integer (0–8 octets).
    public func readUInt(_ n: Int) throws -> UInt64 {
        guard n >= 0, n <= 8 else { throw EBMLError.malformed("uint size \(n)") }
        guard n > 0 else { return 0 }
        let b = try reader.readBytes(n)
        var v: UInt64 = 0
        for x in b { v = (v << 8) | UInt64(x) }
        return v
    }

    /// Signed integer (0–8 octets, two's-complement, sign-extended).
    public func readInt(_ n: Int) throws -> Int64 {
        guard n >= 0, n <= 8 else { throw EBMLError.malformed("int size \(n)") }
        guard n > 0 else { return 0 }
        let b = try reader.readBytes(n)
        var v: UInt64 = 0
        for x in b { v = (v << 8) | UInt64(x) }
        let shift = (8 - n) * 8
        return Int64(bitPattern: v << shift) >> shift   // sign-extend from the top bit of the n-byte value
    }

    /// IEEE-754 float (0, 4, or 8 octets).
    public func readFloat(_ n: Int) throws -> Double {
        switch n {
        case 0: return 0
        case 4:
            let b = try reader.readBytes(4)
            var bits: UInt32 = 0
            for x in b { bits = (bits << 8) | UInt32(x) }
            return Double(Float(bitPattern: bits))
        case 8:
            let b = try reader.readBytes(8)
            var bits: UInt64 = 0
            for x in b { bits = (bits << 8) | UInt64(x) }
            return Double(bitPattern: bits)
        default:
            throw EBMLError.malformed("float size \(n)")
        }
    }

    /// ASCII / UTF-8 string (trailing NUL padding trimmed).
    public func readString(_ n: Int) throws -> String {
        let b = try reader.readBytes(n)
        var end = b.endIndex
        while end > b.startIndex, b[b.index(before: end)] == 0 { end = b.index(before: end) }
        return String(decoding: b[b.startIndex..<end], as: UTF8.self)
    }
}
