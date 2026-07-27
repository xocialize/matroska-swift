//
// MatroskaDemuxer.swift — MatroskaDemux
//
// Drives EBMLCore over a Matroska/WebM document: parses the EBML header (DocType), Segment Info
// (TimestampScale/Duration) and Tracks up front, then walks Clusters → (Simple)Blocks → codec-blind
// `DemuxedPacket`s with absolute nanosecond timestamps. Everything is driven off element IDs and
// sizes (never positional assumptions); unknown elements are skipped, and unknown-size masters
// (Segment/Cluster) terminate when a sibling/parent ID appears.
//

import Foundation
import EBMLCore

public final class MatroskaDemuxer {

    public enum DemuxError: Error { case notMatroska(String) }

    private let ebml: EBMLReader

    public private(set) var docType: String = ""
    public private(set) var info = SegmentInfo()
    public private(set) var tracks: [MatroskaTrack] = []

    private var segmentDataEnd: Int?     // nil ⇒ unknown-size Segment (to EOF)
    private var firstClusterStart: Int?

    public init(data: Data) { ebml = EBMLReader(data: data) }

    // MARK: - Header parse

    /// Parse EBML header + Segment Info + Tracks; records where the first Cluster begins.
    public func parseHeaders() throws {
        // EBML header.
        let header = try ebml.readElementHeader()
        guard header.id == MKID.ebmlHeader, let hEnd = header.dataEnd else {
            throw DemuxError.notMatroska("missing EBML header")
        }
        try forEachChild(parentDataEnd: hEnd, stopIDs: []) { h in
            if h.id == MKID.docType { self.docType = try self.ebml.readString(Int(h.size)) }
        }
        guard docType == "matroska" || docType == "webm" else {
            throw DemuxError.notMatroska("DocType '\(docType)'")
        }

        // Segment.
        let segment = try ebml.readElementHeader()
        guard segment.id == MKID.segment else { throw DemuxError.notMatroska("missing Segment") }
        segmentDataEnd = segment.dataEnd

        // Walk Segment children until the first Cluster (Tracks precede Clusters by convention).
        while !atSegmentEnd() {
            let save = ebml.position
            guard let h = try? ebml.readElementHeader() else { break }
            switch h.id {
            case MKID.info:    try parseInfo(h)
            case MKID.tracks:  try parseTracks(h)
            case MKID.cluster:
                firstClusterStart = h.headerStart
                try ebml.seek(to: save)            // leave the cluster for readAllPackets
                return
            default:
                try skipTo(h)
            }
        }
    }

    // MARK: - Packets

    /// Walk every Cluster from the first onward, producing packets in file order.
    public func readAllPackets() throws -> [DemuxedPacket] {
        guard let start = firstClusterStart else { return [] }
        try ebml.seek(to: start)
        let trackByNumber = Dictionary(uniqueKeysWithValues: tracks.map { ($0.number, $0) })
        var packets: [DemuxedPacket] = []

        while !atSegmentEnd() {
            guard let h = try? ebml.readElementHeader() else { break }
            if h.id == MKID.cluster {
                try parseCluster(h, trackByNumber: trackByNumber, into: &packets)
            } else {
                try skipTo(h)                      // trailing Cues / Tags / etc.
            }
        }
        return packets
    }

    // MARK: - Info / Tracks

    private func parseInfo(_ h: EBMLElementHeader) throws {
        try forEachChild(parentDataEnd: h.dataEnd, stopIDs: MKID.segmentLevel) { e in
            switch e.id {
            case MKID.timestampScale: self.info.timestampScale = try self.ebml.readUInt(Int(e.size))
            case MKID.duration:       self.info.durationTicks = try self.ebml.readFloat(Int(e.size))
            default: break
            }
        }
    }

