// swift-tools-version: 6.2
import PackageDescription

// matroska-swift — a pure-Swift, permissive (MIT) Matroska / WebM demuxer.
//
//   EBMLCore      RFC 8794: VINT reader + schema-driven element walker (skips unknown IDs).
//   MatroskaDemux RFC 9559: Info/Tracks/Cues model + (Simple)Block + four lacing modes; emits
//                 codec-blind elementary packets with nanosecond timestamps.
//
// Foundation-only — NO Apple media frameworks (timestamps are nanoseconds, not CoreMedia), so the
// demuxer is portable and reusable on its own. Native decode (VideoToolbox/AudioToolbox) and
// CMTime conversion live in the `media-bridge` package that consumes this one. Clean-room from the
// RFCs + libwebm (BSD); no libebml/libmatroska (LGPL) source. See MEDIABRIDGE-PLAN.md.
let package = Package(
    name: "matroska-swift",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EBMLCore", targets: ["EBMLCore"]),
        .library(name: "MatroskaDemux", targets: ["MatroskaDemux"]),
    ],
    targets: [
        .target(name: "EBMLCore"),
        .target(name: "MatroskaDemux", dependencies: ["EBMLCore"]),
        .testTarget(name: "EBMLCoreTests", dependencies: ["EBMLCore"]),
        .testTarget(name: "MatroskaDemuxTests", dependencies: ["MatroskaDemux"]),
    ]
)
