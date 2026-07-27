//
// MatroskaDemux.swift — MatroskaDemux
//
// RFC 9559 Matroska/WebM model + demuxer over EBMLCore. Produces codec-blind elementary packets
// with **nanosecond** timestamps (CoreMedia conversion happens in media-bridge). This layer is
// **always complete**: it must successfully produce packets for every track regardless of whether
// the codec is natively decodable downstream — unsupported codecs are surfaced by media-bridge's
// SupportGate, never failed here.
//
// Phase 1–2 of MEDIABRIDGE-PLAN.md.
//

import Foundation
import EBMLCore

/// Matroska TrackType element values.
public enum MatroskaTrackType: Int, Sendable {
    case video = 1
    case audio = 2
    case subtitle = 17
    case other = 0
}

/// A demuxed elementary packet — codec-agnostic. For H.264/HEVC the `data` is AVCC length-prefixed
/// (as stored in Matroska), ready to hand to VideoToolbox without Annex-B reframing.
public struct DemuxedPacket: Sendable {
    public let trackNumber: Int
    public let codecID: String            // e.g. "V_MPEG4/ISO/AVC", "V_MPEGH/ISO/HEVC", "A_OPUS"
    public let data: Data                 // one frame's elementary stream bytes
    public let ptsNanos: Int64            // absolute PTS in ns = (clusterTs + blockRelTs) * timestampScale
    public let durationNanos: Int64?
    public let isKeyframe: Bool
    public let discardPaddingNanos: Int64?
    /// The block's `BlockAdditional` payload under `BlockAddID` 1 — for a VP9 track with
    /// `AlphaMode` set, a SECOND complete VP9 packet whose luma plane is this frame's alpha channel.
    /// `nil` when the block carries no additions (the overwhelmingly common, opaque case).
    ///
    /// Only `BlockAddID` 1 is surfaced: it is the one value with an assigned meaning here, and
    /// passing through arbitrary IDs would invite a consumer to treat some other codec's side data
    /// as alpha.
    public let blockAdditional: Data?

    public init(trackNumber: Int, codecID: String, data: Data, ptsNanos: Int64,
                durationNanos: Int64? = nil, isKeyframe: Bool = false,
                discardPaddingNanos: Int64? = nil, blockAdditional: Data? = nil) {
        self.trackNumber = trackNumber
        self.codecID = codecID
        self.data = data
        self.ptsNanos = ptsNanos
        self.durationNanos = durationNanos
        self.isKeyframe = isKeyframe
        self.discardPaddingNanos = discardPaddingNanos
        self.blockAdditional = blockAdditional
    }
}

// TODO(Phase 1–2):
//   - SegmentParser: Info (TimestampScale default 1,000,000 ns; Duration), Tracks (TrackEntry →
//     number/type/codecID/codecPrivate, Video{w,h,crop,rotation}, Audio{rate,channels,bitDepth},
//     CodecDelay, SeekPreRoll), optional Cues (time→offset index for seeking).
//   - Cluster walker → (Simple)Block parse: track-number VINT, int16 relative ts, flags byte,
//     and ALL FOUR lacing modes (none / Xiph 255-accumulation / EBML signed-delta / fixed).
//   - Absolute timestamp: ptsNanos = (clusterTimestamp + blockRelativeTs) * timestampScale.
//   - Parity: element tree vs. mkvinfo; lace frame sizes vs. mkvextract (incl. the spec's
//     800/500/1000-byte worked example).
