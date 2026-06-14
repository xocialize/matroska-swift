//
// BlockParser.swift — MatroskaDemux
//
// (Simple)Block payload parsing. Layout: [track-number VINT][int16 BE relative ts][flags byte]
// [optional lace header][frame bytes]. The four lacing modes (none / Xiph / EBML / fixed) are the
// one genuinely tricky piece — getting Xiph's 255-accumulation and EBML's signed-delta right is the
// main correctness hazard. See RFC 9559 §6.
//

import Foundation
import EBMLCore

/// The parsed contents of a (Simple)Block — codec-agnostic frames plus timing/flags.
public struct ParsedBlock: Equatable {
    public let trackNumber: Int
    /// Signed timestamp relative to the Cluster, in TimestampScale ticks.
    public let relativeTimestamp: Int16
    /// SimpleBlock keyframe flag (bit 7). For a plain Block this is `false` here; the caller infers
    /// keyframe status from the absence of a ReferenceBlock in the BlockGroup.
    public let isKeyframe: Bool
    public let isInvisible: Bool
    public let frames: [Data]
}

public enum BlockParser {

    enum Lacing: UInt8 { case none = 0, xiph = 1, fixed = 2, ebml = 3 }

    /// Parse a (Simple)Block payload into frames + header fields.
    public static func parse(_ payload: Data) throws -> ParsedBlock {
        let r = EBMLReader(data: payload)

        let (track, _) = try r.readVIntValue()                 // track number VINT (strip marker)
        let relTs = Int16(bitPattern: UInt16(try r.readUInt(2)))
        let flags = try r.reader.readByte()
        let isKeyframe = (flags & 0x80) != 0
        let isInvisible = (flags & 0x08) != 0
        let lacing = Lacing(rawValue: (flags & 0x06) >> 1) ?? .none

        let total = payload.count
        var sizes: [Int]

        switch lacing {
        case .none:
            sizes = [total - r.position]

        case .xiph:
            let laceCount = Int(try r.reader.readByte()) + 1
            var coded: [Int] = []
            for _ in 0..<(laceCount - 1) {
                var size = 0
                while true {
                    let b = try r.reader.readByte()
                    size += Int(b)
                    if b != 0xFF { break }
                }
                coded.append(size)
            }
            let frameStart = r.position
            let last = (total - frameStart) - coded.reduce(0, +)
            sizes = coded + [last]

        case .ebml:
            let laceCount = Int(try r.reader.readByte()) + 1
            let (first, _) = try r.readVIntValue()
            var coded: [Int] = [Int(first)]
            var prev = Int(first)
            for _ in 0..<(laceCount - 2) {
                let (raw, len) = try r.readVIntValue()
                let bias = (Int64(1) << (7 * len - 1)) - 1     // recenter EBML VINT → signed delta
                prev += Int(Int64(raw) - bias)
                coded.append(prev)
            }
            let frameStart = r.position
            let last = (total - frameStart) - coded.reduce(0, +)
            sizes = coded + [last]

        case .fixed:
            let laceCount = Int(try r.reader.readByte()) + 1
            let frameStart = r.position
            let each = (total - frameStart) / laceCount
            sizes = Array(repeating: each, count: laceCount)
        }

        // Slice frames from the current position.
        var frames: [Data] = []
        var off = r.position
        for s in sizes {
            guard s >= 0, off + s <= total else { throw EBMLError.malformed("lace frame size \(s)") }
            frames.append(payload.subdata(in: off..<off + s))
            off += s
        }

        return ParsedBlock(trackNumber: Int(track), relativeTimestamp: relTs,
                           isKeyframe: isKeyframe, isInvisible: isInvisible, frames: frames)
    }
}
