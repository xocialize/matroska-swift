//
// EBMLWriter.swift — EBMLCore
//
// RFC 8794 element *writer* — the mirror of `EBMLReader`. The same two VINT rules apply, inverted:
//   • Element ID   — canonical IDs already CARRY their marker bits, so they are emitted as-is
//                    (big-endian, leading zero bytes trimmed). `0xA3` → one byte; `0x1A45DFA3` → four.
//   • Element Size — the marker bit is ADDED here. A size whose VINT_DATA is all ones is the
//                    "unknown size" sentinel, so the usable maximum for an L-octet size is
//                    2^(7L) − 2, not 2^(7L) − 1. `sizeVINT` picks the shortest length that fits.
//
// Masters are built child-first into a sub-writer, then emitted with a known size. That costs one
// copy per nesting level but produces a fully-seekable document with no size back-patching and no
// unknown-size elements — which matters, because an unknown-size master can only be terminated by
// sibling-ID detection, and that is precisely the fragile path on the read side.
//
// Foundation-only, like the rest of EBMLCore.
//

import Foundation

/// Appends RFC 8794 elements to an in-memory buffer.
///
/// The whole document is assembled in memory. That matches the read side's posture (`MatroskaDemuxer`
/// is fed a whole-file `Data`), and a Matroska document is written outside-in — a Segment's size is
/// only known once its Clusters are — so some buffering is inherent regardless.
public struct EBMLWriter {

    /// The bytes written so far.
    public private(set) var bytes: Data

    public init(reservingCapacity capacity: Int = 0) {
        bytes = Data()
        if capacity > 0 { bytes.reserveCapacity(capacity) }
    }

    // MARK: - VINT primitives

    /// Encode an Element ID: canonical IDs are stored *with* their marker bits, so this is just the
    /// big-endian bytes with leading zeros trimmed. Traps on an ID that isn't a well-formed VINT.
    public static func idBytes(_ id: UInt32) -> Data {
        precondition(id != 0, "element ID 0 is not a valid VINT")
        let length: Int
        switch id {
        case ...0xFF:        length = 1
        case ...0xFFFF:      length = 2
        case ...0x00FF_FFFF: length = 3
        default:             length = 4
        }
        var out = Data(capacity: length)
        for i in stride(from: length - 1, through: 0, by: -1) {
            out.append(UInt8((id >> (8 * i)) & 0xFF))
        }
        // A canonical ID's own leading byte must declare exactly this many octets — otherwise the
        // caller handed us something that was never a VINT (e.g. a marker-stripped value).
        precondition(vintLength(leadByte: out[out.startIndex]) == length,
                     "0x\(String(id, radix: 16, uppercase: true)) is not a canonical EBML ID")
        return out
    }

    /// Encode an Element Data Size as a VINT, adding the marker bit.
    ///
    /// - Parameter minLength: force at least this many octets (1–8). Useful when a size must occupy a
    ///   fixed width; the shortest fitting length is used otherwise.
    public static func sizeVINT(_ value: UInt64, minLength: Int = 1) -> Data {
        precondition((1...8).contains(minLength), "VINT length must be 1...8")
        var length = minLength
        while length < 8 {
            // All-ones VINT_DATA is the unknown-size sentinel, so `value` must stay strictly below it.
            if value < (UInt64(1) << (7 * length)) - 1 { break }
            length += 1
        }
        precondition(value < (UInt64(1) << 56) - 1, "element size \(value) exceeds the 8-octet VINT range")

        var out = Data(capacity: length)
        for i in stride(from: length - 1, through: 0, by: -1) {
            out.append(UInt8((value >> (8 * i)) & 0xFF))
        }
        // The marker sits at bit 7L, which `value < 2^(7L)` guarantees is clear.
        out[out.startIndex] |= UInt8(0x80) >> (length - 1)
        return out
    }

    /// The "unknown size" sentinel (all VINT_DATA bits set). Valid for master elements only.
    public static func unknownSizeVINT(length: Int = 1) -> Data {
        precondition((1...8).contains(length), "VINT length must be 1...8")
        var out = Data(repeating: 0xFF, count: length)
        out[out.startIndex] = (UInt8(0x80) >> (length - 1)) | (length == 8 ? 0 : UInt8((1 << (8 - length)) - 1))
        return out
    }

    // MARK: - Element writers

    /// Append `id` + size + `payload` verbatim.
    public mutating func element(_ id: UInt32, _ payload: Data) {
        bytes.append(Self.idBytes(id))
        bytes.append(Self.sizeVINT(UInt64(payload.count)))
        bytes.append(payload)
    }

    /// Unsigned integer element, big-endian, trimmed to the fewest octets that represent the value
    /// (minimum one, so a 0 still occupies a byte the way real muxers write it).
    public mutating func uint(_ id: UInt32, _ value: UInt64, minLength: Int = 1) {
        precondition((1...8).contains(minLength))
        var length = minLength
        while length < 8, value >= (UInt64(1) << (8 * length)) { length += 1 }
        var payload = Data(capacity: length)
        for i in stride(from: length - 1, through: 0, by: -1) {
            payload.append(UInt8((value >> (8 * i)) & 0xFF))
        }
        element(id, payload)
    }

    /// Signed integer element, two's complement, trimmed to the fewest octets that round-trip.
    public mutating func int(_ id: UInt32, _ value: Int64) {
        var length = 1
        while length < 8 {
            let bits = 8 * length
            let min = -(Int64(1) << (bits - 1)), max = (Int64(1) << (bits - 1)) - 1
            if value >= min && value <= max { break }
            length += 1
        }
        let raw = UInt64(bitPattern: value)
        var payload = Data(capacity: length)
        for i in stride(from: length - 1, through: 0, by: -1) {
            payload.append(UInt8((raw >> (8 * i)) & 0xFF))
        }
        element(id, payload)
    }

    /// IEEE-754 element. 8 octets (`Double`) by default — Matroska's `Duration` is a float element.
    public mutating func float(_ id: UInt32, _ value: Double, size: Int = 8) {
        precondition(size == 4 || size == 8, "EBML floats are 4 or 8 octets")
        var payload = Data(capacity: size)
        if size == 4 {
            let bits = Float(value).bitPattern
            for i in stride(from: 3, through: 0, by: -1) { payload.append(UInt8((bits >> (8 * i)) & 0xFF)) }
        } else {
            let bits = value.bitPattern
            for i in stride(from: 7, through: 0, by: -1) { payload.append(UInt8((bits >> (8 * i)) & 0xFF)) }
        }
        element(id, payload)
    }

    /// UTF-8 / ASCII string element (no NUL padding — Matroska treats trailing NULs as padding, and
    /// omitting them is both legal and what real muxers do).
    public mutating func string(_ id: UInt32, _ value: String) {
        element(id, Data(value.utf8))
    }

    /// Binary element.
    public mutating func binary(_ id: UInt32, _ value: Data) {
        element(id, value)
    }

    /// Build a master element from a nested writer, then emit it with its now-known size.
    public mutating func master(_ id: UInt32, _ body: (inout EBMLWriter) throws -> Void) rethrows {
        var child = EBMLWriter()
        try body(&child)
        element(id, child.bytes)
    }

    /// Append already-encoded bytes (a pre-built element, or a Cluster assembled elsewhere).
    public mutating func append(_ raw: Data) {
        bytes.append(raw)
    }
}
