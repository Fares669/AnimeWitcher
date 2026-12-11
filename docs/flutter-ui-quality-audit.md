# Flutter UI quality checks

Use this checklist for changes to AnimeWitcher’s catalogue, player, reader, settings and shared screens. Keep the existing visual identity; fix a problem the viewer can see or a task they cannot complete.

## Design contract

- Use `AppTheme` and the current `Theme.of(context).colorScheme` / `textTheme`. The default dark theme pairs black surfaces with a gold accent, but viewers can select light and alternate palettes. Use paired surface/action/foreground roles rather than hard-coding the default yellow, white or black. Keep one primary action per state.
- Arabic is the shipping locale. Use the bundled **Readex Pro** at its real weights. Preserve bidirectional text and the full meaning of Arabic labels, especially a qualifier such as «قوي جدًا». Prefer wrapping or rearranging controls over shrinking user-selected text or hiding the difference between choices.
- Use directional layout for leading/trailing UI and semantic labels for icon-only controls. Respect explicit reading, playback and navigation directions: a page-turn direction or fixed platform back transition does not necessarily follow the surrounding text.
- Show a cause only if the app actually knows it. A catalogue request failure isn’t proof that a device is offline. Keep empty, loading, error and end-of-list states distinct; preserve loaded items on a page-fetch failure. Offer only actions that the current route can perform. Respect reduced motion and keyboard/focus access where applicable.

## Reproduce, fix, verify

1. Record the branch/commit, Flutter version, route, state and exact user action. Reproduce the problem in the **real production widget or screen**, including its callbacks/providers; explicit seeded data is fine. Never substitute a drawing of the screen for a rendering of it.
2. Exercise an ordinary Arabic phone layout, a narrow one (e.g. 320 logical pixels wide), and short landscape with text scaled up (e.g. 200%). Check scrolling and hit-test the first and last actions. Include desktop/TV focus and alternate reading directions for features that support them. Verify dark and light schemes and one custom palette if introducing color roles.
3. Test the behavior as well as appearance. Tap or use the keyboard to reach the result; verify the destination/model state. For failure paths, check Retry, repeated taps while pending, recovery, empty success and the next page. Confirm no framework exceptions or overflow; widget existence alone does not prove a control is reachable.
4. Capture **before and after** with the same viewport, device-pixel ratio, text scale, bundled fonts, theme, locale, data and animations settled. Keep original screenshots. State whether a capture is from an app route, a widget fixture or a physical device; do not infer iOS rendering, performance or network availability from a Linux widget test.

### Run the checks

With the repository’s Flutter SDK version and [CI native prerequisites](../.github/workflows/ci.yml) installed:

```sh
flutter pub get --enforce-lockfile
flutter gen-l10n
dart run build_runner build
flutter analyze --no-fatal-warnings --no-fatal-infos
flutter test --no-pub test/shared/widgets/recoverable_network_state_test.dart
flutter test --no-pub --dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key
```

Run the affected feature’s tests as well. If a native hook fails before a test runs, record the missing dependency; do not count that invocation as a passed widget test. A focused rendering fixture is useful for isolating layout, but not a replacement for the route or a device check.
