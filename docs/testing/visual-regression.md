# Flutter visual and journey checks

The repository-owned [visual regression skill](../../.agents/skills/animewitcher-visual-regression/SKILL.md) describes how to capture the real Arabic interface and review a before/after pair without changing the app. It has no production dependencies. This round started at `7ff7b31af51f1b8808ff1a3350a23b7f420aa823`. Pin future comparisons to their own base.

**Pixel gate.** The offline privacy fixture uses the actual privacy screen, local app theme, bundled Readex Pro and Material icons. A Linux Flutter tester renders a 390×650 logical-pixel phone-shaped viewport, DPR 1 and text scale 1.4. The PNG is a **Linux baseline**, not an iPhone capture. It was generated with Flutter 3.50.3 / engine `95122026668d749d712dbdb069255e7385e5029f`. Run from the repository root, after its normal dependency/code-generation setup:

```sh
flutter test test/features/settings/presentation/foundation_privacy_golden_test.dart
flutter test test/features/settings/presentation/foundation_routes_second_round_test.dart
```

If and only if intentionally changing the layout, generate just this golden with `flutter test --update-goldens test/features/settings/presentation/foundation_privacy_golden_test.dart`. Look at the old PNG, new PNG and their difference, review the associated change, then run in ordinary mode. An SDK font/renderer change is a **separate** baseline migration. Other hosts can run the same behavior tests; do not compare a native device screenshot pixel-for-pixel against the Linux golden.

**Native journeys, isolated from production.** Flutter's native test binding is *not* in the production pubspec or lockfile. On the Flutter SDK used here, Apple plugin registration [does not filter dev-only plugins](https://github.com/flutter/flutter/blob/493b58a7f990b9f69491a0116208c713946ece77/packages/flutter_tools/lib/src/flutter_plugins.dart#L1509-L1525). Simply adding the SDK plugin as a root dev dependency may therefore change iOS registration. The repository ships test entry-point templates, not a Flutter Driver extension in the app.

```sh
python3 tool/qa/run_ui_journeys.py --list
flutter devices
python3 tool/qa/run_ui_journeys.py --scenario settings_privacy_journey --device linux
# Or replace linux with an actual connected Android/iOS device ID.
```

The Python helper uses only the standard library. It prepares a **new detached worktree at the committed HEAD**, applies only the QA dependency/lock overlay, copies the selected `integration_test/*_test.dart.in` to an ordinary `*_test.dart` there and runs locked dependency resolution and the project's normal code generation. It then invokes `flutter test --no-pub -d <device>`. Omitting `--scenario` runs every registered journey; add `--offline` for a fully primed pub cache, or `--prepare-only` for setup without a device. Uncommitted changes and personal untracked files are not copied. The worktree location is printed and left for inspection. If the QA lock overlay no longer applies after a dependency/SDK change, refresh and review it; do not strip dependency checks to get a pass.

The settings entry point initializes `IntegrationTestWidgetsFlutterBinding`, visits the production privacy route, changes a local draft, cancels navigation and explicitly discards it. It is not a full app-startup or authenticated service test. In this audit the Linux debug integration target compiled and linked, but GTK could not open the virtual display. The screenshots are from Flutter tester, not the rebuilt desktop binary. A real iOS/Android run is still outstanding.

**Official authoring workflow.** This project uses the [Flutter team's integration-test skill](https://github.com/flutter/agent-plugins/tree/ff6d472ee66dbed566c4500edee460c94fde0a02/skills/flutter-add-integration-test), from revision `ff6d472ee66dbed566c4500edee460c94fde0a02`. The unmodified skill and upstream license are available in the prepared workspace at `.agents/skills/flutter-add-integration-test/` (not redistributed in the app or required by CI). Its `SKILL.md` SHA-256 is `8d81b053c5fdf5b61aa7d0165cbc35e7a9a1c5bdcd7a301b8293a108771e6bab`. The SDK binding suffices here; adding a production Driver extension, running a remote device farm or adding a web driver is not part of this test.
