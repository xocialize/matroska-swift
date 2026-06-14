import XCTest
@testable import MatroskaDemux

final class MatroskaDemuxTests: XCTestCase {

    func testDemuxedPacketConstructs() {
        let p = DemuxedPacket(trackNumber: 1, codecID: "V_MPEGH/ISO/HEVC",
                              data: Data([0, 0, 0, 1]), ptsNanos: 0, isKeyframe: true)
        XCTAssertEqual(p.trackNumber, 1)
        XCTAssertEqual(p.codecID, "V_MPEGH/ISO/HEVC")
        XCTAssertTrue(p.isKeyframe)
        XCTAssertEqual(MatroskaTrackType.subtitle.rawValue, 17)
    }

    // MARK: - Lacing (RFC 9559 §6 worked example: 800 / 500 / 1000-byte frames)

    /// track=1, relTs=0, given `flags`, plus a body, framed as a (Simple)Block payload.
    private func blockPayload(flags: UInt8, body: [UInt8]) -> Data {
        Data([0x81, 0x00, 0x00, flags] + body)
    }

    private func frame(_ byte: UInt8, _ n: Int) -> [UInt8] { Array(repeating: byte, count: n) }

    func testXiphLacing() throws {
        // lace header: count-1=2; 800 = FF FF FF 23, 500 = FF F5; last (1000) by remainder.
        let body = [0x02, 0xFF, 0xFF, 0xFF, 0x23, 0xFF, 0xF5]
            + frame(0xAA, 800) + frame(0xBB, 500) + frame(0xCC, 1000)
        let block = try BlockParser.parse(blockPayload(flags: 0x02, body: body))   // 0x02 = Xiph
        XCTAssertEqual(block.frames.map(\.count), [800, 500, 1000])
        XCTAssertEqual(block.frames[0].first, 0xAA)
        XCTAssertEqual(block.frames[1].first, 0xBB)
        XCTAssertEqual(block.frames[2].first, 0xCC)
        XCTAssertEqual(block.trackNumber, 1)
        XCTAssertEqual(block.relativeTimestamp, 0)
    }

    func testEBMLLacing() throws {
        // count-1=2; first size 800 = VINT 0x43 0x20; delta -300 → 7891 = VINT 0x5E 0xD3; last by remainder.
        let body = [0x02, 0x43, 0x20, 0x5E, 0xD3]
            + frame(0xAA, 800) + frame(0xBB, 500) + frame(0xCC, 1000)
        let block = try BlockParser.parse(blockPayload(flags: 0x06, body: body))   // 0x06 = EBML
        XCTAssertEqual(block.frames.map(\.count), [800, 500, 1000])
    }

    func testFixedLacing() throws {
        let body = [0x02] + frame(0xAA, 100) + frame(0xBB, 100) + frame(0xCC, 100)
        let block = try BlockParser.parse(blockPayload(flags: 0x04, body: body))   // 0x04 = fixed
        XCTAssertEqual(block.frames.map(\.count), [100, 100, 100])
    }

    func testNoLacingKeyframe() throws {
        let block = try BlockParser.parse(blockPayload(flags: 0x80, body: frame(0xEE, 42)))
        XCTAssertEqual(block.frames.map(\.count), [42])
        XCTAssertTrue(block.isKeyframe)
    }

    // MARK: - Golden MKV round-trip (hand-built bytes, full demux)

    /// Encode an EBML element: id bytes + minimal size VINT + data.
    private func el(_ id: [UInt8], _ data: [UInt8]) -> [UInt8] { id + sizeVINT(data.count) + data }

    /// Minimal EBML Element Data Size VINT (shortest length that isn't the all-ones sentinel).
    private func sizeVINT(_ n: Int) -> [UInt8] {
        var L = 1
        while n >= (1 << (7 * L)) - 1 { L += 1 }
        var bytes = [UInt8](repeating: 0, count: L)
        var v = UInt64(n)
        for i in stride(from: L - 1, through: 0, by: -1) { bytes[i] = UInt8(v & 0xFF); v >>= 8 }
        bytes[0] |= UInt8(1 << (8 - L))
        return bytes
    }

    func testGoldenMKVRoundTrip() throws {
        let docType   = el([0x42, 0x82], Array("matroska".utf8))
        let ebmlHdr   = el([0x1A, 0x45, 0xDF, 0xA3], docType)

        let tsScale   = el([0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])           // 1,000,000
        let info      = el([0x15, 0x49, 0xA9, 0x66], tsScale)

        let trackNo   = el([0xD7], [0x01])
        let trackType = el([0x83], [0x01])                                    // video
        let codecID   = el([0x86], Array("V_MPEGH/ISO/HEVC".utf8))
        let pixW      = el([0xB0], [0x01, 0x40])                              // 320
        let pixH      = el([0xBA], [0xF0])                                    // 240
        let videoEl   = el([0xE0], pixW + pixH)
        let trackEnt  = el([0xAE], trackNo + trackType + codecID + videoEl)
        let tracks    = el([0x16, 0x54, 0xAE, 0x6B], trackEnt)

        let clusterTs = el([0xE7], [0x00])
        // SimpleBlock: track=1, relTs=0, flags=0x80 (keyframe, no lacing), 4-byte frame.
        let simpleBlk = el([0xA3], [0x81, 0x00, 0x00, 0x80, 0xDE, 0xAD, 0xBE, 0xEF])
        let cluster   = el([0x1F, 0x43, 0xB6, 0x75], clusterTs + simpleBlk)

        let segment   = el([0x18, 0x53, 0x80, 0x67], info + tracks + cluster)
        let file      = Data(ebmlHdr + segment)

        let demuxer = MatroskaDemuxer(data: file)
        try demuxer.parseHeaders()

        XCTAssertEqual(demuxer.docType, "matroska")
        XCTAssertEqual(demuxer.info.timestampScale, 1_000_000)
        XCTAssertEqual(demuxer.tracks.count, 1)
        let t = try XCTUnwrap(demuxer.tracks.first)
        XCTAssertEqual(t.number, 1)
        XCTAssertEqual(t.type, .video)
        XCTAssertEqual(t.codecID, "V_MPEGH/ISO/HEVC")
        XCTAssertEqual(t.video?.pixelWidth, 320)
        XCTAssertEqual(t.video?.pixelHeight, 240)

        let packets = try demuxer.readAllPackets()
        XCTAssertEqual(packets.count, 1)
        let p = try XCTUnwrap(packets.first)
        XCTAssertEqual(p.trackNumber, 1)
        XCTAssertEqual(p.codecID, "V_MPEGH/ISO/HEVC")
        XCTAssertEqual(p.ptsNanos, 0)
        XCTAssertTrue(p.isKeyframe)
        XCTAssertEqual(Array(p.data), [0xDE, 0xAD, 0xBE, 0xEF])
    }
}
