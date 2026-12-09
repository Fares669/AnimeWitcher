# Adaptive line darkening (1×, SDR, optional)

The separate line-strength setting defaults to **Off**. It works alone with
Anime4K Off or alongside Anime4K. Nothing performs a darkening pass or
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
original assets. The effect uses one extra source-size pass only when enabled.
Compiled variants are cached and reused. Software timings do not predict
battery drain, physical iPhone timing or heat.

**Reproduce:** with the current `tool/video_quality_bench/probe.c` compiled and Dart,
ffmpeg, Mesa, libmpv and Python installed:

```sh
python3 tool/adaptive_lines/generate.py /path/to/probe
python3 tool/adaptive_lines/check_numpy.py
# Apple SDKs + actual Metal device:
bash scripts/test_anime4k_metal.sh --allow-no-device
```

The generated FFV1 frame is synthetic, 24×18 and lossless; source-size capture
verifies the input bytes exactly. All frames repeated bit-for-bit. The fixture
exercises thin paired colored lines (one clear pixel between them), deep shadow,
dark existing ink, a broad step and a soft ramp. On Linux libmpv 0.40/software
GL a test line with input (152,144,136) becomes, respectively, (149,141,133),
(145,138,130), (142,134,127) and (138,131,124); the tested guards are unchanged.
The NumPy check compares those four source-size RGB results against an independent
implementation of the local line guard. Apple tests separately check Metal pixel
parity. No software result establishes Metal GPU or physical playback validation.
