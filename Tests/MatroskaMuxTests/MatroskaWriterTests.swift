//
// MatroskaWriterTests.swift — MatroskaMuxTests
//
// Mux → demux round trips. The frame payloads here are synthetic byte patterns, not real VP9: this
// layer is codec-blind, so what must be proven is that every byte handed in comes back out attached
// to the right frame, timestamp and track — and, above all, that the alpha layer survives the trip
// through `BlockAdditional`. Real VP9 alpha is proven end to end in vpx-swift.
//

import XCTest
import EBMLCore
import MatroskaDemux
@testable import MatroskaMux

final class MatroskaWriterTests: XCTestCase {

    /// A distinguishable payload per frame, so a mix-up shows up as a mismatch rather than passing.
    private func payload(_ seed: UInt8, count: Int = 64) -> Data {
        Data((0..<count).map { UInt8(($0 &* 7 &+ Int(seed)) & 0xFF) })
    }

    private func alphaTrack() -> MuxTrack {
        MuxTrack(number: 1, codecID: "V_VP9", pixelWidth: 64, pixelHeight: 48,
                 hasAlpha: true, defaultDurationNanos: 40_000_000)
    }

    // MARK: - Alpha round trip

    func testAlphaLayerSurvivesTheRoundTrip() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        let frameCount = 12
        for i in 0..<frameCount {
            try writer.add(MuxFrame(data: payload(UInt8(i)),
                                    ptsNanos: Int64(i) * 40_000_000,
                                    isKeyframe: i == 0,
                                    alpha: payload(UInt8(200 &+ i), count: 32)))
        }
        let document = writer.finish()

        let demuxer = MatroskaDemuxer(data: document)
        try demuxer.parseHeaders()

        XCTAssertEqual(demuxer.docType, "webm")
        XCTAssertEqual(demuxer.info.timestampScale, 1_000_000)
        XCTAssertEqual(demuxer.tracks.count, 1)

        let track = try XCTUnwrap(demuxer.tracks.first)
        XCTAssertEqual(track.number, 1)
        XCTAssertEqual(track.codecID, "V_VP9")
        XCTAssertEqual(track.type, .video)
        XCTAssertEqual(track.defaultDurationNanos, 40_000_000)
        XCTAssertEqual(track.video?.pixelWidth, 64)
        XCTAssertEqual(track.video?.pixelHeight, 48)
        XCTAssertEqual(track.video?.hasAlpha, true, "AlphaMode must be set or no decoder looks for alpha")

