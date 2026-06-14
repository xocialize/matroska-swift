# matroska-swift — CLAUDE.md

Pure-Swift, MIT, **parse-only** Matroska/WebM demuxer. Two products:

- **`EBMLCore`** — RFC 8794: `ByteReader` (cursor) + `EBMLReader` (VINT id/size, leaf value readers,
  element-header walker). Pure Foundation.
- **`MatroskaDemux`** — RFC 9559: schema IDs (`MKID`), `SegmentInfo`/`MatroskaTrack` model,
  `MatroskaDemuxer` (parse headers → walk Clusters → `DemuxedPacket`s), `BlockParser` (lacing).

## Invariants — keep these true

- **Foundation-only. No CoreMedia / AVFoundation.** Timestamps are emitted in **nanoseconds**
  (`DemuxedPacket.ptsNanos`), not `CMTime`. CMTime conversion + decode belong in `media-bridge`.
  Keeping this package framework-free is what makes it portable + OSS-worthy — don't add Apple deps.
- **Codec-blind / always-complete.** The demuxer must produce packets for *every* track regardless
  of decode support. Never fail on an unknown codec (that's the consumer's `SupportGate` job).
- **VINT rules:** Element **ID keeps** marker bits (canonical IDs like `0x1A45DFA3`); Element **size
  strips** them; size with all VINT_DATA bits set = **unknown size** (masters only).
- **H.264/HEVC are AVCC length-prefixed** in Matroska — pass block bytes through unchanged (NO
  Annex-B start-code reframing). Parameter sets come from `codecPrivate` (avcC/hvcC).
- **All frames in a lace share the block's start time.** `ptsNanos = (clusterTs + blockRelTs) * timestampScale`.
- Drive everything off IDs+sizes; **skip unknown elements** by size. Unknown-size masters
  (Segment/Cluster) terminate at a sibling/parent ID (`MKID.segmentLevel`) — see
  `forEachChild`/`atSegmentEnd` in `MatroskaDemuxer`.

## Licensing (hard constraint)

Clean-room from **RFC 8794 / RFC 9559 + libwebm (BSD)** only. **NEVER** read or copy `libebml`/
`libmatroska` (LGPL) or FFmpeg's `libavformat/matroska*.c` (LGPL/GPL).

## Build / test

```
swift build && swift test
```
Tests: hand-encoded RFC 8794 VINT examples; the spec's 800/500/1000 lacing worked example across all
four modes; a hand-built golden-MKV round-trip; and `FFprobeParityTests` (real ffmpeg-muxed MKV/WebM
vs ffprobe — **skips** when ffmpeg/ffprobe aren't on PATH, so the suite stays self-contained).

## Status & next

Phase 1 done. Remaining hardening: official Matroska test-suite (`test1–8.mkv`) breadth; an
audio-track real-file test (AAC/FLAC); Cues/seeking (deferred — not needed for linear demux). Plan:
`/Volumes/DEV_VOL1/ffmpeg_refactor/MEDIABRIDGE-PLAN.md`.