    private func parseTracks(_ h: EBMLElementHeader) throws {
        try forEachChild(parentDataEnd: h.dataEnd, stopIDs: MKID.segmentLevel) { e in
            guard e.id == MKID.trackEntry else { return }
            var track = MatroskaTrack()
            try self.forEachChild(parentDataEnd: e.dataEnd, stopIDs: [MKID.trackEntry]) { f in
                switch f.id {
                case MKID.trackNumber:  track.number = Int(try self.ebml.readUInt(Int(f.size)))
                case MKID.trackType:
                    track.type = MatroskaTrackType(rawValue: Int(try self.ebml.readUInt(Int(f.size)))) ?? .other
                case MKID.codecID:      track.codecID = try self.ebml.readString(Int(f.size))
                case MKID.codecPrivate: track.codecPrivate = try self.ebml.reader.readBytes(Int(f.size))
                case MKID.codecDelay:   track.codecDelayNanos = Int64(try self.ebml.readUInt(Int(f.size)))
                case MKID.seekPreRoll:  track.seekPreRollNanos = Int64(try self.ebml.readUInt(Int(f.size)))
                case MKID.defaultDuration: track.defaultDurationNanos = Int64(try self.ebml.readUInt(Int(f.size)))
                case MKID.videoElement:
                    var v = VideoProperties()
                    try self.forEachChild(parentDataEnd: f.dataEnd, stopIDs: []) { g in
                        switch g.id {
                        case MKID.pixelWidth:  v.pixelWidth = Int(try self.ebml.readUInt(Int(g.size)))
                        case MKID.pixelHeight: v.pixelHeight = Int(try self.ebml.readUInt(Int(g.size)))
                        case MKID.alphaMode:   v.hasAlpha = (try self.ebml.readUInt(Int(g.size))) != 0
                        default: break
                        }
                    }
                    track.video = v
                case MKID.audioElement:
                    var a = AudioProperties()
                    try self.forEachChild(parentDataEnd: f.dataEnd, stopIDs: []) { g in
                        switch g.id {
                        case MKID.samplingFrequency: a.samplingFrequency = try self.ebml.readFloat(Int(g.size))
                        case MKID.channels:          a.channels = Int(try self.ebml.readUInt(Int(g.size)))
                        case MKID.bitDepth:          a.bitDepth = Int(try self.ebml.readUInt(Int(g.size)))
                        default: break
                        }
                    }
                    track.audio = a
                default: break
                }
            }
            self.tracks.append(track)
        }
    }

    // MARK: - Cluster

    private func parseCluster(_ h: EBMLElementHeader, trackByNumber: [Int: MatroskaTrack],
                              into packets: inout [DemuxedPacket]) throws {
        var clusterTs: Int64 = 0
        let scale = Int64(info.timestampScale)

        func emit(_ block: ParsedBlock, keyframeOverride: Bool?, discardPad: Int64?,
                  blockAdditional: Data?) {
            let codecID = trackByNumber[block.trackNumber]?.codecID ?? ""
            let ptsNanos = (clusterTs + Int64(block.relativeTimestamp)) * scale
            let kf = keyframeOverride ?? block.isKeyframe
            for (index, frame) in block.frames.enumerated() {
                // BlockAdditional is a property of the BLOCK, not of a frame, so a laced block has
                // no way to express one addition per frame. Rather than duplicate the payload onto
                // every frame (which for alpha would claim one frame's transparency for all of
                // them), attach it to the first only. Alpha tracks set FlagLacing 0 in practice —
                // our own muxer refuses to lace them at all.
                packets.append(DemuxedPacket(
                    trackNumber: block.trackNumber, codecID: codecID, data: frame,
                    ptsNanos: ptsNanos, durationNanos: nil, isKeyframe: kf,
                    discardPaddingNanos: discardPad,
                    blockAdditional: index == 0 ? blockAdditional : nil))
            }
        }

        try forEachChild(parentDataEnd: h.dataEnd, stopIDs: MKID.segmentLevel) { e in
            switch e.id {
            case MKID.timestamp:
                clusterTs = Int64(try self.ebml.readUInt(Int(e.size)))
            case MKID.simpleBlock:
                // A SimpleBlock cannot carry BlockAdditions — that is the whole reason an alpha
                // frame must be wrapped in a BlockGroup.
                let payload = try self.ebml.reader.readBytes(Int(e.size))
                emit(try BlockParser.parse(payload), keyframeOverride: nil, discardPad: nil,
                     blockAdditional: nil)
            case MKID.blockGroup:
                try self.parseBlockGroup(e, emit: emit)
            default:
                break
            }
        }
    }