        let packets = try demuxer.readAllPackets()
        XCTAssertEqual(packets.count, frameCount)
        for (i, packet) in packets.enumerated() {
            XCTAssertEqual(packet.trackNumber, 1)
            XCTAssertEqual(packet.codecID, "V_VP9")
            XCTAssertEqual(packet.ptsNanos, Int64(i) * 40_000_000, "PTS at frame \(i)")
            XCTAssertEqual(packet.isKeyframe, i == 0, "keyframe flag at frame \(i)")
            XCTAssertEqual(packet.data, payload(UInt8(i)), "colour payload at frame \(i)")
            XCTAssertEqual(packet.blockAdditional, payload(UInt8(200 &+ i), count: 32),
                           "alpha payload at frame \(i)")
        }
    }

    /// The distinguishing test: an opaque file must NOT come back claiming alpha. A writer that
    /// hardcoded `AlphaMode` would sail through the test above.
    func testOpaqueTrackDoesNotClaimAlpha() throws {
        let track = MuxTrack(number: 1, codecID: "V_VP9", pixelWidth: 64, pixelHeight: 48,
                             hasAlpha: false, defaultDurationNanos: 40_000_000)
        let writer = try MatroskaWriter(tracks: [track])
        for i in 0..<4 {
            try writer.add(MuxFrame(data: payload(UInt8(i)),
                                    ptsNanos: Int64(i) * 40_000_000,
                                    isKeyframe: i == 0))
        }
        let demuxer = MatroskaDemuxer(data: writer.finish())
        try demuxer.parseHeaders()
        XCTAssertEqual(demuxer.tracks.first?.video?.hasAlpha, false)

        let packets = try demuxer.readAllPackets()
        XCTAssertEqual(packets.count, 4)
        XCTAssertTrue(packets.allSatisfy { $0.blockAdditional == nil })
        // Opaque frames should use the compact SimpleBlock form.
        XCTAssertTrue(elementIDs(in: writer.finish()).contains(MKID.simpleBlock))
        XCTAssertFalse(elementIDs(in: writer.finish()).contains(MKID.blockAdditions))
    }

    // MARK: - Structure

    func testAlphaFramesUseBlockGroupsWithTheFullAdditionsChain() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        for i in 0..<3 {
            try writer.add(MuxFrame(data: payload(UInt8(i)), ptsNanos: Int64(i) * 40_000_000,
                                    isKeyframe: i == 0, alpha: payload(UInt8(99), count: 16)))
        }
        let ids = elementIDs(in: writer.finish())
        for required in [MKID.blockGroup, MKID.block, MKID.blockAdditions,
                         MKID.blockMore, MKID.blockAddID, MKID.blockAdditional, MKID.alphaMode] {
            XCTAssertTrue(ids.contains(required),
                          "missing 0x\(String(required, radix: 16, uppercase: true))")
        }
        // BlockAdditions live only in a BlockGroup; a SimpleBlock cannot carry them.
        XCTAssertFalse(ids.contains(MKID.simpleBlock))
    }

    /// Non-keyframes must carry a ReferenceBlock — inside a BlockGroup that is the *only* signal of
    /// keyframe-ness, so omitting it would mark every frame a random-access point.
    func testKeyframeSignallingUsesReferenceBlockPresence() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        for i in 0..<5 {
            try writer.add(MuxFrame(data: payload(UInt8(i)), ptsNanos: Int64(i) * 40_000_000,
                                    isKeyframe: i == 0, alpha: payload(UInt8(9), count: 8)))
        }
        let demuxer = MatroskaDemuxer(data: writer.finish())
        try demuxer.parseHeaders()
        let flags = try demuxer.readAllPackets().map(\.isKeyframe)
        XCTAssertEqual(flags, [true, false, false, false, false])
    }

    func testEveryKeyframeStartsItsOwnCluster() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        for i in 0..<9 {
            try writer.add(MuxFrame(data: payload(UInt8(i)), ptsNanos: Int64(i) * 40_000_000,
                                    isKeyframe: i % 3 == 0, alpha: payload(UInt8(7), count: 8)))
        }
        let document = writer.finish()
        XCTAssertEqual(elementIDs(in: document).filter { $0 == MKID.cluster }.count, 3)

        // Timestamps must survive being spread across clusters — each cluster rebases its blocks.
        let demuxer = MatroskaDemuxer(data: document)
        try demuxer.parseHeaders()
        XCTAssertEqual(try demuxer.readAllPackets().map(\.ptsNanos),
                       (0..<9).map { Int64($0) * 40_000_000 })
    }

    func testCuesPointAtRealClusterPositions() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        for i in 0..<9 {
            try writer.add(MuxFrame(data: payload(UInt8(i)), ptsNanos: Int64(i) * 40_000_000,
                                    isKeyframe: i % 3 == 0, alpha: payload(UInt8(7), count: 8)))
        }
        let document = writer.finish()
        let segmentDataStart = try segmentDataOffset(of: document)

        var cueCount = 0
        for (clusterPosition, relativePosition) in try cuePositions(in: document) {
            cueCount += 1
            // CueClusterPosition is relative to the Segment's data start and points at the
            // Cluster's ID byte.
            let reader = EBMLReader(data: document)
            try reader.seek(to: segmentDataStart + clusterPosition)
            let cluster = try reader.readElementHeader()
            XCTAssertEqual(cluster.id, MKID.cluster, "CueClusterPosition must land on a Cluster")

            // CueRelativePosition counts from the Cluster's DATA start, not from its ID.
            try reader.seek(to: cluster.dataStart + relativePosition)
            let block = try reader.readElementHeader()
            XCTAssertTrue(block.id == MKID.blockGroup || block.id == MKID.simpleBlock,
                          "CueRelativePosition must land on a BlockGroup/SimpleBlock, got "
                          + "0x\(String(block.id, radix: 16, uppercase: true))")
        }
        XCTAssertEqual(cueCount, 3)
    }

    func testSeekHeadPositionsResolve() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        try writer.add(MuxFrame(data: payload(1), ptsNanos: 0, isKeyframe: true,
                                alpha: payload(2, count: 8)))
        let document = writer.finish()
        let segmentDataStart = try segmentDataOffset(of: document)

        var resolved: [UInt32] = []
        try walk(document) { header, reader, path in
            guard header.id == MKID.seekPosition, path.contains(MKID.seekHead) else { return }
            let position = try reader.readUInt(Int(header.size))
            let target = EBMLReader(data: document)
            try target.seek(to: segmentDataStart + Int(position))
            resolved.append(try target.readElementHeader().id)
        }
        XCTAssertEqual(resolved, [MKID.info, MKID.tracks, MKID.cues])
    }

    // MARK: - Refusals

    func testWriterRefusesToSilentlyDropOrStrandAlpha() throws {
        let opaque = try MatroskaWriter(tracks: [MuxTrack(number: 1, codecID: "V_VP9",
                                                          pixelWidth: 4, pixelHeight: 4)])
        XCTAssertThrowsError(try opaque.add(MuxFrame(data: payload(1), ptsNanos: 0,
                                                     isKeyframe: true, alpha: payload(2)))) {
            guard case MatroskaMuxError.alphaOnOpaqueTrack = $0 else {
                return XCTFail("expected alphaOnOpaqueTrack, got \($0)")
            }
        }

        let transparent = try MatroskaWriter(tracks: [alphaTrack()])
        XCTAssertThrowsError(try transparent.add(MuxFrame(data: payload(1), ptsNanos: 0,
                                                          isKeyframe: true))) {
            guard case MatroskaMuxError.missingAlphaOnAlphaTrack = $0 else {
                return XCTFail("expected missingAlphaOnAlphaTrack, got \($0)")
            }
        }
    }

    func testWriterRejectsOutOfOrderAndUnknownTracks() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        try writer.add(MuxFrame(data: payload(0), ptsNanos: 1_000_000_000, isKeyframe: true,
                                alpha: payload(1, count: 8)))
        XCTAssertThrowsError(try writer.add(MuxFrame(data: payload(1), ptsNanos: 500_000_000,
                                                     isKeyframe: false, alpha: payload(2, count: 8)))) {
            guard case MatroskaMuxError.nonMonotonicTimestamp = $0 else {
                return XCTFail("expected nonMonotonicTimestamp, got \($0)")
            }
        }
        XCTAssertThrowsError(try writer.add(MuxFrame(trackNumber: 9, data: payload(1),
                                                     ptsNanos: 2_000_000_000, isKeyframe: false,
                                                     alpha: payload(2, count: 8)))) {
            guard case MatroskaMuxError.unknownTrack = $0 else {
                return XCTFail("expected unknownTrack, got \($0)")
            }
        }
        XCTAssertThrowsError(try MatroskaWriter(tracks: []))
    }

    /// A gap longer than the signed-16-bit block timestamp must roll a new Cluster rather than wrap.
    func testLongGapRollsAClusterInsteadOfOverflowing() throws {
        let writer = try MatroskaWriter(tracks: [alphaTrack()])
        let times: [Int64] = [0, 1_000_000_000, 60_000_000_000, 120_000_000_000]
        for (i, pts) in times.enumerated() {
            try writer.add(MuxFrame(data: payload(UInt8(i)), ptsNanos: pts,
                                    isKeyframe: i == 0, alpha: payload(UInt8(50 &+ i), count: 8)))
        }
        let document = writer.finish()
        XCTAssertGreaterThan(elementIDs(in: document).filter { $0 == MKID.cluster }.count, 1)

        let demuxer = MatroskaDemuxer(data: document)
        try demuxer.parseHeaders()
        XCTAssertEqual(try demuxer.readAllPackets().map(\.ptsNanos), times)
    }

    // MARK: - Test-local EBML walk
    //
    // Deliberately independent of `MatroskaDemuxer`: asserting the muxer's output with the demuxer
    // alone would let a matched pair of bugs pass. These helpers read raw structure.

    private static let masters: Set<UInt32> = [
        MKID.ebmlHeader, MKID.segment, MKID.seekHead, MKID.seek, MKID.info, MKID.tracks,
        MKID.trackEntry, MKID.videoElement, MKID.audioElement, MKID.cluster, MKID.blockGroup,
        MKID.blockAdditions, MKID.blockMore, MKID.cues, MKID.cuePoint, MKID.cueTrackPositions,
    ]

    private func walk(_ document: Data,
                      _ visit: (EBMLElementHeader, EBMLReader, [UInt32]) throws -> Void) throws {
        let reader = EBMLReader(data: document)
        func recurse(end: Int, path: [UInt32]) throws {
            while reader.position < end {
                let header = try reader.readElementHeader()
                guard let dataEnd = header.dataEnd, dataEnd <= end else { return }
                try visit(header, reader, path)
                if Self.masters.contains(header.id) {
                    try reader.seek(to: header.dataStart)
                    try recurse(end: dataEnd, path: path + [header.id])
                }
                try reader.seek(to: dataEnd)
            }
        }
        try recurse(end: document.count, path: [])
    }

    private func elementIDs(in document: Data) -> [UInt32] {
        var ids: [UInt32] = []
        try? walk(document) { header, _, _ in ids.append(header.id) }
        return ids
    }

    private func segmentDataOffset(of document: Data) throws -> Int {
        let reader = EBMLReader(data: document)
        let header = try reader.readElementHeader()          // EBML
        try reader.seek(to: try XCTUnwrap(header.dataEnd))
        let segment = try reader.readElementHeader()
        XCTAssertEqual(segment.id, MKID.segment)
        return segment.dataStart
    }

    /// Every `(CueClusterPosition, CueRelativePosition)` pair in the document.
    private func cuePositions(in document: Data) throws -> [(Int, Int)] {
        var clusterPositions: [Int] = []
        var relativePositions: [Int] = []
        try walk(document) { header, reader, path in
            guard path.contains(MKID.cues) else { return }
            switch header.id {
            case MKID.cueClusterPosition:  clusterPositions.append(Int(try reader.readUInt(Int(header.size))))
            case MKID.cueRelativePosition: relativePositions.append(Int(try reader.readUInt(Int(header.size))))
            default: break
            }
        }
        XCTAssertEqual(clusterPositions.count, relativePositions.count)
        return Array(zip(clusterPositions, relativePositions))
    }
}
