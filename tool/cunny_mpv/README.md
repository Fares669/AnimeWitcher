# Linux embedded-mpv shader smoke

From the repository root run `python3 tool/cunny_mpv/check.py` on a Linux host
with Python 3, a C compiler and pkg-config, FFmpeg and the mpv, EGL, and GL
development packages. For headless Mesa use
`LIBGL_ALWAYS_SOFTWARE=1 LP_NUM_THREADS=2 python3 tool/cunny_mpv/check.py`.
This requires a surfaceless EGL OpenGL 4.3+ renderer with working GPU timers.
A software driver is suitable for the correctness check, not for estimating
hardware time or battery life.

The harness exercises real libmpv user hooks and render callbacks in a real
RGBA8 FBO, not standalone GLSL validation. It uses the same legacy OpenGL
API without `MPV_RENDER_PARAM_ADVANCED_CONTROL` as media_kit_video's desktop
textures. It generates a local FFV1 YUV fixture with an identical frame on
each presentation. For each shipping SOFT model it checks every named stage
has positive per-pass timing, rejects renderer errors, and requires changed
RGB pixels at 2x. At native resolution the full RGB must be identical to Off
and no neural pass may run. Timings are witnesses of execution, not a result
of a speed or image-quality comparison.

## Why this path is special

Upstream GLSL uses an optional `#extension` for arithmetic FP16. With mpv
0.40, legacy GL puts the hook after uniform declarations and Mesa rejects
the directive there. Merely setting/readback of `glsl-shaders` still appears
successful. AnimeWitcher selects the shader's own float32 branch on classic
libmpv/gpu, retaining the upstream coefficients, LUMA pass boundaries and
`WHEN` predicate. Tests independently verify coefficient parity. On an active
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

Reproduced headlessly with mpv 0.40.0, libplacebo 7.349.0 and Mesa 25.0.7
llvmpipe (OpenGL 4.5): all five shipping models ran all 24 named stages
combined, produced changed pixels at 64x48→128x96, and the 1x bypass matched
Off exactly. No Android/Windows device or physical GPU was used.
