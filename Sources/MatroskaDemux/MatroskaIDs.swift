//
// MatroskaIDs.swift — MatroskaDemux
//
// The subset of RFC 9559 element IDs matroska-swift recognizes. Unknown IDs are skipped by size on
// read, so this table only needs the elements we actually consume — plus the ones `MatroskaMux`
// emits, which is why it is `public`: a spec constant table is stable by definition, and one shared
// table is the only way the read and write sides cannot drift apart.
//
// IDs keep their VINT marker bits.
//

public enum MKID {
    // Top level
    public static let ebmlHeader: UInt32         = 0x1A45DFA3
    public static let ebmlVersion: UInt32        = 0x4286
    public static let ebmlReadVersion: UInt32    = 0x42F7
    public static let ebmlMaxIDLength: UInt32    = 0x42F2
    public static let ebmlMaxSizeLength: UInt32  = 0x42F3
    public static let docType: UInt32            = 0x4282
    public static let docTypeVersion: UInt32     = 0x4287
    public static let docTypeReadVersion: UInt32 = 0x4285
    public static let segment: UInt32            = 0x18538067

    // Segment-level
    public static let seekHead: UInt32     = 0x114D9B74
    public static let seek: UInt32         = 0x4DBB
    public static let seekID: UInt32       = 0x53AB
    public static let seekPosition: UInt32 = 0x53AC
    public static let info: UInt32         = 0x1549A966
    public static let tracks: UInt32       = 0x1654AE6B
    public static let cluster: UInt32      = 0x1F43B675
    public static let cues: UInt32         = 0x1C53BB6B
    public static let chapters: UInt32     = 0x1043A770
    public static let tags: UInt32         = 0x1254C367
    public static let attachments: UInt32  = 0x1941A469

    // Info
    public static let timestampScale: UInt32 = 0x2AD7B1
    public static let duration: UInt32       = 0x4489
    public static let muxingApp: UInt32      = 0x4D80
    public static let writingApp: UInt32     = 0x5741

    // Tracks
    public static let trackEntry: UInt32      = 0xAE
    public static let trackNumber: UInt32     = 0xD7
    public static let trackUID: UInt32        = 0x73C5
    public static let trackType: UInt32       = 0x83
    public static let flagLacing: UInt32      = 0x9C
    public static let language: UInt32        = 0x22B59C
    public static let codecID: UInt32         = 0x86
    public static let codecPrivate: UInt32    = 0x63A2
    public static let codecDelay: UInt32      = 0x56AA
    public static let seekPreRoll: UInt32     = 0x56BB
    public static let defaultDuration: UInt32 = 0x23E383
    /// Highest `BlockAddID` this track uses — 1 when the track carries a VP9 alpha layer.
    public static let maxBlockAdditionID: UInt32 = 0x55EE
    public static let videoElement: UInt32    = 0xE0
    public static let pixelWidth: UInt32      = 0xB0
    public static let pixelHeight: UInt32     = 0xBA
    /// 1 = the track carries a second, alpha-only encoded stream in each block's
    /// `BlockAdditional`. Absent/0 = opaque.
    public static let alphaMode: UInt32       = 0x53C0
    public static let audioElement: UInt32    = 0xE1
    public static let samplingFrequency: UInt32 = 0xB5
    public static let channels: UInt32        = 0x9F
    public static let bitDepth: UInt32        = 0x6264

    // Cluster
    public static let timestamp: UInt32       = 0xE7   // Cluster base time (in TimestampScale ticks)
    public static let simpleBlock: UInt32     = 0xA3
    public static let blockGroup: UInt32      = 0xA0
    public static let block: UInt32           = 0xA1
    public static let blockDuration: UInt32   = 0x9B
    public static let referenceBlock: UInt32  = 0xFB
    public static let discardPadding: UInt32  = 0x75A2
    /// BlockGroup → BlockAdditions → BlockMore → (BlockAddID, BlockAdditional). This chain is where
    /// VP9 stores alpha: a SECOND complete VP9 stream whose luma plane IS the alpha channel.
    public static let blockAdditions: UInt32  = 0x75A1
    public static let blockMore: UInt32       = 0xA6
    public static let blockAddID: UInt32      = 0xEE
    public static let blockAdditional: UInt32 = 0xA5
    /// The `BlockAddID` value reserved for the alpha layer.
    public static let blockAddIDAlpha: UInt64 = 1

    // Cues
    public static let cuePoint: UInt32            = 0xBB
    public static let cueTime: UInt32             = 0xB3
    public static let cueTrackPositions: UInt32   = 0xB7
    public static let cueTrack: UInt32            = 0xF7
    public static let cueClusterPosition: UInt32  = 0xF1
    public static let cueRelativePosition: UInt32 = 0xF0

    /// Segment-level IDs — used to detect the end of an unknown-size Cluster (a sibling appears).
    public static let segmentLevel: Set<UInt32> = [
        seekHead, info, tracks, cluster, cues, chapters, tags, attachments,
    ]
}
