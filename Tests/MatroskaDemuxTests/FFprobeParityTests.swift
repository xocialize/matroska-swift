import XCTest
@testable import MatroskaDemux

/// Parity against a real ffmpeg-muxed MKV, checked vs. ffprobe ground truth. Skips when ffmpeg/
/// ffprobe aren't installed, so the suite stays self-contained on CI. This is the test that
/// exercises real-world robustness: unknown-size Segment/Cluster, SeekHead/Cues/Tags, real codec
/// private data — none of which a hand-built golden file covers.
final class FFprobeParityTests: XCTestCase {

    private func tool(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"] {
            let p = dir + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    @discardableResult
    private func run(_ exe: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    func testRealMKVMatchesFFprobe() throws {
        guard let ffmpeg = tool("ffmpeg"), let ffprobe = tool("ffprobe") else {
            throw XCTSkip("ffmpeg/ffprobe not installed")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mkv")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 12-frame 320×240 H.264 in Matroska.
        try run(ffmpeg, ["-y", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=24:duration=0.5",
                         "-c:v", "libx264", "-pix_fmt", "yuv420p", tmp.path])

        let nbPackets = Int(try run(ffprobe,
            ["-v", "error", "-select_streams", "v:0", "-count_packets",
             "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", tmp.path])
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1

        let demuxer = MatroskaDemuxer(data: try Data(contentsOf: tmp))
        try demuxer.parseHeaders()
        XCTAssertEqual(demuxer.docType, "matroska")

        let v = try XCTUnwrap(demuxer.tracks.first { $0.type == .video })
        XCTAssertEqual(v.codecID, "V_MPEG4/ISO/AVC")
        XCTAssertEqual(v.video?.pixelWidth, 320)
        XCTAssertEqual(v.video?.pixelHeight, 240)
        XCTAssertNotNil(v.codecPrivate, "avcC should be present")

        let videoPackets = try demuxer.readAllPackets().filter { $0.trackNumber == v.number }
        XCTAssertEqual(videoPackets.count, nbPackets, "demuxed frame count vs ffprobe")
        XCTAssertTrue(videoPackets.first?.isKeyframe ?? false, "first frame is a keyframe")
        XCTAssertTrue(videoPackets.dropFirst().allSatisfy { $0.ptsNanos >= 0 })
    }

    /// "WebM for free": identical EBML/Matroska machinery, only the DocType + codec tag differ. Also
    /// proves the demuxer is codec-blind — it produces packets for VP9 (a decode-*deferred* codec)
    /// without failing; decode support is media-bridge's SupportGate concern, not the parser's.
    func testRealWebMDemuxesDeferredCodec() throws {
        guard let ffmpeg = tool("ffmpeg"), let ffprobe = tool("ffprobe") else {
            throw XCTSkip("ffmpeg/ffprobe not installed")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).webm")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try run(ffmpeg, ["-y", "-f", "lavfi", "-i", "testsrc=size=160x120:rate=24:duration=0.25",
                         "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", tmp.path])

        let nbPackets = Int(try run(ffprobe,
            ["-v", "error", "-select_streams", "v:0", "-count_packets",
             "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", tmp.path])
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1

        let demuxer = MatroskaDemuxer(data: try Data(contentsOf: tmp))
        try demuxer.parseHeaders()
        XCTAssertEqual(demuxer.docType, "webm")
        let v = try XCTUnwrap(demuxer.tracks.first { $0.type == .video })
        XCTAssertEqual(v.codecID, "V_VP9")
        XCTAssertEqual(v.video?.pixelWidth, 160)

        let pkts = try demuxer.readAllPackets().filter { $0.trackNumber == v.number }
        XCTAssertEqual(pkts.count, nbPackets, "VP9 still demuxes — parser is codec-blind")
    }
}
