import 'dart:io';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_sample_preview.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FixturePaths extends PathProviderPlatform {
  _FixturePaths(this.directory);
  final Directory directory;
  int calls = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    calls++;
    return directory.path;
  }
}

void main() {
  testWidgets(
    'unfiltered configured preview uses bundled bytes without disk copy',
    (tester) async {
      final paths = PathProviderPlatform.instance;
      final folder = Directory.systemTemp.createTempSync('aw-preview-empty-');
      final fixturePaths = _FixturePaths(folder);
      PathProviderPlatform.instance = fixturePaths;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Anime4kSamplePreview(
                mode: Anime4kMode.a,
                quality: Anime4kQuality.m,
                shaderDirectory: folder.path,
                titleColor: Colors.white,
                bodyColor: Colors.white,
              ),
            ),
          ),
        );
        final memory = find.byWidgetPredicate(
          (widget) => widget is Image && widget.image is MemoryImage,
        );
        // The manifest performs real local file IO; runAsync lets its events
        // resolve alongside the test clock without polling native playback.
        for (var i = 0; i < 100 && memory.evaluate().isEmpty; i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 8));
          });
          await tester.pump();
        }
        expect(memory, findsOneWidget);
        final image = tester.widget<Image>(memory).image as MemoryImage;
        final data = await rootBundle.load(Anime4kSamplePreview.assetPath);
        expect(
          image.bytes,
          orderedEquals(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          ),
        );
        final sample = File('${folder.path}/anime4k_sample.jpg');
        final copiedBytes = sample.existsSync() ? sample.lengthSync() : 0;
        debugPrintSynchronously(
          'PLAYBACK0886_SAMPLE_FILE_BYTES $copiedBytes supportDirectoryCalls=${fixturePaths.calls}',
        );
        expect(copiedBytes, 0);
        expect(fixturePaths.calls, 0);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        PathProviderPlatform.instance = paths;
        folder.deleteSync(recursive: true);
      }
    },
  );

  testWidgets('a missing local shader pack never claims to show an effect', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Anime4kSamplePreview(
            mode: Anime4kMode.a,
            quality: Anime4kQuality.s,
            shaderDirectory: '',
            titleColor: Colors.white,
            bodyColor: Colors.white,
          ),
        ),
      ),
    );
    final unchanged = find.byKey(
      const ValueKey('shader-preview-state-original'),
    );
    for (var i = 0; i < 80 && unchanged.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await tester.pump();
    }
    expect(unchanged, findsOneWidget);
    expect(find.byKey(const ValueKey('shader-preview-enhanced')), findsNothing);
    expect(find.text('Anime4K · A'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
