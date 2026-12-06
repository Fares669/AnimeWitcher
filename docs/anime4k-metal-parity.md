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
- The final bilinear resize is intentional: AnimeWitcher's pinned MediaKit
  config sets both mpv `scale` and `dscale` to `bilinear`. Changing only Metal
  would compare different filters. FP32 controls shader arithmetic, not
  intermediate storage, which is RGBA16Float in both arithmetic policies.

## Scope of verification

The offscreen parity suite uses reference RGB8 captures from real libmpv 0.40
with Mesa llvmpipe. It covers an overshoot witness and the shipped shaders
for Restore M at 1× and A S at 1.5× and 2×, checking both arithmetic modes.
The [fixture generator](../tool/anime4k_parity/generate.py) records the passes
that actually execute. On Apple use `bash scripts/test_cunny_metal.sh`; an
explicit no-device skip is not a GPU pass. Synthetic offscreen checks exercise
fixed inputs and stage behavior. They do not measure display-layer behavior, live playback
performance, HDR output, battery impact, or the cause of screenshots that look
darker in another player. In particular, the classic live Apple route consumes
the pixels provided by MediaKit, which may have already been scaled by mpv.
The offscreen parity input is explicitly source-sized; it does not claim that
the live player always executes the same CNN upscale passes.

For device validation use the [Apple color acceptance checklist](anime4k_apple_color_acceptance.md).
For a cross-app comparison, first compare Off against Off using one local SDR
file, one timestamp, equal fit/crop, and ambient lighting disabled. VyseTV
regular Anime4K uses Clamp plus Restore M; classic AnimeWitcher A M adds
conditional enlargement stages. A visible difference does not establish a
global gamma or brightness change in either implementation.
