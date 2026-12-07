# Adaptive line darkening (1×, SDR, optional)

The separate line-strength setting defaults to **Off**. It works alone with the
upscaler Off, in Anime4K, and in Hybrid. Nothing performs a darkening pass or
opens a darkening asset while the setting is Off. This is not a new restoration
network, learned weights, a substitute for color correction, or a request to
upscale a native-size frame. Source transfer must be known SDR; HDR or unknown
does not opt into display-referred line darkening. Unsupported players do not
substitute a CPU filter. Turning off *both* controls leaves ordinary playback.

One 3×3 source-grid test looks for a dark center with two brighter opposite
neighbours and similar support along the orthogonal direction. Flat background,
a solitary step edge, or the light gap between two lines is not a supported
valley. Protect low-luma centers, hard high-contrast ink and shallow gradients;
cap the decrease at 0.055 × strength in normalized luma. Apply one common RGB
gain (alpha unchanged). This deliberately misses broad or extremely pale
strokes rather than expanding outlines. Thresholds are deliberately modest:
on textured footage or at very high strength, there is no semantic guarantee
that every selected structure is drawn ink. It is not a temporal denoiser.

**Execution order.** Classic GLSL and translated Metal register the single MAIN
pass after the original Clamp statistics file and before Restore; PREKERNEL
still clamps afterward. The mpv path materializes its selected geometric shaders
before inserting the additional shader; the native path uses the unmodified
original assets. In Hybrid, precondition the original RGB used by both the CNN
first layer and its residual. Native 2× Hybrid specializes just the head/last
source reads: a 12×12 threadgroup tile supplies the halo around the head's
10×10 tile; the last pass uses a 10×10 tile. Clamp *centers* before evaluating
their neighbours at image boundaries. No new frame-sized Hybrid texture,
dispatch, CPU readback or GPU/CPU synchronization. The working-set overhead
of those two local tiles is 2,304 and 1,600 bytes per working group,
respectively, not measured total GPU memory. Classic/standalone uses one extra
source-size pass only when enabled. Compiled variants are cached and reused.
Neither restoring software on a CPU nor these storage counts predict battery
drain, physical iPhone timing or heat.

**Reproduce:** with the current `tool/hybrid_bench/probe.c` compiled and Dart,
ffmpeg, Mesa, libmpv and Python installed:

```sh
python3 tool/adaptive_lines/generate.py /path/to/probe
python3 tool/adaptive_lines/check_numpy.py
# Apple SDKs + actual Metal device:
bash scripts/test_cunny_metal.sh
```

The generated FFV1 frame is synthetic, 24×18 and lossless; source-size capture
verifies the input bytes exactly. All frames repeated bit-for-bit. The fixture
exercises thin paired colored lines (one clear pixel between them), deep shadow,
dark existing ink, a broad step and a soft ramp. On Linux libmpv 0.40/software
GL a test line with input (152,144,136) becomes, respectively, (149,141,133),
(145,138,130), (142,134,127) and (138,131,124); the tested guards are unchanged.
The 48×36 independent Restore S → CuNNy2-fast-NVL reference then tests the fused
Metal front end at all five settings. The Python check uses a second implementation
of the full graph with rounded intermediate storage; it is not native execution.
Apple tests separately enforce native parity, one redraw per changed strength,
unchanged full-frame allocation estimate, repeat use, and HDR rejection. No
software result establishes Metal GPU/physical playback validation.
