//
// EBMLWriterTests.swift — MatroskaMuxTests
//
// The writer is only trustworthy if the existing reader agrees with it, so every case here encodes
// with `EBMLWriter` and decodes with `EBMLReader` rather than asserting against hand-written bytes.
// The exceptions are the RFC 8794 worked examples and the sentinel boundaries, which ARE asserted
// byte-exactly — a round trip alone would happily pass on a self-consistent but wrong encoding.
//

import XCTest
import EBMLCore
import MatroskaDemux
@testable import MatroskaMux

final class EBMLWriterTests: XCTestCase {

    // MARK: - Size VINTs

    func testSizeVINTMatchesRFC8794Examples() {
        // RFC 8794 §4: the value 2 written across every permitted octet length.
        XCTAssertEqual(EBMLWriter.sizeVINT(2), Data([0x82]))
        XCTAssertEqual(EBMLWriter.sizeVINT(2, minLength: 2), Data([0x40, 0x02]))
        XCTAssertEqual(EBMLWriter.sizeVINT(2, minLength: 3), Data([0x20, 0x00, 0x02]))
        XCTAssertEqual(EBMLWriter.sizeVINT(2, minLength: 4), Data([0x10, 0x00, 0x00, 0x02]))
        XCTAssertEqual(EBMLWriter.sizeVINT(0), Data([0x80]))
        XCTAssertEqual(EBMLWriter.sizeVINT(1), Data([0x81]))
    }

