//
// EBML.swift — EBMLCore
//
// RFC 8794 EBML reader: Variable-Size Integers (VINT) + a schema-driven element walker. The walker
// reads `(id, size)` then either recurses (master element) or slices a leaf, and **skips unknown
// IDs** by seeking `size` bytes — which is what makes the parser forward-compatible and
// "always complete." Foundation-only; no Apple media dependency.
//
// Phase 1 of MEDIABRIDGE-PLAN.md. This scaffold lands the one fully-specified, trivially-correct
// morsel (VINT octet length); the reader/walker follow in Phase 1 with mkvinfo parity tests.
//

import Foundation

public enum EBMLError: Error, Equatable {
    case invalidVINT
    case unexpectedEOF
    case malformed(String)
}

/// VINT octet length from the leading byte (RFC 8794): the number of leading zero bits + 1 selects
/// the total length (1...8). A `0x00` lead byte is invalid (length would exceed 8) → nil.
///
///     1xxxxxxx → 1   01xxxxxx → 2   001xxxxx → 3   …   00000001 → 8
@inlinable
public func vintLength(leadByte: UInt8) -> Int? {
    guard leadByte != 0 else { return nil }
    return leadByte.leadingZeroBitCount + 1
}

// TODO(Phase 1):
//   - `DataReader` protocol abstracting whole-file mmap vs. streaming buffer.
//   - `EBMLReader`: readElementID (KEEP marker bits — canonical IDs include them),
//     readElementSize (STRIP marker bits; all-VINT_DATA-ones ⇒ unknown size, masters only),
//     readUInt/Int/Float/String/Bytes.
//   - `EBMLElement { id, dataSize, dataOffset }` + a child iterator within parent bounds that
//     skips unknown IDs; unknown-size masters terminated by sibling/parent-ID detection.
//   - Validate against RFC 8794 examples + byte-exact element tree vs. `mkvinfo` on the test suite.
