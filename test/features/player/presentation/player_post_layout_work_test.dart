import 'package:animewitcher/features/player/presentation/player_post_layout_work.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('post-layout work runs only for its owner and latest bounds', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    var routeOpen = true;
    var mediaKit = false;
    var shaders = false;
    var bounds = const Size(640, 360);
    final displayReads = <Size>[];
    final shaderReads = <Size>[];
    final display = PlayerPostLayoutWork(
      enabled: () => routeOpen && mediaKit,
      update: () => displayReads.add(bounds),
    );
    final enhancement = PlayerPostLayoutWork(
      enabled: () => routeOpen && mediaKit && shaders,
      update: () => shaderReads.add(bounds),
    );

    void viewportNotifications() {
      // Metrics, viewport layout and source geometry can all request work
      // while one frame is being prepared.
      for (var i = 0; i < 20; i++) {
        display.request();
        enhancement.request();
      }
    }

    viewportNotifications();
    await tester.pump();
    expect(displayReads, isEmpty);
    expect(shaderReads, isEmpty);

    mediaKit = true;
    viewportNotifications();
    await tester.pump();
    expect(displayReads, [const Size(640, 360)]);
    expect(shaderReads, isEmpty);

    // Enabling shaders and receiving metrics/layout in the same frame
    // must still read the final (not intermediate) viewport once.
    shaders = true;
    bounds = const Size(800, 450);
    viewportNotifications();
    bounds = const Size(960, 540);
    viewportNotifications();
    await tester.pump();
    expect(displayReads, [const Size(640, 360), const Size(960, 540)]);
    expect(shaderReads, [const Size(960, 540)]);

    viewportNotifications();
    mediaKit = false;
    await tester.pump();
    expect(displayReads, hasLength(2));
    expect(shaderReads, hasLength(1));

    mediaKit = true;
    bounds = const Size(384, 216);
    viewportNotifications();
    shaders = false;
    await tester.pump();
    expect(displayReads.last, bounds);
    expect(displayReads, hasLength(3));
    expect(shaderReads, hasLength(1));

    shaders = true;
    viewportNotifications();
    routeOpen = false;
    await tester.pump();
    expect(displayReads, hasLength(3));
    expect(shaderReads, hasLength(1));
  });
}
