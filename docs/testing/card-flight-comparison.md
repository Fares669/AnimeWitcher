# CardFlight: iOS swipe-to-card handoff

[Apple’s fluid transitions guide](https://developer.apple.com/documentation/uikit/enhancing-your-app-with-fluid-transitions)
and [WWDC24 demonstration](https://developer.apple.com/videos/play/wwdc2024/10145/?time=94)
describe controlling and reversing a transition continuously. Apple documents interpolating the source geometry in the
[Wishlist example](https://developer.apple.com/documentation/swiftui/wishlist-planning-travel-in-a-swiftui-app).
The exact first frame of the artwork handoff is not specified in the public API. This change targets the observed iOS behavior:
details stay visually intact while a swipe is held. A committed dismissal hands off to the source face, with no jump on the
first settle frame even on a deep swipe. A cancelled dismissal keeps the details face. Match the release decision to the
route outcome, not pointer-up. The existing geometry, platform gesture and spring remain in charge.

## Matched capture

The opt-in widget fixture uses the real Flutter CardFlight route, CardsWrapper, app theme, Arabic RTL, bundled Readex Pro
fonts, and deterministic local artwork. It draws 390×844 at DPR 1 and text scale 1, with Flutter's iOS platform behavior
on a Linux widget-test renderer. It does not run the whole app or verify native iOS pixels, system timings, or performance.

The branch-scoped GitHub Actions comparison runs the same fixture twice with only
`lib/shared/widgets/card_flight.dart` swapped: base `c2aa7d2271ed1aa41559573121b70aec7c6174d8` then branch head.
It archives one synchronized H.264 MP4, revisions, and capture metadata. The timeline shows the deep hold,
release-to-commit, then deep hold, retract and release-to-cancel. No live account, provider, media or secrets are used.

To collect frames with an approved Flutter installation after normal dependency setup and source generation:

```sh
AW_CARD_FLIGHT_CAPTURE_DIR=/absolute/path/to/frames \
  flutter test --no-pub test/core/router/card_flight_capture_test.dart
python3 tool/card_flight/compose.py /absolute/path/to/before /absolute/path/to/after card-flight-comparison.mp4
```

The composer requires Pillow and FFmpeg with libx264. The regression suite is
`flutter test --no-pub test/core/router/card_flight_test.dart`.
