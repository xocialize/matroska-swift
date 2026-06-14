import XCTest
@testable import EBMLCore

final class EBMLCoreTests: XCTestCase {

    // MARK: - VINT length (RFC 8794 lead-byte table)

    func testVINTLengthFromLeadByte() {
        XCTAssertEqual(vintLength(leadByte: 0x80), 1)   // 1xxxxxxx
        XCTAssertEqual(vintLength(leadByte: 0x40), 2)   // 01xxxxxx
        XCTAssertEqual(vintLength(leadByte: 0x20), 3)   // 001xxxxx
        XCTAssertEqual(vintLength(leadByte: 0x10), 4)
        XCTAssertEqual(vintLength(leadByte: 0x08), 5)
        XCTAssertEqual(vintLength(leadByte: 0x01), 8)   // 00000001
        XCTAssertNil(vintLength(leadByte: 0x00))        // invalid
    }

    private func reader(_ bytes: [UInt8]) -> EBMLReader { EBMLReader(data: Data(bytes)) }

    // MARK: - Element ID (marker bits KEPT — canonical IDs)

    func testReadElementID() throws {
        XCTAssertEqual(try reader([0x1A, 0x45, 0xDF, 0xA3]).readElementID(), 0x1A45DFA3) // EBML header
        XCTAssertEqual(try reader([0x18, 0x53, 0x80, 0x67]).readElementID(), 0x18538067) // Segment
        XCTAssertEqual(try reader([0x42, 0x86]).readElementID(), 0x4286)                  // EBMLVersion
        XCTAssertEqual(try reader([0xAE]).readElementID(), 0xAE)                          // TrackEntry
        XCTAssertEqual(try reader([0x9F]).readElementID(), 0x9F)                          // Channels
    }

    // MARK: - Element size (marker bits STRIPPED; non-minimal allowed)

    func testReadElementSize() throws {
        var (s, u) = try reader([0x82]).readElementSize()
        XCTAssertEqual(s, 2); XCTAssertFalse(u)

        // 63 has two valid encodings: 1-octet 0xBF and 2-octet 0x40 0x3F.
        (s, u) = try reader([0xBF]).readElementSize();        XCTAssertEqual(s, 63); XCTAssertFalse(u)
        (s, u) = try reader([0x40, 0x3F]).readElementSize();  XCTAssertEqual(s, 63); XCTAssertFalse(u)

        // 4-octet size 0x1000000 - example: 0x10 0x00 0x00 0x00 → strips to 0.
        (s, u) = try reader([0x21, 0x00, 0x00]).readElementSize()   // 3-octet, data = 0x10000
        XCTAssertEqual(s, 0x10000); XCTAssertFalse(u)
    }

    func testUnknownSize() throws {
        var (_, u) = try reader([0xFF]).readElementSize()
        XCTAssertTrue(u)                                            // 1-octet all-ones
        (_, u) = try reader([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]).readElementSize()
        XCTAssertTrue(u)                                            // 8-octet all-ones
        (_, u) = try reader([0x81]).readElementSize()
        XCTAssertFalse(u)                                           // size 1, not unknown
    }

    // MARK: - Leaf value readers

    func testReadUInt() throws {
        // TimestampScale default = 1,000,000 ns = 0x0F4240.
        XCTAssertEqual(try reader([0x0F, 0x42, 0x40]).readUInt(3), 1_000_000)
        XCTAssertEqual(try reader([]).readUInt(0), 0)
        XCTAssertEqual(try reader([0xFF, 0xFF]).readUInt(2), 65_535)
    }

    func testReadIntSignExtends() throws {
        XCTAssertEqual(try reader([0xFF]).readInt(1), -1)
        XCTAssertEqual(try reader([0x80]).readInt(1), -128)
        XCTAssertEqual(try reader([0x7F]).readInt(1), 127)
        XCTAssertEqual(try reader([0xFF, 0xFF]).readInt(2), -1)
        XCTAssertEqual(try reader([0x00, 0x80]).readInt(2), 128)
    }

    func testReadFloat() throws {
        XCTAssertEqual(try reader([0x3F, 0x80, 0x00, 0x00]).readFloat(4), 1.0, accuracy: 1e-9)   // 1.0f
        // 48000.0 as f64 = 0x40E7700000000000.
        XCTAssertEqual(try reader([0x40, 0xE7, 0x70, 0x00, 0x00, 0x00, 0x00, 0x00]).readFloat(8),
                       48000.0, accuracy: 1e-6)
        XCTAssertEqual(try reader([]).readFloat(0), 0)
    }

    func testReadStringTrimsNulPadding() throws {
        XCTAssertEqual(try reader(Array("webm".utf8)).readString(4), "webm")
        XCTAssertEqual(try reader(Array("matroska".utf8) + [0, 0]).readString(10), "matroska")
    }

    // MARK: - Element walking (header + skip to sibling)

    func testWalkSiblings() throws {
        // [EBML header: id=1A45DFA3 size=2 data=42 86][Segment: id=18538067 size=1 data=AA]
        let r = reader([0x1A, 0x45, 0xDF, 0xA3, 0x82, 0x42, 0x86,
                        0x18, 0x53, 0x80, 0x67, 0x81, 0xAA])
        let h1 = try r.readElementHeader()
        XCTAssertEqual(h1.id, 0x1A45DFA3)
        XCTAssertEqual(h1.size, 2)
        XCTAssertEqual(h1.dataStart, 5)
        XCTAssertEqual(h1.dataEnd, 7)
        try r.skipData(of: h1)
        XCTAssertEqual(r.position, 7)

        let h2 = try r.readElementHeader()
        XCTAssertEqual(h2.id, 0x18538067)
        XCTAssertEqual(h2.size, 1)
        XCTAssertEqual(h2.dataEnd, 13)
        try r.skipData(of: h2)
        XCTAssertTrue(r.isAtEnd)
    }

    func testUnexpectedEOF() {
        XCTAssertThrowsError(try reader([0x82]).readUInt(4))   // size says 4, only 1 byte present
    }
}
