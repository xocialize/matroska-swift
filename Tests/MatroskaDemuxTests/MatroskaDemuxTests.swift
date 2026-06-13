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
}
