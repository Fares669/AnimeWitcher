# Embedded mpv renderer experiment

This is an opt-in Linux/EGL experiment, not a Flutter renderer switch or an
updater for a bundled library. It uses the same blocking readback setup as
the existing offscreen probe and compares supplied libmpv builds. Desktop GL
llvmpipe is software; its timings do not predict iPhone, Android, native GPU,
power, or battery performance.

All variants request **`vo=libmpv`**. For client API 2.7 the experiment can
supply `MPV_RENDER_PARAM_RENDERER` at render-context creation. It verifies
the logged renderer and the loaded .so, not merely the option or filename.
On versions predating this API omit the selector. The standalone
`--vo=gpu-next` default is not evidence that the embedded API used gpu-next.

## Reproduction

Use the [0.42.0 tag](https://github.com/mpv-player/mpv/releases/tag/v0.42.0)
and exact [post-release merge 37d7b139](https://github.com/mpv-player/mpv/commit/37d7b139af0a00027b46b2435fa7d108014c820f)
of [upstream PR 18845](https://github.com/mpv-player/mpv/pull/18845).
The latter revision may report `v0.42.0-UNKNOWN` when built from a git-less
archive; the pinned source digest and client API 2.7 differentiate it.

For both builds use FFmpeg 7.1.5 and libplacebo 7.387.0 built with **OpenGL
and LittleCMS** (use the tag's pinned submodules). Example minimal build
configuration, with FFmpeg and libass headers/pkg-config already available:

```sh
meson setup placebo-out libplacebo-src --prefix "$PWD/placebo-install" \
  -Dbuildtype=release -Dauto_features=disabled -Dopengl=enabled \
  -Dgl-proc-addr=enabled -Dlcms=enabled -Ddemos=false -Dtests=false
ninja -C placebo-out install
export PKG_CONFIG_PATH="$PWD/placebo-install/lib/x86_64-linux-gnu/pkgconfig"
meson setup mpv-out mpv-src -Dbuildtype=release -Dauto_features=disabled \
  -Dplain-gl=enabled -Dcplayer=false -Dlibmpv=true
ninja -C mpv-out
```

Choose a local BT.709 limited-range YUV420P fixture with a single frozen
image repeated at distinct PTS for at least 18 video packets. Use the same
source in every arm. One example input is the held CRF38 Morevna frame 55 in
the [video-quality fixtures](../video_quality_bench/README.md). Extend the
held GOP losslessly with `ffmpeg -stream_loop 8 -i original.mkv -frames:v 55
-c copy held.mkv`. Use the clean version of that frame as a reference:

```sh
python tool/mpv_renderer_lab/make_probe.py /path/to/renderer-probe.c
cc -O2 -Wall -I "$POSTMERGE_SRC/include" /path/to/renderer-probe.c \
  -L "$POSTMERGE_BUILD" -Wl,-rpath-link,"$PLACEBO_LIB" -lmpv -lEGL -lGL -ldl \
  -o /path/to/renderer-probe
OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 python tool/mpv_renderer_lab/compare.py \
  --probe /path/to/renderer-probe --input /path/to/held.mkv \
  --reference /path/to/clean-reference.png --shaders /path/to/extracted-Anime4K \
  --arm "stable=$STABLE_BUILD:$PLACEBO_LIB" \
  --arm "legacy_on_merge=$POSTMERGE_BUILD:$PLACEBO_LIB@gpu" \
  --arm "next_on_merge=$POSTMERGE_BUILD:$PLACEBO_LIB@gpu-next" \
  --size 1280x720 --rounds 2 --out /path/to/results
```

The timing mode verifies the rendered frame *after* timing so a blank or
partially rendered frame cannot appear to be a speedup. Capture validation
rejects a stable but spatially implausible image. In timing runs, 5 frames
are warmed up and 12 are measured, and setup/compilation is excluded.
`frame_ms` is blocking render + `glFinish` wall time. It is not a GPU
timestamp. `process_summary` also records wall/CPU totals, whole-process peak
RSS, and drop-counter deltas in this controlled no-drop mode, not actual
display cadence.

The expected static-color policy is Lanczos3 with downscale antiring off;
sigmoid/linear transforms are off so Clamp compares the same color domain.
Both arms log the decoded format, actual VO, render-context trace, settings
readback, and shader pass names with positive measured time. The basic
libmpv context can report `vo-passes` unavailable; the renderer trace is a
separate signal. A shader-path echo is not execution evidence. A measured
pass is not proof of good output without the image check.

## Measured desktop software result

On Debian 13 / Mesa 25.0.7 llvmpipe, one 1280×720 BT.709 CRF38 H.264
frame held for 55 presentations was decoded using software on all three
paths (checked through libmpv). Both selected renderers on the same
post-release build successfully executed Clamp plus all four Restore S
convolutions. All six 720→1080 arms passed the spatial witness. The native
720 output on stable 0.42 and post-release explicit `gpu` was identical
with Off and Restore. The 720→1080 comparison between those two was also
pixel-identical. On the post-release binary, default and explicit
`gpu-next` were pixel-identical in the native 720 capture.

| Embedded selection | 720→720 Off / Restore Y′ PSNR | 720→1080 Off / Restore Y′ PSNR |
|---|---:|---:|
| v0.42.0 legacy GPU | 26.957 / 27.126 dB | 26.875 / 27.063 dB |
| API 2.7 explicit `gpu` | 26.957 / 27.126 dB | 26.875 / 27.063 dB |
| API 2.7 explicit `gpu-next` | 26.955 / 27.125 dB | 26.872 / 27.057 dB |

Post-release `gpu-next` vs `gpu` mean RGB differences were 0.207 codes
(Off) and 0.205 (Restore) at 720→720, and 0.234 and 0.242 at 720→1080.
Maximum was 2 out of 255 throughout these comparisons. This shot shows no
material image benefit from the renderer change.

At native 720p, using two randomized timing rounds and retaining only
runs with a valid RGB witness:

| Post-release renderer | Off P50 / P95 | Restore P50 / P95 | Peak RSS Off / Restore |
|---|---:|---:|---:|
| `gpu` | 30.6 / 47.1 ms | 137.6 / 291.3 ms | 128.7 / 198.7 MiB |
| `gpu-next` | 36.6 / 68.5 ms | 140.4 / 180.9 ms | 113.9 / 176.3 MiB |

Each cell has 24 software-rendered samples, not hardware GPU measurements.
Cloud load and embedded-frame timeouts contributed to the wide P95 / drop
variation: in Restore, 7 and 1 VO drops respectively across both rounds,
despite the no-intentional-drop option. The sampled process RSS was lower
on `gpu-next`; the benchmark is too small and machine-specific to call
it a general performance winner. Off was slower in this sample. Earlier
libmpv 0.40 captures with all-black/scanline timing witnesses were excluded;
separate valid 0.40 controls matched the 0.42 720 round pixel-for-pixel
with Off and Restore. A valid 0.36.0 plus FFmpeg 6.0 Restore control
differed from the stable 0.42 control by at most 1 RGB code (mean 0.0235).

**Recommendation:** leave the app's proven path unchanged. Re-run matched
static + motion tests with the actual GPU and zero-copy hardware decoder
before considering an experimental desktop next-renderer toggle. Verify
seeks, paused redraw, source switches and HDR there. The new selector is
not available in stable 0.42, and an API upgrade is not evidence that
the iOS legacy VideoToolbox chroma exception can be removed.

### Shader path list ABI

`probe_shader_paths.c` exercises only option serialization. Compile with
the same libmpv headers/library as the main probe, without `-lEGL -lGL`.
Using a path with a comma and another with a colon, all tested APIs (0.36,
0.42, and the post-release 2.7 build) returned the same ordered two-string
`MPV_FORMAT_NODE_ARRAY`. The string getter returned a comma-separated
listing on 0.36, a colon-separated one on newer builds, and omitted the
original colon escaping. A runtime that needs to check exact path identity
should ask for the array, not split or compare the display string.