    /// All-ones VINT_DATA is the "unknown size" sentinel, so a value that would land on it must
    /// spill into the next octet length. Getting this wrong writes an unknown-size element where a
    /// real size was meant — the reader would then run off the end of it.
    func testSizeVINTAvoidsTheUnknownSizeSentinel() {
        XCTAssertEqual(EBMLWriter.sizeVINT(126), Data([0xFE]))       // largest 1-octet value
        XCTAssertEqual(EBMLWriter.sizeVINT(127), Data([0x40, 0x7F])) // 0x7F would be the sentinel
        XCTAssertEqual(EBMLWriter.sizeVINT(0x3FFE), Data([0x7F, 0xFE]))
        XCTAssertEqual(EBMLWriter.sizeVINT(0x3FFF), Data([0x20, 0x3F, 0xFF]))

        // And the sentinel itself is still constructible, distinctly.
        XCTAssertEqual(EBMLWriter.unknownSizeVINT(), Data([0xFF]))
        XCTAssertEqual(EBMLWriter.unknownSizeVINT(length: 8),
                       Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
    }

    func testSizeVINTRoundTripsThroughTheReader() throws {
        let values: [UInt64] = [0, 1, 2, 125, 126, 127, 128, 255, 256, 0x3FFE, 0x3FFF, 0x4000,
                                0x1F_FFFE, 0x1F_FFFF, 1 << 30, 1 << 42, (1 << 56) - 2]
        for value in values {
            for minLength in 1...8 {
                let encoded = EBMLWriter.sizeVINT(value, minLength: minLength)
                XCTAssertGreaterThanOrEqual(encoded.count, minLength, "value \(value)")
                let reader = EBMLReader(data: encoded)
                let (decoded, isUnknown) = try reader.readElementSize()
                XCTAssertEqual(decoded, value, "value \(value) at minLength \(minLength)")
                XCTAssertFalse(isUnknown, "value \(value) must not encode as unknown-size")
            }
        }
    }

    // MARK: - IDs

    func testIDBytesPreserveMarkerBits() {
        XCTAssertEqual(EBMLWriter.idBytes(0xA3), Data([0xA3]))                       // SimpleBlock
        XCTAssertEqual(EBMLWriter.idBytes(0x4282), Data([0x42, 0x82]))               // DocType
        XCTAssertEqual(EBMLWriter.idBytes(0x2AD7B1), Data([0x2A, 0xD7, 0xB1]))       // TimestampScale
        XCTAssertEqual(EBMLWriter.idBytes(0x1A45DFA3), Data([0x1A, 0x45, 0xDF, 0xA3])) // EBML
        XCTAssertEqual(EBMLWriter.idBytes(0x75A1), Data([0x75, 0xA1]))               // BlockAdditions
    }

    func testIDsRoundTripThroughTheReader() throws {
        for id in [MKID.ebmlHeader, MKID.segment, MKID.cluster, MKID.simpleBlock, MKID.blockGroup,
                   MKID.blockAdditions, MKID.blockMore, MKID.blockAddID, MKID.blockAdditional,
                   MKID.alphaMode, MKID.timestampScale, MKID.trackEntry] {
            let reader = EBMLReader(data: EBMLWriter.idBytes(id))
            XCTAssertEqual(try reader.readElementID(), id)
        }
    }

    // MARK: - Leaf values

    func testLeafValuesRoundTrip() throws {
        var w = EBMLWriter()
        w.uint(MKID.timestampScale, 1_000_000)
        w.uint(MKID.trackUID, 13_366_492_430_762_583_282)   // needs all 8 octets, top bit set
        w.int(MKID.referenceBlock, -40)
        w.int(MKID.discardPadding, 0)
        w.float(MKID.duration, 3000.0)
        w.string(MKID.docType, "webm")
        w.binary(MKID.codecPrivate, Data([0xDE, 0xAD, 0xBE, 0xEF]))

        let r = EBMLReader(data: w.bytes)
        var h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.timestampScale)
        XCTAssertEqual(try r.readUInt(Int(h.size)), 1_000_000)
        h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.trackUID)
        XCTAssertEqual(try r.readUInt(Int(h.size)), 13_366_492_430_762_583_282)
        h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.referenceBlock)
        XCTAssertEqual(try r.readInt(Int(h.size)), -40)
        h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.discardPadding)
        XCTAssertEqual(try r.readInt(Int(h.size)), 0)
        h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.duration)
        XCTAssertEqual(try r.readFloat(Int(h.size)), 3000.0)
        h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.docType)
        XCTAssertEqual(try r.readString(Int(h.size)), "webm")
        h = try r.readElementHeader(); XCTAssertEqual(h.id, MKID.codecPrivate)
        XCTAssertEqual(try r.reader.readBytes(Int(h.size)), Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    /// A negative value must not be widened past what two's complement needs, and must survive the
    /// reader's sign extension. -40 in one octet is what real muxers write for ReferenceBlock.
    func testSignedIntegersUseMinimalWidth() throws {
        for (value, expectedPayloadCount) in [(Int64(-40), 1), (127, 1), (128, 2),
                                              (-128, 1), (-129, 2), (32767, 2), (-32768, 2)] {
            var w = EBMLWriter()
            w.int(MKID.referenceBlock, value)
            let r = EBMLReader(data: w.bytes)
            let h = try r.readElementHeader()
            XCTAssertEqual(Int(h.size), expectedPayloadCount, "width for \(value)")
            XCTAssertEqual(try r.readInt(Int(h.size)), value)
        }
    }

    func testMasterElementsNest() throws {
        var w = EBMLWriter()
        w.master(MKID.blockAdditions) { additions in
            additions.master(MKID.blockMore) { more in
                more.uint(MKID.blockAddID, 1)
                more.binary(MKID.blockAdditional, Data([0x01, 0x02, 0x03]))
            }
        }
        let r = EBMLReader(data: w.bytes)
        let outer = try r.readElementHeader()
        XCTAssertEqual(outer.id, MKID.blockAdditions)
        let more = try r.readElementHeader()
        XCTAssertEqual(more.id, MKID.blockMore)
        XCTAssertEqual(more.dataEnd, outer.dataEnd, "BlockMore must fill BlockAdditions exactly")
        let addID = try r.readElementHeader()
        XCTAssertEqual(addID.id, MKID.blockAddID)
        XCTAssertEqual(try r.readUInt(Int(addID.size)), 1)
        let payload = try r.readElementHeader()
        XCTAssertEqual(payload.id, MKID.blockAdditional)
        XCTAssertEqual(try r.reader.readBytes(Int(payload.size)), Data([0x01, 0x02, 0x03]))
    }
}
