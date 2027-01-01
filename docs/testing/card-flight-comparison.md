# CardFlight: iOS swipe-to-card handoff

[Apple’s fluid transitions guide](https://developer.apple.com/documentation/uikit/enhancing-your-app-with-fluid-transitions)
and [WWDC24 demonstration](https://developer.apple.com/videos/play/wwdc2024/10145/?time=94)
describe controlling and reversing a transition continuously. Apple documents interpolating the source geometry in the
[Wishlist example](https://developer.apple.com/documentation/swiftui/wishlist-planning-travel-in-a-swiftui-app).
The exact first frame of the artwork handoff is not specified in the public API. This change targets the observed iOS behavior:
details stay visually intact while a swipe is held. A committed dismissal hands off to the source face, with no jump on the
first settle frame even on a deep swipe. A cancelled dismissal keeps the details face. Match the release decision to the
route outcome, not pointer-up. The iOS held geometry is independent of the source card. Capture the vertical pointer
displacement without taking ownership from Cupertino's horizontal navigation gesture. At the right edge the floating
detail viewport uses ~0.525× uniform scale, a center at 1.02× viewport width, and a radius of 0.056× viewport width.
These are proportions inferred from the supplied iPhone observations, not constants specified by Apple. While the
finger is held, moving up/down translates the intact viewport vertically at the same size. Downward displacement
is unchanged; upward displacement now uses a smooth rubber band, approaching a maximum of 14% of viewport
height. At 844 logical pixels high, pulling up 40, 190 or 390 pixels moves the page about 21, 56 or 77 pixels
respectively. The curve matches the downward tangent at zero, and its derivative scales the release velocity.
This resistance is a product choice, not a published Apple constant. On commit or cancellation
each edge starts from its displayed position with signed velocity, settling with a critically damped 420ms route-owned
clock. Only a commit dissolves to the source card. Opening, button Back and other platforms retain their existing path.

## Matched capture

The opt-in widget fixture uses the real Flutter CardFlight route, CardsWrapper, app theme, Arabic RTL, bundled Readex Pro
fonts, and deterministic local artwork. It draws 390×844 at DPR 1 and text scale 1, with Flutter's iOS platform behavior
on a Linux widget-test renderer. It does not run the whole app or verify native iOS pixels, system timings, or performance.

The branch-scoped GitHub Actions comparison runs the same fixture twice with only
`lib/shared/widgets/card_flight.dart` swapped: base `8ef6e3c49cf8f7cef4b3932c1df2d0a6da382bbc` (the preceding linear two-axis version) then branch head.
It archives one synchronized H.264 MP4, revisions, and capture metadata. The timeline shows the deep hold,
vertical-only movement at the edge, release-to-commit, then deep hold, up/down, retract and release-to-cancel. No live
account, provider, media or secrets are used.

To collect frames with an approved Flutter installation after normal dependency setup and source generation:

```sh
AW_CARD_FLIGHT_CAPTURE_DIR=/absolute/path/to/frames \
  flutter test --no-pub test/core/router/card_flight_capture_test.dart
python3 tool/card_flight/compose.py /absolute/path/to/before /absolute/path/to/after card-flight-comparison.mp4
```

The composer requires Pillow and FFmpeg with libx264. The regression suite is
`flutter test --no-pub test/core/router/card_flight_test.dart`.
