//
// MatroskaIDs.swift — MatroskaDemux
//
// The subset of RFC 9559 element IDs an importer must recognize. Unknown IDs are skipped by size,
// so this table only needs the elements we actually consume. IDs keep their VINT marker bits.
//

enum MKID {
    // Top level
    static let ebmlHeader: UInt32      = 0x1A45DFA3
    static let docType: UInt32         = 0x4282
    static let segment: UInt32         = 0x18538067

    // Segment-level
    static let seekHead: UInt32        = 0x114D9B74
    static let info: UInt32            = 0x1549A966
    static let tracks: UInt32          = 0x1654AE6B
    static let cluster: UInt32         = 0x1F43B675
    static let cues: UInt32            = 0x1C53BB6B
    static let chapters: UInt32        = 0x1043A770
    static let tags: UInt32            = 0x1254C367
    static let attachments: UInt32     = 0x1941A469

    // Info
    static let timestampScale: UInt32  = 0x2AD7B1
    static let duration: UInt32        = 0x4489

    // Tracks
    static let trackEntry: UInt32      = 0xAE
    static let trackNumber: UInt32     = 0xD7
    static let trackType: UInt32       = 0x83
    static let codecID: UInt32         = 0x86
    static let codecPrivate: UInt32    = 0x63A2
    static let codecDelay: UInt32      = 0x56AA
    static let seekPreRoll: UInt32     = 0x56BB
    static let defaultDuration: UInt32 = 0x23E383
    static let videoElement: UInt32    = 0xE0
    static let pixelWidth: UInt32      = 0xB0
    static let pixelHeight: UInt32     = 0xBA
    /// 1 = the track carries a second, alpha-only encoded stream in each block's
    /// `BlockAdditional`. Absent/0 = opaque.
    static let alphaMode: UInt32       = 0x53C0
    static let audioElement: UInt32    = 0xE1
    static let samplingFrequency: UInt32 = 0xB5
    static let channels: UInt32        = 0x9F
    static let bitDepth: UInt32        = 0x6264

    // Cluster
    static let timestamp: UInt32       = 0xE7   // Cluster base time (in TimestampScale ticks)
    static let simpleBlock: UInt32     = 0xA3
    static let blockGroup: UInt32      = 0xA0
    static let block: UInt32           = 0xA1
    static let blockDuration: UInt32   = 0x9B
    static let referenceBlock: UInt32  = 0xFB
    static let discardPadding: UInt32  = 0x75A2

    /// Segment-level IDs — used to detect the end of an unknown-size Cluster (a sibling appears).
    static let segmentLevel: Set<UInt32> = [
        seekHead, info, tracks, cluster, cues, chapters, tags, attachments,
    ]
}
