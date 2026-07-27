//
// MatroskaWriter.swift — MatroskaMux
//
// Assembles a Matroska/WebM document: EBML header → Segment{ SeekHead, Info, Tracks, Clusters, Cues }.
//
// Two structural choices worth knowing:
//
//   • **Known sizes, no unknown-size masters.** Every master is emitted with its real size, which
//     means the Segment payload is assembled before the Segment header is written. The document is
//     built in memory. That matches the read side (`MatroskaDemuxer` takes a whole-file `Data`) and
//     is inherent anyway — Cues cannot be written until every Cluster position is known.
//
//   • **A Cluster per keyframe.** Cheap seeking, and it mirrors what real muxers do. A Block's
//     timestamp is a *signed 16-bit* offset from its Cluster, so a Cluster is also force-rolled
//     before that offset could overflow — with the default 1 ms tick that is ~32.7 s, which a
//     long take between keyframes would otherwise silently exceed.
//

import Foundation
import EBMLCore
import MatroskaDemux

public final class MatroskaWriter {

    // MARK: - Configuration

    private let tracksByNumber: [Int: MuxTrack]
    private let trackOrder: [MuxTrack]
    private let timestampScale: UInt64
    private let writingApp: String

    /// Roll a Cluster before a Block's relative timestamp could exceed `Int16`.
    private static let maxClusterSpanTicks: Int64 = Int64(Int16.max) - 1

    // MARK: - Accumulated state

    /// Encoded Cluster elements, back to back. Offsets recorded in `cuePoints` are relative to the
    /// start of this buffer and get rebased onto the Segment once the prefix length is known.
    private var clustersData = Data()

    private struct PendingCue {
        let timeTicks: Int64
        let trackNumber: Int
        /// Offset of the Cluster element within `clustersData`.
        let clusterOffset: Int
        /// Offset of the BlockGroup/SimpleBlock within that Cluster's *data*.
        let relativePosition: Int
    }
    private var cuePoints: [PendingCue] = []

    /// Children of the Cluster currently being built (Timestamp first, then blocks).
    private var clusterBody = EBMLWriter()
    private var clusterTicks: Int64 = 0
    private var clusterHasContent = false
    private var clusterPendingCues: [PendingCue] = []

    private var lastTicksByTrack: [Int: Int64] = [:]
    private var maxEndTicks: Double = 0

    // MARK: - Init

    /// - Parameters:
    ///   - tracks: the tracks to declare. At least one.
    ///   - timestampScaleNanos: nanoseconds per timestamp tick. The Matroska default, 1 ms, is what
    ///     browsers expect and is almost always right.
    ///   - writingApp: recorded in `Info` as `WritingApp`.
    public init(tracks: [MuxTrack],
                timestampScaleNanos: UInt64 = 1_000_000,
                writingApp: String = "matroska-swift") throws {
        guard !tracks.isEmpty else { throw MatroskaMuxError.noTracks }
        self.trackOrder = tracks
        self.tracksByNumber = Dictionary(uniqueKeysWithValues: tracks.map { ($0.number, $0) })
        self.timestampScale = timestampScaleNanos
        self.writingApp = writingApp
    }

    // MARK: - Frames