    private func parseBlockGroup(_ h: EBMLElementHeader,
                                 emit: (ParsedBlock, Bool?, Int64?, Data?) -> Void) throws {
        var parsed: ParsedBlock?
        var hasReference = false
        var discardPad: Int64?
        var additional: Data?
        try forEachChild(parentDataEnd: h.dataEnd, stopIDs: []) { e in
            switch e.id {
            case MKID.block:
                parsed = try BlockParser.parse(try self.ebml.reader.readBytes(Int(e.size)))
            case MKID.referenceBlock:
                hasReference = true
                _ = try self.ebml.readInt(Int(e.size))
            case MKID.discardPadding:
                discardPad = try self.ebml.readInt(Int(e.size))
            case MKID.blockAdditions:
                additional = try self.parseBlockAdditions(e)
            default: break
            }
        }
        if let p = parsed {
            // A plain Block has no keyframe flag: it's a keyframe iff there's no ReferenceBlock.
            emit(p, !hasReference, discardPad, additional)
        }
    }

    /// BlockAdditions → BlockMore{ BlockAddID, BlockAdditional }. Returns the payload stored under
    /// `BlockAddID` 1 — the alpha layer for a VP9 track with `AlphaMode` set. Other IDs are ignored.
    ///
    /// `BlockAddID` **defaults to 1 when absent**, so a BlockMore with only a BlockAdditional still
    /// counts; treating the missing element as "no ID" would drop alpha from a spec-legal file.
    private func parseBlockAdditions(_ h: EBMLElementHeader) throws -> Data? {
        var found: Data?
        try forEachChild(parentDataEnd: h.dataEnd, stopIDs: []) { more in
            guard more.id == MKID.blockMore else { return }
            var addID: UInt64 = MKID.blockAddIDAlpha
            var payload: Data?
            try self.forEachChild(parentDataEnd: more.dataEnd, stopIDs: []) { e in
                switch e.id {
                case MKID.blockAddID:      addID = try self.ebml.readUInt(Int(e.size))
                case MKID.blockAdditional: payload = try self.ebml.reader.readBytes(Int(e.size))
                default: break
                }
            }
            if addID == MKID.blockAddIDAlpha, let payload { found = payload }
        }
        return found
    }

    // MARK: - Walk helpers

    private func atSegmentEnd() -> Bool {
        if let end = segmentDataEnd { return ebml.position >= end }
        return ebml.isAtEnd
    }

    /// Iterate the children of a master. For a known-size parent, stop at its data end. For an
    /// unknown-size parent (`parentDataEnd == nil`), stop at EOF or when a `stopIDs` sibling appears
    /// (rewinding so the caller's loop can pick it up).
    private func forEachChild(parentDataEnd: Int?, stopIDs: Set<UInt32>,
                              _ body: (EBMLElementHeader) throws -> Void) throws {
        while true {
            if let end = parentDataEnd { if ebml.position >= end { break } }
            else if ebml.isAtEnd { break }

            let save = ebml.position
            guard let h = try? ebml.readElementHeader() else { break }
            if parentDataEnd == nil, stopIDs.contains(h.id) {
                try ebml.seek(to: save)
                break
            }
            try body(h)
            // Ensure we land on the next sibling even if `body` didn't consume the data (or a
            // recursive walk stopped short). Unknown-size children must be fully consumed by `body`.
            if let de = h.dataEnd, ebml.position < de { try ebml.seek(to: de) }
        }
    }

    private func skipTo(_ h: EBMLElementHeader) throws {
        if let end = h.dataEnd { try ebml.seek(to: end) }
    }
}
