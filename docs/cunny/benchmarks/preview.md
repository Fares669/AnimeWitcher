# In-app original/effect comparison

The unified picture settings compare **two recorded renders of one original
test illustration**. No episode, user file, or second player is opened.
Changing the comparison does not write preferences or change active playback.
The user can choose the evaluated family, model/tier, Anime4K mode, and
playback-size scenario for DS. The live player status is separate.

- The left side is always the **unfiltered** frame presented at the same size
  as the right, not an inaccessible high-resolution reference. For 2×, Off uses
  Spline36; for native size the source and presentation dimensions match.
- 480×270 limited-range BT.709 SDR, centered 4:2:0, same decoded input planes.
  Render with unmodified benchmark driver and pinned shader/model weights
  on software Vulkan/libplacebo. Crop identical 256×256 regions of each
  960×540 output. Native DS uses the true 480×270 render target and the
  Dart materializer's 1× GLSL output; its 128×128 crop covers the *same*
  area of the source frame, not a crop from a rescaled 2× screenshot.
- All five SOFT models, five DS models, all six Anime4K modes across five
  network sizes, and the five native-size DS models have measured outputs.
  Each non-Off sample differs from its unfiltered reference. Some A/A+A or
  B/B+B pairs have *identical* pixels because the production Anime4K resolver
  de-duplicates repeat stages. No artificial differences are added.
- The artwork is generated locally by [fixture.py](../../../tool/cunny_bench/fixture.py).
  Lossless WebP preserves the **exact** crop bytes. These are sample
  renders of the official model/shader sets, not a live preview of an
  arbitrary shader folder, the current episode, or the user's hardware.
  Nothing here measures physical-device speed or battery consumption.
- [Per-crop hashes and pass counts](preview-samples.json) include the
  upstream revision, common input digest, exact output/crop sizes, adapted
  shader digest, decoded RGB hash, and encoded file hash. Only the current
  pair is requested by the UI and released when no longer shown.

Reproduce with the [main harness setup](README.md#reproduce-the-included-results)
including the pinned official Anime4K release and CuNNy checkout, then:

```sh
export PREPARED="$(mktemp -d)"
flutter test --no-pub --dart-define="CUNNY_TEST_EXPORT=$PREPARED" tool/cunny_mpv/export_shaders_test.dart
python tool/cunny_bench/preview.py --upstream /tmp/cunny-upstream --anime4k /tmp/anime4k --materialized "$PREPARED"
python tool/cunny_bench/test_preview_assets.py
flutter test test/features/settings/presentation/upscaling_comparison_test.dart
```

Recorded host: FFmpeg 7.1.5, Mesa llvmpipe 25.0.7 with LLVM 19.1.7.
Changing the renderer/driver, coefficient pack, color pipeline or shader
version may change the output bytes; never copy a different filter's result.