    /// Store one frame. Frames must arrive in non-decreasing presentation order per track.
    public func add(_ frame: MuxFrame) throws {
        guard let track = tracksByNumber[frame.trackNumber] else {
            throw MatroskaMuxError.unknownTrack(frame.trackNumber)
        }
        guard frame.ptsNanos >= 0 else { throw MatroskaMuxError.negativeTimestamp(frame.ptsNanos) }

        // Refuse the two ways alpha silently disappears. Both would produce a plausible file whose
        // transparency is simply absent — the exact failure this target exists to prevent.
        if frame.alpha != nil && !track.hasAlpha {
            throw MatroskaMuxError.alphaOnOpaqueTrack(track: track.number)
        }
        if frame.alpha == nil && track.hasAlpha {
            throw MatroskaMuxError.missingAlphaOnAlphaTrack(track: track.number, ptsNanos: frame.ptsNanos)
        }

        let ticks = Int64((Double(frame.ptsNanos) / Double(timestampScale)).rounded())
        if let previous = lastTicksByTrack[frame.trackNumber], ticks < previous {
            throw MatroskaMuxError.nonMonotonicTimestamp(
                track: frame.trackNumber,
                previousNanos: previous * Int64(timestampScale),
                frameNanos: frame.ptsNanos)
        }

        // A new Cluster on every keyframe, and unconditionally before the int16 block offset overflows.
        let wouldOverflow = clusterHasContent && (ticks - clusterTicks) > Self.maxClusterSpanTicks
        if !clusterHasContent || (frame.isKeyframe && clusterHasContent) || wouldOverflow {
            flushCluster()
            clusterTicks = ticks
            clusterBody = EBMLWriter()
            clusterBody.uint(MKID.timestamp, UInt64(ticks))
        }

        // Clamping here would write a plausible file with quietly wrong timing, so it's an error.
        // The cluster-roll above keeps the positive side in range; the negative side can only be
        // reached by interleaving a track whose frame predates the Cluster's own timestamp.
        let offset = ticks - clusterTicks
        guard let relative = Int16(exactly: offset) else {
            throw MatroskaMuxError.blockTimestampOutOfRange(track: frame.trackNumber,
                                                            offsetTicks: offset)
        }
        let blockPayload = Self.blockPayload(trackNumber: frame.trackNumber,
                                             relativeTicks: relative,
                                             flags: 0,
                                             frame: frame.data)
        let offsetInCluster = clusterBody.bytes.count

        if let alpha = frame.alpha {
            // BlockGroup is the only container that can carry BlockAdditions, so an alpha frame is
            // never a SimpleBlock. A plain Block has no keyframe flag either: keyframe-ness is
            // expressed by the *absence* of a ReferenceBlock.
            let previousTicks = lastTicksByTrack[frame.trackNumber]
            clusterBody.master(MKID.blockGroup) { group in
                group.binary(MKID.block, blockPayload)
                if let duration = frame.durationNanos {
                    group.uint(MKID.blockDuration, UInt64(Double(duration) / Double(self.timestampScale)))
                }
                group.master(MKID.blockAdditions) { additions in
                    additions.master(MKID.blockMore) { more in
                        more.uint(MKID.blockAddID, MKID.blockAddIDAlpha)
                        more.binary(MKID.blockAdditional, alpha)
                    }
                }
                if !frame.isKeyframe, let previousTicks {
                    group.int(MKID.referenceBlock, previousTicks - ticks)
                }
            }
        } else {
            var flags: UInt8 = 0
            if frame.isKeyframe { flags |= 0x80 }
            clusterBody.binary(MKID.simpleBlock,
                               Self.blockPayload(trackNumber: frame.trackNumber,
                                                 relativeTicks: relative,
                                                 flags: flags,
                                                 frame: frame.data))
        }

        clusterHasContent = true
        lastTicksByTrack[frame.trackNumber] = ticks

        if frame.isKeyframe {
            clusterPendingCues.append(PendingCue(timeTicks: ticks,
                                                 trackNumber: frame.trackNumber,
                                                 clusterOffset: clustersData.count,
                                                 relativePosition: offsetInCluster))
        }

        let endNanos = frame.ptsNanos + (frame.durationNanos ?? track.defaultDurationNanos ?? 0)
        maxEndTicks = max(maxEndTicks, Double(endNanos) / Double(timestampScale))
    }

    // MARK: - Finish

    /// Assemble the finished document.
    public func finish() -> Data {
        flushCluster()

        let header = encodedEBMLHeader()
        let info = encodedInfo()
        let tracks = encodedTracks()

        // The SeekHead's own length shifts every position it records, so pin it: SeekPositions are
        // written at a fixed 8 octets, which makes the encoded length independent of the values.
        // Build once with placeholders purely to learn that length, then again for real.
        let seekHeadLength = encodedSeekHead(infoPosition: 0, tracksPosition: 0, cuesPosition: 0).count
        let infoPosition = seekHeadLength
        let tracksPosition = infoPosition + info.count
        let clustersPosition = tracksPosition + tracks.count
        let cues = encodedCues(clustersPosition: clustersPosition)
        let cuesPosition = clustersPosition + clustersData.count
        let seekHead = encodedSeekHead(infoPosition: infoPosition,
                                       tracksPosition: tracksPosition,
                                       cuesPosition: cuesPosition)
        assert(seekHead.count == seekHeadLength, "SeekHead length must not depend on its values")

        var segmentPayload = Data()
        segmentPayload.reserveCapacity(seekHead.count + info.count + tracks.count
                                       + clustersData.count + cues.count)
        segmentPayload.append(seekHead)
        segmentPayload.append(info)
        segmentPayload.append(tracks)
        segmentPayload.append(clustersData)
        segmentPayload.append(cues)

        var out = EBMLWriter(reservingCapacity: header.count + segmentPayload.count + 16)
        out.append(header)
        out.element(MKID.segment, segmentPayload)
        return out.bytes
    }

    /// Assemble and write to `url`.
    public func write(to url: URL) throws {
        try finish().write(to: url, options: .atomic)
    }

    // MARK: - Element construction

    /// `[track VINT][int16 BE relative timestamp][flags]` + frame bytes — the (Simple)Block payload.
    /// The track number is a marker-bearing VINT, exactly as `BlockParser` reads it back.
    private static func blockPayload(trackNumber: Int,
                                     relativeTicks: Int16,
                                     flags: UInt8,
                                     frame: Data) -> Data {
        var payload = EBMLWriter.sizeVINT(UInt64(trackNumber))
        let raw = UInt16(bitPattern: relativeTicks)
        payload.append(UInt8(raw >> 8))
        payload.append(UInt8(raw & 0xFF))
        payload.append(flags)
        payload.append(frame)
        return payload
    }

