# Linux embedded-mpv shader smoke

Run `python3 tool/cunny_mpv/check.py` from the repository root, after resolving
Flutter dependencies. Host prerequisites: Flutter (or `--flutter /path/to/flutter`),
Python 3, a C compiler and pkg-config, FFmpeg and the mpv, EGL, and GL development
packages. For headless Mesa use
`LIBGL_ALWAYS_SOFTWARE=1 LP_NUM_THREADS=2 python3 tool/cunny_mpv/check.py`.
This requires a surfaceless EGL OpenGL 4.3+ renderer with working GPU timers.
Software rendering checks correctness, not hardware time or battery life.

The harness exports 60 shader configurations. The five current NVL stages
come from the production asset bundle and its checksum-verified loader.
Five SOFT and 50 DS variants (five checkpoints × two sizes × five sharpening
levels) are **historical controls**, read from the source checkout and
adapted by `archived_shaders.dart`, not shipped or selectable in the player.
Verify the checkout with `python3 tool/cunny/vendor.py` first. The harness exercises
actual libmpv user hooks and render
callbacks into a real RGBA8 FBO using the non-advanced GL API used by media_kit.
The test pins the same bilinear presentation and disables sigmoid/linear
rescaling and dithering in every arm; the app’s presentation settings are not
changed. This isolates reconstruction from unrelated scaler differences.
For deterministic FFV1 YUV frames the checks include:

- Positive per-stage timing **and** changed RGB output at 2x for both families.
- All five CuNNy2 NVL presets execute their exact checkpoint's stages at 2x
  and 1.5x, with distinct 2x RGB readbacks. The three light models are
  luma models; 4x12 and 4x16 are RGB. At 1x and 1.25x no model stage may
  execute; compare the readback to Off with one code value of tolerance for
  last-bit rounding differences when the renderer registers a dormant hook.
  Run just this subset with `python3 tool/cunny_mpv/check.py --nvl-only`.
- Each DS native-size model at 1x, plus a desktop-style smaller drawable. No
  neural pass should run for an ordinary 2x asset at 1x, and only the native
  DS variant is allowed to bypass that threshold.
- Neutral SDR parity: compare native DS with the box average of the four RGB
  phases rendered by the ordinary upstream 2x DS on a neutral, unclipped
  fixture, allowing at most two 8-bit levels for framebuffer rounding.
- The four optional sharpening levels at both DS resolutions match an
  independent bounded four-neighbor SDR luma reference within two 8-bit
  quantization levels and don't add new local extrema. A muted chroma fixture
  verifies RGB differences are an equal luma shift within quantization error.
  The ordinary 2x graph still skips at 1x, including with sharpness selected.
- A 1920×1080 decoded frame in a 1920×1080 FBO compares engine Off and the five DS
  settings. No 4K framebuffer or fake viewport. `--quick` omits this last
  full-size test only.

Timings and FFV1 fixtures are witnesses of execution, not visual preference,
battery use, or a full Flutter player test. The readback is only in this test
program, never in the app. A failed, missing or flat render must not be used
as comparison evidence.

## Why this path is special

Upstream GLSL uses an optional `#extension` for arithmetic FP16. With mpv
0.40, legacy GL puts the hook after uniform declarations and Mesa rejects
the directive there. Merely setting/readback of `glsl-shaders` still appears
successful. AnimeWitcher selects the shader's own float32 branch on classic
libmpv/gpu, retaining the upstream coefficients and LUMA or MAIN pass
boundaries. SOFT, NVL and ordinary DS keep the upstream `WHEN` predicate.
Native-size DS instead emits
the average of the four reconstructed phases directly into one source-sized
luma pixel; its unique final stage is required for activation. Optional
sharpening adds one luma-only pass at the model output resolution, without
changing chroma, touching model weights or resizing the video surface. It
replicates borders and limits the adjustment both to a small code-value
correction and to the range of its five-sample neighborhood. Each route and
strength has exact timing evidence; selecting no extra sharpness restores the
original shader bytes and omits the extra pass. Tests independently verify
coefficient parity. On an active
gpu-next Vulkan context, the unmodified float hook selects the arithmetic
supported by that compiler; this is not necessarily FP16.

The actual `current-vo`, not OS or `gpu-api=auto`, gates selection. mpv
`vo-passes` is read only during activation on the standalone GPU VOs. Classic
embedded libmpv does not expose it without advanced control; the app instead
temporarily opens its own weak client, consumes renderer *timing* messages in
a bounded worker isolate, and closes it. It never writes log lines to disk or
changes the primary client's subscriptions. A missing measurement, compilation
error, unconfirmed shader or timeout leaves playback untouched. A paused or
very slow renderer may therefore bypass rather than claim acceleration.

The pinned Windows and Linux Flutter plugin currently supplies OpenGL via the
mpv render API, not a Vulkan logical device. Even on a separate active
gpu-next Vulkan output, the mpv interface does not expose whether this device
has shaderIntegerDotProduct enabled and accelerated signed packed 4x8 dot.
Do not infer that from the OS, requested context, adapter brand or presence of
a Vulkan loader. DP4A variants are not shipped/selected by this embedding.
This is a release limitation, not a successful DP4A hardware benchmark.

On a Linux host with mpv 0.40 and Mesa llvmpipe 25.0.7, a 1920×1080
source / 1920×1080 FBO produced positive timings for every faster-DS stage,
including `out-native`, and RGB pixels distinct from Off. This is a software
OpenGL result, not an Android/Windows device or physical GPU measurement.
