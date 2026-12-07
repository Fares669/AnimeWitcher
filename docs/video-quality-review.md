# Video quality review: implementation, evidence and limits

Historical report for its stated revision; current playback uses Anime4K and optional Adaptive Lines only.

Base: `6de51af95ca7e86635d9621267b040f13b5ea350` on `feature/cunny-upscaling`. This is a pipeline and validation change; original Anime4K and CuNNy model parameters are unchanged. No production release or main-branch merge is implied by an unsigned iOS Preview.

## Findings and changes

| Independent question | Outcome |
| -- | -- |
| Does VyseTV use stronger or different weights? | Regular is M and high is VL, both restore-only. Equal-tier M/VL files are byte-identical. At 1× the matched M comparison was within 1 RGB8 code. [Routes and reference controls](video-quality-routes.md). |
| Can Classic Metal receive a pre-sized frame and mistake its size for the drawable? | Yes, the previous Apple bridge used MediaKit's texture size as output. The new route uses a decoder-sized RGB grid and the fitted physical drawable separately. Geometry/source/rotation/SAR changes invalidate stale state; unsupported shapes fall back. Hybrid native-size processing still performs restoration and can scale that result without running an NVL model. [MediaKit integration](anime4k-metal-parity.md). |
| Is the filter actually used? | Controllable geometry runs Lanczos3 with widened support when minifying, soft anti-ringing where supported, and identity bypass. Native reuses the axis tables and one two-axis scratch surface; the CuNNy path avoids a full materialized 2× RGB surface where possible. Shader network interpolation is unchanged. Readback alone is not proof of renderer behavior. [Scaler coverage](video-presentation-lanczos.md). |
| Can Clamp darken due to a transfer mismatch? | A controlled 1.5× libplacebo sigmoid intervention found −1.7415 mean limited-range luma codes and a 16-code peak versus same-domain Clamp (0 at native size or encoded scaling). Do not copy the darker look: keep original statistics and compare in encoded space. This cannot identify the cause of the submitted screenshots. [Color, depth, and precision](anime4k-quality/color-and-clamp.md). |
| Can line contrast be tuned without changing weights? | Five optional levels, default Off. The SDR-only source-sized stage supports its own use with upscaling Off and is inserted between original Clamp statistics and restoration when they are present. Dark/flat areas have protections; Hybrid fuses work without a new full-frame intermediate. See [adaptive proof and limitations](../tool/adaptive_lines/README.md). |

## What the software tests do and do not recommend

- Test examples, not guarantees: on a clean 480p shot, Off plus Lanczos improved 38.27→39.07 dB and edge error 0.0132→0.0114. On the CRF38 720p shot, existing A/S was 26.98 dB and the new matched GLSL A/S was 26.84 dB; the regular VyseTV chain scored 27.31 dB. On a blurred 1080p shot, A/S remained 40.45 dB versus VyseTV M at 39.75 dB. Source-first and display-first each won different cases. Neither a uniform win nor a uniform regression follows from those points.
- Isolated Linux software timing is not mobile timing. In limited valid samples of the 720p motion fixture, A/S stock averaged 293 ms and ~335 MiB peak process RSS; A/S with Lanczos alone 396 ms/~326 MiB; final A/S with medium line darkening 453 ms/~353 MiB. Timing is CPU software, with possible run-to-run variance. No GPU usage, mobile dropped-frame, power, or thermal number is inferred.
- Leave line darkening Off by default. If desired, start at Light and compare actual hair, lashes and dark gradients in motion; do not treat darker output or higher edge magnitude as recovery of missing detail.
- On Apple, mpv still performs decode and source RGB conversion; eligible opaque SDR enters Native Metal. The carrier is BGRA8, not native P010. An optional HDR/10-bit fallback is not proof of 10-bit display or correct EDR. External OS display/compositor paths remain subject to their own filters.
- See [the physical device gate](video-quality-device-gate.md) before asserting iPhone quality, performance, end-to-end HDR, or parity with the production VyseTV app. Apple CI can validate SDK compilation and offscreen GPU where available, not phone playback.

[Full matched metrics, timing and temporal comparison](video_quality/README.md).

The commit tagged for preview opts into the repository's existing unsigned Build Preview job; it builds the exact push SHA and does not publish a release or change the store build.
