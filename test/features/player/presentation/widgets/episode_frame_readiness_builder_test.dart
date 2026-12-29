import 'package:animewitcher/features/player/presentation/widgets/episode_frame_readiness_builder.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _VideoSize extends ValueNotifier<Size> {
  _VideoSize(super.value);

  bool get isObserved => hasListeners;
}

void main() {
  testWidgets('only readiness changes rebuild the watch page', (tester) async {
    final videoSize = _VideoSize(Size.zero);
    addTearDown(videoSize.dispose);
    final builtFrames = <bool>[];

    await tester.pumpWidget(
      EpisodeFrameReadinessBuilder(
        videoViewSize: videoSize,
        hasMediaKitFrame: false,
        builder: (_, hasFrame) {
          builtFrames.add(hasFrame);
          return const SizedBox();
        },
      ),
    );
    expect(builtFrames, [false]);

    videoSize.value = const Size(640, 360);
    await tester.pump();
    expect(builtFrames, [false, true]);

    videoSize.value = const Size(1280, 720);
    await tester.pump();
    videoSize.value = const Size(1920, 1080);
    await tester.pump();
    expect(builtFrames, [false, true]);

    videoSize.value = Size.zero;
    await tester.pump();
    videoSize.value = const Size(640, 360);
    await tester.pump();
    expect(builtFrames, [false, true, false, true]);
  });

  testWidgets('backend switches detach the dormant size listener', (
    tester,
  ) async {
    final first = _VideoSize(Size.zero);
    final next = _VideoSize(const Size(640, 360));
    addTearDown(first.dispose);
    addTearDown(next.dispose);
    final builtFrames = <bool>[];

    Widget page({ValueNotifier<Size>? videoView, bool mediaKitReady = false}) =>
        EpisodeFrameReadinessBuilder(
          videoViewSize: videoView,
          hasMediaKitFrame: mediaKitReady,
          builder: (_, hasFrame) {
            builtFrames.add(hasFrame);
            return const SizedBox();
          },
        );

    await tester.pumpWidget(page(videoView: first));
    expect(first.isObserved, isTrue);
    expect(builtFrames, [false]);
    final subtree = tester.element(find.byType(SizedBox));

    await tester.pumpWidget(page(mediaKitReady: true));
    expect(first.isObserved, isFalse);
    first.value = const Size(1280, 720);
    await tester.pump();
    expect(builtFrames, [false, true]);

    await tester.pumpWidget(page());
    await tester.pumpWidget(page(videoView: next));
    expect(builtFrames, [false, true, false, true]);
    expect(first.isObserved, isFalse);
    expect(next.isObserved, isTrue);
    expect(tester.element(find.byType(SizedBox)), same(subtree));

    await tester.pumpWidget(const SizedBox());
    expect(next.isObserved, isFalse);
  });
}
