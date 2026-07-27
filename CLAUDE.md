# matroska-swift — CLAUDE.md

Pure-Swift, MIT Matroska/WebM **demuxer + muxer**. Three products:

- **`EBMLCore`** — RFC 8794: `ByteReader` (cursor) + `EBMLReader` (VINT id/size, leaf value readers,
  element-header walker), and the mirrored `EBMLWriter`. Pure Foundation.
- **`MatroskaDemux`** — RFC 9559: schema IDs (`MKID`), `SegmentInfo`/`MatroskaTrack` model,
  `MatroskaDemuxer` (parse headers → walk Clusters → `DemuxedPacket`s), `BlockParser` (lacing).
- **`MatroskaMux`** — RFC 9559 write side: `MatroskaWriter` emits EBML header → Segment{SeekHead,
  Info, Tracks, Clusters, Cues}, including the `BlockGroup → BlockAdditions → BlockMore →
  BlockAdditional` chain and `AlphaMode` that transparent VP9 WebM requires. Depends on
  `MatroskaDemux` for the shared `MKID` table and track model — **one table, so read and write
  cannot drift apart.**

## Transparent WebM — why the mux side exists

VP9 has no alpha plane. A transparent WebM stores alpha as a **second complete VP9 stream** whose
luma plane is the alpha channel, per frame in `BlockAdditional` (`BlockAddID` 1), with the track's
`AlphaMode` = 1. Nothing else on macOS writes this, and it is the only transparent-video format
non-Apple browsers accept. The encoder that produces those two streams lives in `vpx-swift`; this
package is codec-blind and only stores what it is handed.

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

### Write side specifically

- **Known sizes only.** Masters are built child-first and emitted with a real size; the writer never
  produces an unknown-size element. Unknown-size masters can only be terminated by sibling-ID
  detection, which is the fragile path on the read side — don't create work for it.
- **Sentinel avoidance in size VINTs.** An all-ones VINT_DATA *is* "unknown size", so the usable
  maximum for an L-octet size is 2^(7L) − 2. 127 must be written in two octets, not one.
  `EBMLWriter.sizeVINT` handles this; an encoder that doesn't writes an unknown-size element where a
  real size was meant.
- **`CueClusterPosition` points at the Cluster's ID byte; `CueRelativePosition` counts from the
  Cluster's DATA start.** They are not in the same frame of reference. Both are relative to the
  Segment's data start / the Cluster's data start respectively.
- **A Cluster per keyframe**, plus a forced roll before a Block's *signed 16-bit* offset from its
  Cluster could overflow (~32.7 s at the default 1 ms tick).
- **The muxer refuses to lose alpha silently.** An alpha payload on a non-`hasAlpha` track, or a
  missing one on a `hasAlpha` track, is an error — both would produce a plausible file whose
  transparency is simply absent, which is the exact failure this target exists to prevent.
- **No lacing on write.** `BlockAdditional` is per *block*, so a lace has nowhere to put per-frame
  alpha. (On read, a laced block's addition is attached to the first frame only, for the same reason.)

## Licensing (hard constraint)

Clean-room from **RFC 8794 / RFC 9559 + libwebm (BSD)** only. **NEVER** read or copy `libebml`/
`libmatroska` (LGPL) or FFmpeg's `libavformat/matroska*.c` (LGPL/GPL).

## Build / test

```
swift build --build-system swiftbuild && swift test --build-system swiftbuild
```
`--build-system swiftbuild` is required in this stack.

Tests: hand-encoded RFC 8794 VINT examples; the spec's 800/500/1000 lacing worked example across all
four modes; a hand-built golden-MKV round-trip; `FFprobeParityTests` and the alpha tests (real
ffmpeg-muxed MKV/WebM — **skip** when ffmpeg/ffprobe aren't on PATH, so the suite stays
self-contained); and mux→demux round trips.

Two habits worth keeping in the mux tests: assert the writer's output with a **test-local EBML walk**
as well as with `MatroskaDemuxer` (asserting the muxer with the demuxer alone lets a matched pair of
bugs pass), and always test alpha against an **opaque** counterpart so a writer that hardcoded
`AlphaMode` couldn't pass.

## Status & next

Phase 1 done; write side (`MatroskaMux`) landed for transparent-WebM export. `BlockAdditional` is now
parsed as well as written (`DemuxedPacket.blockAdditional`, `BlockAddID` 1 only — passing arbitrary
IDs through would invite a consumer to treat some other codec's side data as alpha).

Remaining hardening: official Matroska test-suite (`test1–8.mkv`) breadth; an audio-track real-file
test (AAC/FLAC); audio muxing (the writer is video-shaped today — audio tracks can be declared but
Opus/Vorbis interleaving is untested); read-side Cues/seeking. Plan:
`/Volumes/DEV_VOL1/ffmpeg_refactor/MEDIABRIDGE-PLAN.md`.
