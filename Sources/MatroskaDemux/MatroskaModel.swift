//
// MatroskaModel.swift — MatroskaDemux
//
// Decoded header structs. Timestamps are kept in TimestampScale ticks at the source and exposed in
// nanoseconds; no CoreMedia dependency.
//

import Foundation

public struct VideoProperties: Sendable, Equatable {
    public var pixelWidth: Int = 0
    public var pixelHeight: Int = 0
    /// The track declares a per-block alpha stream (`AlphaMode` = 1).
    ///
    /// VP9-in-WebM carries alpha as a SECOND encoded stream inside each block's `BlockAdditional`,
    /// not as a fourth plane — so a decoder reading only the base block gets a complete, plausible,
    /// and fully opaque image. Surfacing the flag lets a consumer notice that rather than silently
    /// flattening transparency.
    public var hasAlpha: Bool = false
}

public struct AudioProperties: Sendable, Equatable {
    public var samplingFrequency: Double = 0
    public var channels: Int = 1
    public var bitDepth: Int = 0
}

public struct MatroskaTrack: Sendable, Equatable {
    public var number: Int = 0
    public var type: MatroskaTrackType = .other
    public var codecID: String = ""
    /// avcC / hvcC / AudioSpecificConfig / OpusHead / STREAMINFO — codec init bytes.
    public var codecPrivate: Data?
    public var video: VideoProperties?
    public var audio: AudioProperties?
    public var codecDelayNanos: Int64 = 0      // Opus pre-skip (ns)
    public var seekPreRollNanos: Int64 = 0      // Opus seek pre-roll (ns)
    public var defaultDurationNanos: Int64?
}

/// Segment `Info`: the timing reference for the whole file.
public struct SegmentInfo: Sendable, Equatable {
    /// Nanoseconds per timestamp tick (default 1,000,000 ⇒ millisecond granularity).
    public var timestampScale: UInt64 = 1_000_000
    /// Duration in TimestampScale ticks (a float element). 0 if absent.
    public var durationTicks: Double = 0

    public var durationNanos: Int64 { Int64(durationTicks * Double(timestampScale)) }
}
