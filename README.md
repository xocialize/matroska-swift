# matroska-swift

A pure-Swift, permissively-licensed (**MIT**) **Matroska / WebM demuxer and muxer**. It turns a
`.mkv` / `.webm` byte stream into codec-tagged elementary packets with correct timestamps, and back
again. It does **not** decode or encode — the codec work lives in consuming packages.

```
EBMLCore       RFC 8794 — VINT reader + schema-driven element walker (skips unknown IDs),
               and the mirrored EBMLWriter
MatroskaDemux  RFC 9559 — Info/Tracks/Cues model + (Simple)Block + 4 lacing modes →
               DemuxedPacket { trackNumber, codecID, data, ptsNanos, isKeyframe, blockAdditional, … }
MatroskaMux    RFC 9559 — MatroskaWriter: EBML header → Segment{SeekHead, Info, Tracks,
               Clusters, Cues}, incl. BlockGroup/BlockAdditions and AlphaMode
```

## Transparent WebM

`MatroskaMux` exists to write the container half of **VP9-with-alpha** — the only transparent-video
format Chrome, Firefox and Edge accept. VP9 has no alpha plane: transparency is a **second complete
VP9 stream** whose luma plane is the alpha channel, stored per frame in `BlockAdditional`
(`BlockAddID` 1) with the track's `AlphaMode` set to 1.

```swift
let writer = try MatroskaWriter(tracks: [
    MuxTrack(codecID: "V_VP9", pixelWidth: 640, pixelHeight: 360, hasAlpha: true)
])
try writer.add(MuxFrame(data: colourPacket, ptsNanos: pts, isKeyframe: true, alpha: alphaPacket))
try writer.write(to: url)
```

The muxer is codec-blind — producing those two VP9 streams is
[vpx-swift](https://github.com/xocialize/vpx-swift)'s job. It does, however, refuse to write an alpha
payload onto a track that didn't declare `hasAlpha`, or to omit one from a track that did: both
produce a plausible file whose transparency is silently absent.

## Design

- **Foundation-only.** No Apple media frameworks; timestamps are in **nanoseconds**, not `CMTime`,
  so the package is portable and reusable on its own.
- **Always complete / codec-blind.** The demuxer produces packets for *every* track regardless of
  downstream decode support; unsupported codecs are surfaced by the consumer, never failed here.
  The muxer likewise never inspects frame bytes.
- **Forward-compatible.** Unknown EBML elements are skipped by size, so new/odd files still parse.
- **One ID table.** `MKID` is shared by the read and write sides, so they cannot drift apart.
- **Known sizes on write.** Masters are built child-first and emitted with real sizes — no
  unknown-size elements, which are the fragile case for any parser.
- **WebM for free.** WebM is byte-identical EBML/Matroska structure — same reader, walker, block and
  lacing logic; only the codec tag and DocType differ.

## Status

Demux and mux both working, tested against real ffmpeg-produced files in both directions. Remaining
hardening: official Matroska test-suite (`test1–8.mkv`) breadth; an audio-track real-file test; audio
muxing (the writer is video-shaped today); read-side Cues/seeking.

## Licensing

MIT © 2026 xocialize. Clean-room implementation from RFC 8794 / RFC 9559 and **libwebm** (BSD) only —
deliberately **not** derived from `libebml`/`libmatroska` (LGPL) or FFmpeg's matroska demuxer.

## Requirements

macOS 14+ (the consuming `media-bridge` package needs it for native Opus); the parser itself is
plain Swift + Foundation.
