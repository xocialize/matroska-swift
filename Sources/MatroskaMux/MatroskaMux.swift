//
// MatroskaMux.swift — MatroskaMux
//
// RFC 9559 Matroska/WebM *writer* — the mirror of `MatroskaDemux`, and specifically the half that
// makes transparent WebM possible.
//
// ## Why this target exists
//
// There are exactly two delivery formats for transparent video on the web. Apple platforms take
// `.mov` + HEVC-with-alpha; everything else (Chrome, Firefox, Edge) takes `.webm` + VP9-with-alpha.
// VP9 has no fourth plane: alpha is a SECOND, complete VP9 stream whose **luma plane carries the
// alpha channel**, stored per frame in the Matroska `BlockAdditional` element. Writing it therefore
// needs a muxer that can emit the full `BlockGroup → BlockAdditions → BlockMore → BlockAdditional`
// chain and set the track's `AlphaMode`. Neither libvpx nor `AVAssetWriter` will do it.
//
// The read side of exactly this shape already exists here — `MatroskaDemuxer` parses `AlphaMode`
// into `VideoProperties.hasAlpha`. This target is what makes the two symmetrical.
//
// ## Invariants carried over from the demuxer
//
// - **Foundation-only.** No CoreMedia / AVFoundation. Timestamps in **nanoseconds** at the API,
//   converted to TimestampScale ticks internally. The package stays portable.
// - **Codec-blind.** The muxer never inspects frame bytes; it stores what it is handed. Producing
//   the VP9 streams is the caller's job (see `vpx-swift`).
// - Element **IDs keep** marker bits; element **sizes** get them added. Shared `MKID` table, so the
//   read and write sides cannot drift.
//
// Clean-room from RFC 8794 / RFC 9559 + libwebm (BSD). No libebml/libmatroska, no FFmpeg source.
//

import Foundation
import MatroskaDemux   // shared `MKID` table + `MatroskaTrackType` — one model for read and write

/// What went wrong while muxing. Every case is a caller error the muxer refuses to paper over —
/// silently writing a file that *looks* right is the failure mode this whole target exists to avoid.
public enum MatroskaMuxError: Error, CustomStringConvertible {
    /// A frame named a track number that wasn't declared at init.
    case unknownTrack(Int)
    /// No tracks were declared.
    case noTracks
    /// Frame timestamps went backwards on a track. This writer stores frames in presentation order
    /// (no B-frames), so a decrease means the caller's ordering is wrong.
    case nonMonotonicTimestamp(track: Int, previousNanos: Int64, frameNanos: Int64)
    /// A frame carried an alpha payload for a track that didn't declare `hasAlpha` — the alpha would
    /// be written where no decoder would look for it.
    case alphaOnOpaqueTrack(track: Int)
    /// A track declared `hasAlpha` but a frame arrived without an alpha payload. Decoders treat a
    /// missing `BlockAdditional` as fully opaque, so this would punch a hole in the transparency.
    case missingAlphaOnAlphaTrack(track: Int, ptsNanos: Int64)
    /// Negative PTS, which Matroska cannot represent here.
    case negativeTimestamp(Int64)
    /// A Block's offset from its Cluster didn't fit the signed 16-bit field. Reachable by
    /// interleaving a track whose frame predates the Cluster timestamp by more than ~32 s.
    case blockTimestampOutOfRange(track: Int, offsetTicks: Int64)

    public var description: String {
        switch self {
        case .unknownTrack(let n):
            return "frame references undeclared track \(n)"
        case .noTracks:
            return "muxer needs at least one track"
        case .nonMonotonicTimestamp(let t, let p, let f):
            return "track \(t): timestamp went backwards (\(p) ns → \(f) ns); frames must be in presentation order"
        case .alphaOnOpaqueTrack(let t):
            return "track \(t) has an alpha payload but was not declared hasAlpha — AlphaMode would be unset and the layer unreachable"
        case .missingAlphaOnAlphaTrack(let t, let pts):
            return "track \(t) declared hasAlpha but the frame at \(pts) ns carries none — that frame would decode fully opaque"
        case .negativeTimestamp(let ns):
            return "negative timestamp \(ns) ns cannot be written"
        case .blockTimestampOutOfRange(let t, let offset):
            return "track \(t): block offset \(offset) ticks does not fit Matroska's signed 16-bit block timestamp"
        }
    }
}

/// A track to declare in the `Tracks` element.
public struct MuxTrack: Sendable {
    /// Matroska track number (1-based; 1 is conventional for the first track).
    public var number: Int
    /// Stable identifier for the track. Any non-zero value; defaults to the track number.
    public var uid: UInt64
    public var type: MatroskaTrackType
    /// e.g. `"V_VP9"`. Stored verbatim — the muxer is codec-blind.
    public var codecID: String
    public var codecPrivate: Data?
    /// Nominal frame interval, written as `DefaultDuration`. Lets a player derive frame rate.
    public var defaultDurationNanos: Int64?
    public var language: String

    // Video
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Sets `AlphaMode` = 1 and `MaxBlockAdditionID` = 1. Every frame on this track must then carry
    /// an `alpha` payload, which is written as `BlockAdditional` with `BlockAddID` 1.
    public var hasAlpha: Bool

    public init(number: Int = 1,
                uid: UInt64? = nil,
                type: MatroskaTrackType = .video,
                codecID: String,
                codecPrivate: Data? = nil,
                pixelWidth: Int = 0,
                pixelHeight: Int = 0,
                hasAlpha: Bool = false,
                defaultDurationNanos: Int64? = nil,
                language: String = "und") {
        self.number = number
        self.uid = uid ?? UInt64(number)
        self.type = type
        self.codecID = codecID
        self.codecPrivate = codecPrivate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.hasAlpha = hasAlpha
        self.defaultDurationNanos = defaultDurationNanos
        self.language = language
    }
}

/// One frame to store. The inverse of `DemuxedPacket`, plus the alpha payload that
/// `DemuxedPacket` has no field for yet.
public struct MuxFrame: Sendable {
    public var trackNumber: Int
    /// The encoded elementary-stream bytes. Never inspected.
    public var data: Data
    public var ptsNanos: Int64
    public var isKeyframe: Bool
    public var durationNanos: Int64?
    /// The second encoded stream for this frame — for VP9 alpha, a complete VP9 packet whose luma
    /// plane is the alpha channel. Written as `BlockAdditional` under `BlockAddID` 1.
    public var alpha: Data?

    public init(trackNumber: Int = 1,
                data: Data,
                ptsNanos: Int64,
                isKeyframe: Bool,
                durationNanos: Int64? = nil,
                alpha: Data? = nil) {
        self.trackNumber = trackNumber
        self.data = data
        self.ptsNanos = ptsNanos
        self.isKeyframe = isKeyframe
        self.durationNanos = durationNanos
        self.alpha = alpha
    }
}
