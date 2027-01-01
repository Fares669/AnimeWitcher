import 'package:animewitcher/features/manga/reader/widgets/manga_reader_trailing_advance.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

class _ReaderTail extends StatefulWidget {
  const _ReaderTail({required this.controller});

  final ScrollController controller;

  @override
  State<_ReaderTail> createState() => _ReaderTailState();
}

class _ReaderTailState extends State<_ReaderTail>
    with MangaReaderTrailingAdvance<_ReaderTail> {
  int _rows = 20;
  int advances = 0;
  int deferredChecks = 0;
  double? lastExtentAfter;

  @override
  ScrollController get trailingScrollController => widget.controller;
  @override
  bool get hasTrailingChapterPage => true;
  @override
  VoidCallback get trailingAdvanceCallback => () => advances++;

  @override
  void checkTrailingProximity(ScrollMetrics metrics) {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.postFrameCallbacks) {
      deferredChecks++;
    }
    lastExtentAfter = metrics.extentAfter;
    super.checkTrailingProximity(metrics);
  }

  void requestBatchChecks() {
    for (var i = 0; i < 20; i++) {
      checkTrailingProximitySoon();
    }
  }

  void settleShorterRows() => setState(() => _rows = 2);

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollNotification>(
    onNotification: handleTrailingScrollNotification,
    child: ListView.builder(
      controller: widget.controller,
      itemExtent: 50,
      itemCount: _rows,
      itemBuilder: (_, _) => const SizedBox(height: 50),
    ),
  );
}

Future<_ReaderTailState> _mount(
  WidgetTester tester,
  ScrollController controller,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 200,
            height: 200,
            child: _ReaderTail(controller: controller),
          ),
        ),
      ),
    ),
  );
  return tester.state<_ReaderTailState>(find.byType(_ReaderTail));
}

void main() {
  testWidgets('reader load batches share one final tail check', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final reader = await _mount(tester, controller);

    reader.requestBatchChecks();
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(reader.deferredChecks, 1);
    expect(reader.advances, 0);
    expect(reader.lastExtentAfter, greaterThan(0));

    reader.requestBatchChecks();
    controller.jumpTo(controller.position.maxScrollExtent);
    // Gesture/programmatic scroll still checks immediately, independent
    // of the deferred work requested by image batches.
    expect(reader.advances, 1);
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(reader.deferredChecks, 2);
    expect(reader.lastExtentAfter, 0);
    expect(reader.advances, 1);

    controller.jumpTo(0);
    controller.jumpTo(controller.position.maxScrollExtent);
    expect(reader.advances, 2);

    reader.requestBatchChecks();
    final beforeRemoval = reader.deferredChecks;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(reader.deferredChecks, beforeRemoval);
    expect(reader.advances, 2);
  });

  testWidgets('post-frame settlement checks its newly laid out tail next frame', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final reader = await _mount(tester, controller);

    // A batch of images settles in a post-frame callback before an already
    // queued check. Its smaller extent cannot be observed until next layout.
    tester.binding.addPostFrameCallback((_) {
      reader.settleShorterRows();
      reader.requestBatchChecks();
    });
    reader.requestBatchChecks();
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(reader.deferredChecks, 1);
    expect(reader.lastExtentAfter, greaterThan(0));
    expect(reader.advances, 0);

    await tester.pump();
    expect(reader.deferredChecks, 2);
    expect(reader.lastExtentAfter, 0);
    expect(reader.advances, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
