# CuNNy upscaling integration

**Comparison baseline:** `perf/autoresearch-100` at
`0106fd2887ce6fea6eaa0cc97ec33f24f9a5a8a6`. The branch must be a
descendant of this commit. This is the optimized Anime4K baseline, not
`main` or the published 1.6.7 binary.

## Scope and compatibility

Off, Anime4K, Hybrid, and CuNNy DS are the selectable options. Hybrid is
one opt-in pipeline: Anime4K Restore CNN S restores at source resolution,
then CuNNy2 NVL runs only when both output axes exceed the 1.3× gate. In
particular, native 1080p uses Restore S alone. The quality setting changes
only the NVL stage. Saved CuNNy2 and SOFT selections migrate to Hybrid;
Off, Anime4K and DS stay unchanged. No standalone CuNNy2 or SOFT option is
shown. Unsupported rendering falls back to unenhanced playback.

Upstream CuNNy models infer a **2× luma** grid. A request such as
720p→1080p is not a native 1.5× inference: the renderer must resample the
enhanced grid to the presentation size. Do not apply a second model pass to
reach a target greater than 2×. Assess visible dimensions using the fitted
video rectangle in physical pixels, not the entire Flutter window or
letterbox. DS uses normal 2× inference when it passes the same gate. Otherwise, DS reconstructs the denoised/sharpened luma at the source
resolution; it averages the four 2× output phases within the last kernel
rather than allocating a 4K intermediate for a 1080p input. Chroma remains
at the original sampling on the native-resolution mpv route and is
reconstructed at the native output size on Apple. The existing display
scaler still handles presentation; no video file is modified.
An intermediate at two times the source width **and** height has four
times its pixel count; running DS at source size avoids that output
allocation, but still does neural inference and can use more power than Off.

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

Redistribution needs more than an upstream link. Preserve the LGPL/GPL
texts and model notices in the distributable, ship the corresponding shader
source and the coefficient conversion code, and do not impose extra
restrictions on the LGPL-covered parts. Before distributing an Apple app
bundle, review the distribution channel's code-signing and replacement
terms for the third-party components. Publishing the review branch is not
a release or a certification of a storefront's terms.

## Implemented presets and backend gates

| Preset | Hybrid stage 2: CuNNy2 NVL | CuNNy DS |
| --- | --- | --- |
| Ultra Performance | veryfast | faster |
| Performance | faster | fast |
| Balanced | fast | 2×12 |
| Quality | 4×12 | 4×12 |
| Ultra Quality | 4×16 | 4×16 |

The upstream project does not publish a veryfast DS model. DS faster and
fast use the original unbounded ReLU; the other shipped DS
profiles retain their upstream clipped activations. The Apple route
admits the chosen model only after a reference check. It reconstructs
SDR luma/chroma from the BGRA renderer surface; the real-device parity and
sustained playback check remain required.

DS offers five independent sharpness levels: Off applies no extra
filter; Light, Medium, Strong and Very Strong add bounded detail to the
reconstructed luma. The filter uses the axial neighbor average, limits the correction
and local overshoot, and leaves chroma unchanged. No level changes the
model weights or decides whether video is upscaled. Extra sharpening is
opt-in, persists separately from the DS model preset, and is never applied
to Hybrid or Anime4K. On an unsupported output the existing renderer fallback
still applies.

On Apple Metal, Hybrid submits the four source-size Restore kernels and
NVL in one command buffer. Restore reuses the inference scratch arrays and
adds one source-sized RGBA16F texture (8 bytes per source pixel before
driver alignment). Native-size Hybrid uses the existing Metal Restore S
path and does not allocate the NVL model. On libmpv, the RGB grades read
the restored RGB texture. For the luma grades the shader derives luma
from that restored texture and adds the inferred luma residual back to
restored RGB. Keeping the original luma hook would run NVL too early.

The OpenGL software-renderer smoke test exercised all five grades,
checking ordered Restore/NVL stage execution. For native-size 1080p the
output matched standalone Restore S byte for byte and differed from Off.
These results verify scheduling and output, not native GPU efficiency,
battery or long-running phone playback.

The unified settings comparison opens on demand and uses one bundled anime
still rather than packaging a pre-rendered result for each engine and preset.
Choose the same playback options, including DS sharpness, to render a pair
independently of live playback. The divider only reveals the two already
computed images. See the [on-demand comparison notes](cunny/benchmarks/preview.md)
for eligibility, caching and package contents. Live status is separate.

The current media_kit Windows/Linux backends use libmpv's OpenGL render
context (or a software fallback), not gpu-next/Vulkan. The real classic
libmpv render test showed the unmodified upstream FP16 extension directive
can fail to compose; the app uses the original float32 branch with the
same coefficients and confirms dispatch of the named compute passes
before reporting success. Unsupported paths, including missing measurement
evidence, revert to normal playback. Vulkan DP4A variants were evaluated
separately in the shader harness, not enabled by changing a running
player's renderer. Android's system path remains subject to capabilities
reported by its renderer.

- [Measured outputs, quality table, and device checklist](cunny/benchmarks/README.md)
- [Pinned model assets, numerical evidence, and corresponding source](../third_party/cunny/README.md)
- [Real libmpv OpenGL smoke instructions](../tool/cunny_mpv/README.md)

Apple checks: `bash scripts/test_cunny_metal.sh` (Apple SDK shader builds
and GPU color/numerical checks). Compare a fixed BGRA sequence offscreen
with `scripts/bench_cunny_apple.sh` in both A/B and B/A order. These
commands do not substitute for matching real-player tests or device watts.
