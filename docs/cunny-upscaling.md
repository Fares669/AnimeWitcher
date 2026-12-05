# CuNNy upscaling integration

**Comparison baseline:** `perf/autoresearch-100` at
`0106fd2887ce6fea6eaa0cc97ec33f24f9a5a8a6`. The branch must be a
descendant of this commit. This is the optimized Anime4K baseline, not
`main` or the published 1.6.7 binary.

## Scope and compatibility

CuNNy is an opt-in real-time neural upscaler next to Off and Anime4K. A
remembered engine and the backend actually processing video are distinct.
If the chosen backend cannot run a supported model on the current video and
renderer, use the normal video path. Do not silently run Anime4K in its
place, and never stack two enhancement engines. Existing Anime4K users
retain their settings.

Upstream CuNNy models infer a **2× luma** grid. A request such as
720p→1080p is not a native 1.5× inference: the renderer must resample the
enhanced grid to the presentation size. Do not apply a second model pass to
reach a target greater than 2×. Assess visible dimensions using the fitted
video rectangle in physical pixels, not the entire Flutter window or
letterbox. Do not activate when source resolution meets the fitted target.
An intermediate at two times the source width **and** height has four
times its pixel count; this is a real cost, even if the display is smaller.

- **Apple:** the existing native access point receives an MPV-produced
  BGRA IOSurface rather than a pre-conversion YUV luma plane. The CuNNy
  implementation must not claim color or HDR parity based on compiling
  a Metal kernel or comparing isolated luma alone. Unsafe/unknown color
  metadata, unreadable frames, or unexpected dimensions mean bypass,
  not guessing. Anime4K retains its existing renderer path.
- **MPV platforms:** a successful property write or a selected Vulkan
  preference does not demonstrate shader execution. Use evidence from the
  active video output. A DP4A backend requires supported libplacebo/gpu-next,
  working Vulkan and an appropriate integer-dot implementation; never infer
  acceleration from the platform name. An unsupported backend should
  leave the video renderer and user playback settings functioning.
- Resource allocation belongs to the active playback/effect lifetime.
  Separate initial staging/compilation cost from steady-state samples.
  Asynchronous completions from a previous seek, source, effect, or player
  must not change the current renderer configuration.

## Evidence and rollout gates

Keep all releases and automatic defaults unchanged until this branch has
passed comparison against optimized Anime4K on the target hardware.
Do not promote a presumed winner from layer counts, CPU software Vulkan,
desktop discrete-GPU results, or a Metal compiler pass. A menu preset is a
model-size choice, not a measured hardware recommendation.

1. Reproduce software numerical/reference checks with the exact upstream
   model coefficients and unmodified input fixtures. Record source and
   output identity, color range, chroma handling and resize filter.
2. Run Apple build and compute checks, including original Anime4K tests.
   Run Apple SDR clip comparisons in the actual player; verify that HDR
   bypass preserves range/transfer and the unenhanced presentation.
3. Check current-renderer positive and negative witnesses on Android and
   both desktops. Validate seeking, downloaded/streaming playback, repeated
   playback, route/lifecycle teardown, B→A switching and no idle effect
   setup when Off.
4. On each hardware class, pair the five resolution scenarios with the same
   scene, device, brightness, video timing, baseline profile, decoder,
   starting temperature and power state. Report mean/P95 GPU time, frame
   pacing/drops, CPU, RSS, GPU memory and sustained watts/temperature
   separately. Report PSNR, SSIM, LPIPS and visible/temporal artifacts as
   separate quality dimensions. A missing measurement is not a zero.
5. Keep the existing default for weak, mainstream and discrete-GPU devices
   until each class has evidence for a specific CuNNy model. A device
   comparison must identify shader precision and whether DP4A was actually
   accelerated, separately from standard and mixed-FP16 measurements.

## Upstream

- [Pinned CuNNy source](https://github.com/funnyplanter/CuNNy/tree/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437)
- [GNU LGPL version 3](https://www.gnu.org/licenses/lgpl-3.0.html)
- [Inherited Anime4K benchmark and Apple acceptance notes](anime4k_performance_benchmark.md)