    private func flushCluster() {
        guard clusterHasContent else { return }
        var writer = EBMLWriter()
        writer.element(MKID.cluster, clusterBody.bytes)
        // `CueRelativePosition` counts from the Cluster's DATA start, not from its ID — so the
        // offsets recorded against `clusterBody` are already in the right frame of reference and
        // must NOT be shifted past the Cluster header. (`CueClusterPosition`, by contrast, does
        // point at the Cluster's ID byte.)
        cuePoints.append(contentsOf: clusterPendingCues)
        clusterPendingCues.removeAll(keepingCapacity: true)
        clustersData.append(writer.bytes)
        clusterHasContent = false
    }

    private func encodedEBMLHeader() -> Data {
        var w = EBMLWriter()
        w.master(MKID.ebmlHeader) { h in
            h.uint(MKID.ebmlVersion, 1)
            h.uint(MKID.ebmlReadVersion, 1)
            h.uint(MKID.ebmlMaxIDLength, 4)
            h.uint(MKID.ebmlMaxSizeLength, 8)
            // "webm" is the profile browsers gate on. It also constrains the element set — every
            // element this writer emits, BlockAdditions and AlphaMode included, is within it.
            h.string(MKID.docType, "webm")
            h.uint(MKID.docTypeVersion, 2)
            h.uint(MKID.docTypeReadVersion, 2)
        }
        return w.bytes
    }

    private func encodedInfo() -> Data {
        var w = EBMLWriter()
        w.master(MKID.info) { i in
            i.uint(MKID.timestampScale, self.timestampScale)
            i.string(MKID.muxingApp, "matroska-swift")
            i.string(MKID.writingApp, self.writingApp)
            if self.maxEndTicks > 0 { i.float(MKID.duration, self.maxEndTicks) }
        }
        return w.bytes
    }

    private func encodedTracks() -> Data {
        var w = EBMLWriter()
        w.master(MKID.tracks) { ts in
            for track in self.trackOrder {
                ts.master(MKID.trackEntry) { t in
                    t.uint(MKID.trackNumber, UInt64(track.number))
                    t.uint(MKID.trackUID, track.uid)
                    t.uint(MKID.trackType, UInt64(track.type.rawValue))
                    // No lacing: every Block here holds exactly one frame, and a lace would have
                    // nowhere to put per-frame alpha anyway (BlockAdditional is per *block*).
                    t.uint(MKID.flagLacing, 0)
                    t.string(MKID.language, track.language)
                    t.string(MKID.codecID, track.codecID)
                    if let priv = track.codecPrivate { t.binary(MKID.codecPrivate, priv) }
                    if let d = track.defaultDurationNanos, d > 0 {
                        t.uint(MKID.defaultDuration, UInt64(d))
                    }
                    if track.hasAlpha { t.uint(MKID.maxBlockAdditionID, MKID.blockAddIDAlpha) }
                    if track.type == .video {
                        t.master(MKID.videoElement) { v in
                            v.uint(MKID.pixelWidth, UInt64(track.pixelWidth))
                            v.uint(MKID.pixelHeight, UInt64(track.pixelHeight))
                            // THE flag. Without it a decoder never looks in BlockAdditional and the
                            // alpha layer, however correctly written, is dead weight.
                            if track.hasAlpha { v.uint(MKID.alphaMode, 1) }
                        }
                    }
                }
            }
        }
        return w.bytes
    }

    private func encodedSeekHead(infoPosition: Int, tracksPosition: Int, cuesPosition: Int) -> Data {
        var w = EBMLWriter()
        w.master(MKID.seekHead) { sh in
            for (id, position) in [(MKID.info, infoPosition),
                                   (MKID.tracks, tracksPosition),
                                   (MKID.cues, cuesPosition)] {
                sh.master(MKID.seek) { s in
                    s.binary(MKID.seekID, EBMLWriter.idBytes(id))
                    // Fixed width so this element's length never depends on the value it carries.
                    s.uint(MKID.seekPosition, UInt64(position), minLength: 8)
                }
            }
        }
        return w.bytes
    }

    private func encodedCues(clustersPosition: Int) -> Data {
        guard !cuePoints.isEmpty else { return Data() }
        var w = EBMLWriter()
        w.master(MKID.cues) { cues in
            for cue in self.cuePoints {
                cues.master(MKID.cuePoint) { p in
                    p.uint(MKID.cueTime, UInt64(max(0, cue.timeTicks)))
                    p.master(MKID.cueTrackPositions) { tp in
                        tp.uint(MKID.cueTrack, UInt64(cue.trackNumber))
                        tp.uint(MKID.cueClusterPosition, UInt64(clustersPosition + cue.clusterOffset))
                        tp.uint(MKID.cueRelativePosition, UInt64(cue.relativePosition))
                    }
                }
            }
        }
        return w.bytes
    }
}
