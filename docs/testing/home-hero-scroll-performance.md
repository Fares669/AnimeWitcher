# Home Hero scroll: paired verification

This comparison isolates parent-scroll parallax in the existing real
`HomeHeroCarousel` widget. It is not a full Home navigation benchmark.

Use the test named **counts Hero parallax work across a ten-second Arabic
scroll trace** in
`test/features/home/presentation/home_hero_banner_lifecycle_test.dart`.
Run the exact same test file at the parent revision before the Hero paint
translation change (710ad17) and at the first optimized revision (5e10777).
Copy the updated test file only into separate clean checkouts. Both checkouts
must use the same Flutter SDK, dependency versions, and host. Do not run with
assertions disabled.

Baseline:

```sh
flutter test test/features/home/presentation/home_hero_banner_lifecycle_test.dart \
  --plain-name 'counts Hero parallax work across a ten-second Arabic scroll trace' \
  --dart-define=HERO_SCROLL_BASELINE_REPORT_ONLY=true --reporter expanded
```

Optimized (or later revision, with normal regression assertions):

```sh
flutter test test/features/home/presentation/home_hero_banner_lifecycle_test.dart \
  --plain-name 'counts Hero parallax work across a ten-second Arabic scroll trace' \
  --reporter expanded
```

Fixture: Arabic locale and Ocean palette, 1200 × 720 logical pixels at DPR 1,
one slide, standard artwork quality, a synthetic 1920 × 1080 banner inserted
into a temporary disk cache. The same decoded image must stay mounted. Settle
image decode and fade before measurement, and verify two successive
warm-up captures match. Repeat five 2-second round trips,
from 0 to 132 logical pixels and back, with 600 pumps of 16,667 microseconds
each. There are no network requests for banners and no carousel autoplay
transition in this trace.

Record the following counters from the `HERO_SCROLL_10S` log in each run:

| Counter | Meaning |
|---|---|
| `frames` | Number of simulated widget-test pumps, not observed device FPS |
| `stack_layouts` | Actual layout passes logged for the slide frame's RenderStack |
| `clip_configurations` | Frames that replace the slide's ClipRect widget instance |
| `subtree_builds` | Debug rebuild callbacks within the ClipRect element subtree |
| `paint_child_visits` | Paint-child recording/compositing callbacks within the clip |
| `decoded` | Dimensions of the already-decoded shared test image |

These deterministic framework-work counters indicate what changed; an
individual event is **not** an equal-duration unit of cost. In particular,
`paint_child_visits` can include cached composited children, and is not a
count of GPU draws or raster milliseconds. The debug instrumentation itself
adds overhead; do not time it or convert the counters to an FPS estimate.

The regression requires the optimized clip configuration to remain stable
for all 600 samples and permits only small frame-stack layout bursts (under
10% of samples) when crossing the opacity boundary. The test also checks
positive paint activity, the same mounted render image, exact return
geometry, the artwork and caption's expected independent travel at the
peak, and the original pixel digest after returning to zero.

The `HERO_SCROLL_10S_RGBA` log contains warm-up, rest, immediate-return,
and peak hashes of the existing Hero repaint boundary. These checkpoints
are captured outside the counted trace. Desktop Flutter adds a transient
scrollbar to the surrounding scroll view, independent of the Hero. The
separate `HERO_SCROLL_10S_VIEWPORT_RGBA` log preserves the full viewport's
immediate-return hash (which can include the scrollbar), and the rest,
return, and peak hashes after the scrollbar's fade has settled. Both the
Hero-boundary and settled viewport return hashes must match their initial
rest hashes. This distinguishes a real visual change in the Hero from
temporary scroll chrome without masking a rendering regression.

For actual p95 UI/raster timing, use `flutter run --profile` on the *same
physical target* and record the equivalent warm-cache scroll using the
[Flutter DevTools Performance view](https://docs.flutter.dev/tools/devtools/performance).
Repeat at least three times per revision with the same screen, renderer,
refresh rate, art, language, theme and thermal/power conditions. Compare
UI/raster p95 separately and report frames exceeding the display budget
(16.67 ms at 60 Hz or 8.33 ms at 120 Hz), not a debug test's clock.
No physical-device timing is inferred from the widget test.
