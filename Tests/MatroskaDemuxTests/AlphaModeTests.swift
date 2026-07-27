import XCTest
@testable import MatroskaDemux

/// `AlphaMode` (0x53C0) tells a consumer the track carries a per-block alpha stream. VP9-in-WebM keeps
/// alpha as a SECOND encoded stream inside `BlockAdditional`, so a decoder reading only the base block
/// produces a complete, plausible, fully opaque image — the failure is invisible without this flag.
final class AlphaModeTests: XCTestCase {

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
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    func testAlphaModeIsParsed() throws {
        guard let ffmpeg = tool("ffmpeg") else { throw XCTSkip("ffmpeg not installed") }
        let dir = FileManager.default.temporaryDirectory
        let alpha = dir.appendingPathComponent("\(UUID().uuidString).webm")
        let opaque = dir.appendingPathComponent("\(UUID().uuidString).webm")
        defer {
            try? FileManager.default.removeItem(at: alpha)
            try? FileManager.default.removeItem(at: opaque)
        }

        // yuva420p + -auto-alt-ref 0 is what makes libvpx-vp9 emit the alpha stream.
        try run(ffmpeg, ["-y",
                         "-f", "lavfi", "-i", "testsrc2=s=160x120:r=10:d=1",
                         "-f", "lavfi", "-i", "gradients=s=160x120:c0=black:c1=white:r=10:d=1",
                         "-filter_complex",
                         "[0:v]format=gbrp[b];[1:v]format=gray[a];[b][a]alphamerge,format=yuva420p[o]",
                         "-map", "[o]", "-c:v", "libvpx-vp9", "-pix_fmt", "yuva420p",
                         "-auto-alt-ref", "0", "-b:v", "200k", alpha.path])
        try run(ffmpeg, ["-y", "-f", "lavfi", "-i", "testsrc2=s=160x120:r=10:d=1",
                         "-c:v", "libvpx-vp9", "-b:v", "200k", opaque.path])

        for (url, expected) in [(alpha, true), (opaque, false)] {
            let demuxer = MatroskaDemuxer(data: try Data(contentsOf: url))
            try demuxer.parseHeaders()
            let track = try XCTUnwrap(demuxer.tracks.first { $0.type == .video })
            XCTAssertEqual(track.video?.hasAlpha, expected,
                           "hasAlpha for \(expected ? "alpha" : "opaque") source")
        }
    }
}
