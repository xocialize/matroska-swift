// swift-tools-version: 6.2
import PackageDescription

// matroska-swift — a pure-Swift, permissive (MIT) Matroska / WebM demuxer + muxer.
//
//   EBMLCore      RFC 8794: VINT reader + schema-driven element walker (skips unknown IDs), and
//                 the mirrored `EBMLWriter`.
//   MatroskaDemux RFC 9559: Info/Tracks/Cues model + (Simple)Block + four lacing modes; emits
//                 codec-blind elementary packets with nanosecond timestamps.
//   MatroskaMux   RFC 9559 write side: Segment/Info/Tracks/Clusters/Cues, and the
//                 BlockGroup→BlockAdditions→BlockAdditional chain plus AlphaMode that
//                 transparent VP9 WebM requires. Depends on MatroskaDemux for the shared `MKID`
//                 table and track model — one table, so read and write cannot drift apart.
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
        .library(name: "MatroskaMux", targets: ["MatroskaMux"]),
    ],
    targets: [
        .target(name: "EBMLCore"),
        .target(name: "MatroskaDemux", dependencies: ["EBMLCore"]),
        .target(name: "MatroskaMux", dependencies: ["EBMLCore", "MatroskaDemux"]),
        .testTarget(name: "EBMLCoreTests", dependencies: ["EBMLCore"]),
        .testTarget(name: "MatroskaDemuxTests", dependencies: ["MatroskaDemux"]),
        .testTarget(name: "MatroskaMuxTests", dependencies: ["MatroskaMux", "MatroskaDemux"]),
    ]
)
