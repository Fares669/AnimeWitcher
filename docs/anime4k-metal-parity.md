# Anime4K Metal parity

Anime4K's vendored GLSL remains the reference for the classic Apple Metal path.
The fix does not change model weights, user presets, or the renderer chosen for
unsupported or HDR material.

- mpv registers passes in shader-file order, executes the MAIN stage, then
  PREKERNEL before the final resize. The upstream Clamp Highlights shader saves
  source-local maxima during MAIN and applies the clamp during PREKERNEL, after
  Restore and any eligible CNN upscale. Treating the second hook as MAIN
  applies the clamp too early.
- mpv resolves named inputs before publishing a pass's saved result. In
  particular, the second STATSMAX pass must read the first pass's statistics
  from a separate texture. Named temporaries do not replace the stage image.
- Sampling is defined at texel centers. A 2× pass must preserve the correct
  subpixel lane at edges. A linear texture sampler reproduces GLSL interpolation
  at fractional offsets while pixel-centered convolution taps stay on texels.
- The final geometric scale and the two otherwise purely geometric
  AutoDownscalePre passes use separable Lanczos3, vertical then horizontal,
  widened for minification, with 0.7 central-neighbor anti-ringing. The
  Metal path reuses precomputed coefficient buffers and a private RGBA16F
  intermediate per two-axis resize per in-flight slot. Exact 1× uses texel
  reads/format packing; it never resamples. The original weights and linear
  interpolation used in the CNN's residual/phase math are unchanged.
- Fractional CuNNy/Hybrid presentation filters the virtual reconstructed 2×
  lattice into its first axis directly; no full 2× RGBA intermediate and no
  CPU readback. The model's own skip interpolation is not a display scaler.
  The intermediate is `2 × sourceWidth × targetHeight × 8` bytes when both
  axes change; there is none on exact 2×. These are storage sizes, not a
  memory or battery measurement. FP32 controls shader arithmetic; both classic
  policies retain RGBA16F intermediate activation storage.

## Scope of verification

The offscreen parity suite uses reference RGB8 captures from real libmpv 0.40
with Mesa llvmpipe. It covers an overshoot witness and the shipped shaders
for Restore S/M/VL at 1×, M at 0.5× and 1.5×, and A S at 1.5× and 2×,
checking both arithmetic modes.
The [fixture generator](../tool/anime4k_parity/generate.py) records the passes
that actually execute. On Apple use `bash scripts/test_cunny_metal.sh`; an
explicit no-device skip is not a GPU pass. Synthetic offscreen checks exercise
fixed inputs and stage behavior. They do not measure display-layer behavior, live playback
performance, HDR output, battery impact, or the cause of screenshots that look
darker in another player. The pinned Apple plug-in now renders a registered
Metal lease's source FBO at the decoded grid and publishes the physical-sized
processed pixel buffer separately. No mpv video display-width/height property
is treated as a Flutter drawable. Square-pixel, unrotated, supported SDR is
admitted; otherwise the renderer stays responsible. MediaKit exposes mpv's
converted BGRA FBO, not VideoToolbox's native YUV surface. This avoids an
unnecessary geometric resize before Restore; it is not raw-decoder processing
or proof of end-to-end color fidelity.

The drawable is the aspect-fitted content in physical pixels. Black bars added
by layout aren't shader inputs (bars baked into the video remain); cover crops
only at display. Identity runs the CNN without allocating a separate output
CVPixelBuffer. Different dimensions use bounded pooled IOSurfaces; Hybrid
restores the original grid, and NVL runs at most once regardless of viewport
size. The OpenGL-to-Metal handoff needs a producer fence on admitted frames
because the locked plugin exposes no cross-API shared fence. Benchmark that
handoff on a device; a software or macOS offscreen result isn't iPhone timing.

For device validation use the [Apple color acceptance checklist](anime4k_apple_color_acceptance.md).
For a cross-app comparison, first compare Off against Off using one local SDR
file, one timestamp, equal fit/crop, and ambient lighting disabled. VyseTV
regular Anime4K uses Clamp plus Restore M; classic AnimeWitcher A M adds
conditional enlargement stages. A visible difference does not establish a
global gamma or brightness change in either implementation.
