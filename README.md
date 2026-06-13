# matroska-swift

A pure-Swift, permissively-licensed (**MIT**) **Matroska / WebM demuxer**. Parse-only: it turns a
`.mkv` / `.webm` byte stream into codec-tagged elementary packets with correct timestamps. It does
**not** decode — native decode (VideoToolbox/AudioToolbox) lives in a consuming package.

```
EBMLCore       RFC 8794 — VINT reader + schema-driven element walker (skips unknown IDs)
MatroskaDemux  RFC 9559 — Info/Tracks/Cues model + (Simple)Block + 4 lacing modes →
               DemuxedPacket { trackNumber, codecID, data, ptsNanos, isKeyframe, … }
```

## Design

- **Foundation-only.** No Apple media frameworks; timestamps are emitted in **nanoseconds**, not
  `CMTime`, so the demuxer is portable and reusable on its own.
- **Always complete / codec-blind.** The demuxer produces packets for *every* track regardless of
  downstream decode support; unsupported codecs are surfaced by the consumer, never failed here.
- **Forward-compatible.** Unknown EBML elements are skipped by size, so new/odd files still parse.
- **WebM for free.** WebM is byte-identical EBML/Matroska structure — same reader, walker, block and
  lacing logic; only the codec tag differs.

## Status

Scaffold (Phase 0). Implementation is phased — see `MEDIABRIDGE-PLAN.md`. The EBML reader/walker and
the (Simple)Block + lacing logic land in Phase 1, validated for byte-exact parity against
`mkvinfo` / `mkvextract` on the Matroska test suite.

## Licensing

MIT © 2026 xocialize. Clean-room implementation from RFC 8794 / RFC 9559 and **libwebm** (BSD) only —
deliberately **not** derived from `libebml`/`libmatroska` (LGPL) or FFmpeg's matroska demuxer.

## Requirements

macOS 14+ (the consuming `media-bridge` package needs it for native Opus); the parser itself is
plain Swift + Foundation.
