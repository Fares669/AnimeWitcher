# On-demand shader preview

The single shader preview in enhancement settings uses the original
`assets/images/anime4k_sample.jpg`. It opens on demand for the active
**Anime4K** or **Hybrid** configuration. There is no separate per-engine
image comparison dialog, sample picker or directory of pre-rendered results.
The divider reveals two views of the same, identically framed sample;
moving it does not decode an image, change playback settings or rerun inference.

The still renderer is independent of the episode player. It caps the longest
prepared input edge at 256 pixels while preserving its aspect ratio; 2×
has a maximum edge of 512. The 1× Hybrid route uses only Anime4K Restore S.
At 2× it runs Restore S and the chosen CuNNy2 NVL checkpoint. A caller
supplying the installed Anime4K pipeline previews those exact resolved stages
(including playback's lower-tier fallback), not a different bundled chain.

Apple uses a Metal one-shot. The source-size native API omits output dimensions;
the explicit output-size API requires exactly 2×. The libmpv one-shot submits
a finite repetition of the same BT.601 test frame to a private, exact-size
offscreen render target and reads that target, not a decoded-video screenshot.
Hybrid requires execution evidence for its restore and enlargement stages in
order. Unavailable or failed processing does not masquerade as an enhanced
image. Temporary input/output files are cleaned up after each request.

The original still is bundled; no effect runs just because the settings
page is open. Shipped CuNNy assets are the five NVL shader/Metal pairs
and their NVL-only admission data. DS and SOFT weights are development
fixtures, not assets in the distributed application. No new signed IPA or
phone battery result can be inferred from uncompressed asset sizes.
