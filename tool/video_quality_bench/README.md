# Offscreen video quality bench

Run from the repository root with GNU Bash, FFmpeg (FFV1, libx264), Python 3 + NumPy, Pillow and SciPy, Mesa EGL desktop OpenGL and libmpv headers/runtime. This measures **decoded video → mpv hook chain → RGB8 capture**. It does not instantiate Flutter, the native Apple player or an installed VyseTV.

```sh
export E="$(mktemp -d)" LP_NUM_THREADS=3 LIBGL_ALWAYS_SOFTWARE=1 EGL_PLATFORM=surfaceless
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
mkdir -p "$E"/{shaders,lines,results}
cc -O2 -Wall tool/hybrid_bench/probe.c -o "$E/probe" $(pkg-config --cflags --libs mpv egl gl) -lm
unzip -jo assets/anime4k-preview/Anime4K_v4.0.zip -d "$E/shaders"
# Deterministic analytical chart at the five requested dimensions; no downloads.
python3 tool/video_quality_bench/fixtures.py "$E/data"
# This optional emitter requires the project's Dart SDK/packages. Omit --dark
# from study.py to benchmark the graph without the optional line-darkening pass.
dart run tool/adaptive_lines/emit.dart "$E/lines"
python3 tool/video_quality_bench/study.py "$E/data" "$E/results" \
  --probe "$E/probe" --shaders "$E/shaders" --auto assets/video_scalers \
  --dark "$E"/lines/Adaptive-{1,2,3,4}.glsl
python3 tool/video_quality_bench/order.py "$E/data" "$E/order" \
  --probe "$E/probe" --shaders "$E/shaders" chart-2160-1080 chart-1080-1440
python3 -m unittest discover -s tool/video_quality_bench -p 'test_*.py'
```

For the natural-image study use a fresh output directory and pass
`--samples /path/to/clean_stills` to fixtures.py. The optional inputs are
one-frame clean FFV1 YUV420P MKVs. From [Morevna Episode 3.0.2 (English)](https://commons.wikimedia.org/wiki/File:Morevna_Episode_3.0.2_(English).webm) at
55/145/236/520 s use `more-SECONDS-ref.mkv`; from the
[1917 Namakura Gatana four-minute restored version](https://commons.wikimedia.org/wiki/File:Kouichi_Jun%27ichi_-_Namakura_Gatana_(1917)_-_4-minute_restored_version.webm)
at 67/219 s, use `nama-SECONDS-ref.mkv`. Example FFmpeg extraction:

```sh
ffmpeg -ss 55 -i Morevna.webm -frames:v 1 -an -c:v ffv1 -pix_fmt yuv420p more-55-ref.mkv
```

The runner validates SHA256 of every prepared input, active passes, resource option readback, and thumbnail agreement with the FFmpeg source. It deliberately refuses blank/scanline captures; it is not valid to disable this check to make a run complete. Work in a new results directory when changing libmpv or drivers. Stable-image repeats are only for readback; use different presentations for timing.

* `A-S-stock` = baseline A/S; `A-S-lanczos` changes the mpv selectors only. `A-S-integrated` also substitutes separable AutoPre shaders (not a screenshot of the iOS app). `A-S-dark1..4` inserts Light..Very Strong **after the Clamp file**, whose stats sample untouched MAIN; actual Clamp PREKERNEL pass is later. `Vyse-M/VL-matched` = reference chains under the same decoder, GL context and options. `G-only/C-only`: change only geometry/chroma reconstruction without a CNN. `Off-linear/Off-sigmoid`: compare up/down linearization or up-only sigmoidization with the encoded Lanczos route. `--arm-regex`, `--cases` restrict runs.
* `temporal.py --probe … --shaders … --auto … --dark2 … Morevna.webm "$E/temporal"` renders six specified consecutive frames. Measures absolute Y′-change error against the same clean intervals.
* `timing.py --probe … --shaders … --auto … --dark2 … "$E/timing" moving-720.mkv moving-1080.mkv` takes user-supplied moving clips (≥22 frames). Default target 1920×1080, two randomized rounds. Output includes spatial validity, raw timings, frame gaps, CPU and peak RSS. Use `--runs` / `--target W H` explicitly when changing them. Do not equate synchronous software wall time with phone GPU time.
* `export.py "$E" "$E/delivery" --images` exports flat CSV/JSON; use `--images` only after capturing the two Morevna cases in the report. Packages full native-size PNGs, labeled pixel crops and source/adaptation license. Scene crops have no sharpening added to make differences look larger.
* Manifest format: each validated image has a sidecar JSON with the active pass trace, shader SHA256s, readback options and any rejected attempts. Quality PSNR can be blank when the output exactly equals its reference (infinite dB). Timing repetitions having six invalid captures are marked invalid, not assigned zero.
