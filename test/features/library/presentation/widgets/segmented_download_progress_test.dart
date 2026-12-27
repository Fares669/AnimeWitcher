import 'package:animewitcher/features/library/presentation/widgets/segmented_download_progress.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(body: SizedBox(width: 400, child: child)),
  );

  testWidgets('renders one aggregate bar even with parallel child telemetry', (
    tester,
  ) async {
    final task = DownloadTaskPresentation(
      taskId: 'episode-9',
      url: 'https://example.com/episode.mp4',
      chunks: 4,
    );

    await tester.pumpWidget(
      host(
        SegmentedDownloadProgress(
          task: task,
          value: 0.35,
          chunkProgress: const {
            'chunk-a': 0.10,
            'chunk-b': 0.25,
            'chunk-c': 0.50,
            'chunk-d': 0.75,
          },
          backgroundColor: Colors.black12,
          borderRadius: BorderRadius.circular(4),
        ),
      ),
    );

    final indicators = tester
        .widgetList<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        )
        .toList();
    expect(indicators, hasLength(1));
    expect(indicators.single.value, 0.35);
  });

  testWidgets(
    'renders one honest aggregate bar without child telemetry',
    (tester) async {
      final task = DownloadTaskPresentation(
        taskId: 'episode-10',
        url: 'https://example.com/episode.mp4',
        chunks: 4,
      );

      await tester.pumpWidget(
        host(
          SegmentedDownloadProgress(
            task: task,
            value: 0.35,
            backgroundColor: Colors.black12,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      );

      final indicators = tester
          .widgetList<LinearProgressIndicator>(
            find.byType(LinearProgressIndicator),
          )
          .toList();
      expect(indicators, hasLength(1));
      expect(indicators.single.value, 0.35);
    },
  );

  testWidgets(
    'uses aggregate progress when queued work units outnumber connection lanes',
    (tester) async {
      final task = DownloadTaskPresentation(
        taskId: 'episode-tail-balanced',
        url: 'https://example.com/episode.mp4',
        chunks: 4,
      );

      await tester.pumpWidget(
        host(
          SegmentedDownloadProgress(
            task: task,
            value: 0.42,
            chunkProgress: const {
              'part-0': 1.0,
              'part-1': 0.8,
              'part-2': 0.6,
              'part-3': 0.4,
              'part-4': 0.2,
              'part-5': 0.1,
              'part-6': 0.0,
              'part-7': 0.0,
            },
            backgroundColor: Colors.black12,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      );

      final indicators = tester
          .widgetList<LinearProgressIndicator>(
            find.byType(LinearProgressIndicator),
          )
          .toList();
      expect(indicators, hasLength(1));
      expect(indicators.single.value, 0.42);
    },
  );

  testWidgets('supports the thicker progress bar used by the download dialog', (
    tester,
  ) async {
    final task = DownloadTaskPresentation(
      taskId: 'episode-dialog',
      url: 'https://example.com/episode.mp4',
      chunks: 6,
    );

    await tester.pumpWidget(
      host(
        SegmentedDownloadProgress(
          task: task,
          value: 0.31,
          backgroundColor: Colors.black12,
          borderRadius: BorderRadius.circular(4),
          height: 8,
        ),
      ),
    );

    expect(
      tester.getSize(find.byType(SegmentedDownloadProgress)).height,
      8,
    );
  });
}
