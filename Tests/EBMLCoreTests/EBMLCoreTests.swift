import XCTest
@testable import EBMLCore

final class EBMLCoreTests: XCTestCase {
    func testVINTLengthFromLeadByte() {
        XCTAssertEqual(vintLength(leadByte: 0x80), 1)   // 1xxxxxxx
        XCTAssertEqual(vintLength(leadByte: 0x40), 2)   // 01xxxxxx
        XCTAssertEqual(vintLength(leadByte: 0x20), 3)   // 001xxxxx
        XCTAssertEqual(vintLength(leadByte: 0x10), 4)
        XCTAssertEqual(vintLength(leadByte: 0x01), 8)   // 00000001
        XCTAssertNil(vintLength(leadByte: 0x00))        // invalid
    }
}
