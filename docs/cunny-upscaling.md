# CuNNy upscaling integration

**Comparison baseline:** `perf/autoresearch-100` at
`0106fd2887ce6fea6eaa0cc97ec33f24f9a5a8a6`. The branch must be a
descendant of this commit. This is the optimized Anime4K baseline, not
`main` or the published 1.6.7 binary.

## Scope and compatibility

The two enhancement engines are **Anime4K** and **Hybrid**; **Off** uses
standard playback. Hybrid applies Anime4K Restore CNN S at source resolution,
then uses the selected CuNNy2 NVL checkpoint **only** when the fitted video
rectangle exceeds 1.3× on both axes. At or below that threshold it runs Restore S
alone, without resolving NVL weights or allocating a 2× output. The fitted
rectangle is measured in physical pixels, not the size of the whole window.

A 720p→1080p Hybrid enlargement, for example, uses a 2× neural reconstruction
followed by fitting to the actual presentation size. Do not run a second
model to reach a larger target. Original media files are never changed.

Saved CuNNy2 or SOFT selections retain their existing migration to Hybrid and
their compatible preset. A retired CuNNy DS selection opens **Off**, without
silently switching the viewer to a different enhancement. DS/SOFT reference
shaders and Metal packs remain in the source checkout for offline numerical
verification; none of those weights ship with the application.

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

| Preset | Hybrid stage 2 (CuNNy2 NVL) |
| --- | --- |
| Ultra Performance | veryfast |
| Performance | faster |
| Balanced | fast |
| Quality | 4×12 |
| Ultra Quality | 4×16 |

The Apple route admits the model only after a numerical reference check.
Real-device color parity and sustained playback still require device tests.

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

The unified shader preview opens on demand under the active engine. It
runs the existing anime still with that engine’s settings, independently of
playback. It does not expose a second engine selector or package a pre-rendered
image per preset. Dragging the divider clips two already prepared views of
the same input without running inference again. See the [preview notes](cunny/benchmarks/preview.md).
Third-party notices remain bundled independently of the enhancement dialog.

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
