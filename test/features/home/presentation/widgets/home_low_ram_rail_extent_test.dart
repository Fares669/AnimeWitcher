import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

(int, int, int) _triple(int id) => (27 + 5 * id, 43 + 6 * id, 99 + 3 * id);

Future<Uint8List> _poster(int id) async {
  final (r, g, b) = _triple(id);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
      .drawColor(ui.Color.fromARGB(255, r, g, b), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final frame = picture.toImageSync(40, 55);
  picture.dispose();
  try {
    return Uint8List.sublistView(
      (await frame.toByteData(format: ui.ImageByteFormat.png))!,
    );
  } finally {
    frame.dispose();
  }
}

void main() {
  testWidgets(
    'low-memory RTL Home rail keeps first-visible posters through a fling',
    (tester) async {
      const title = 'مختارات';
      const count = 30;
      const host = 'https://unused.invalid/rail0091';
      String url(int id) => '$host/$id.png';

      tester.view.physicalSize = const Size(400, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      configureArtworkMemoryClass(lowRamAndroid: true);
      addTearDown(() => configureArtworkMemoryClass(lowRamAndroid: false));
      final dir = Directory.systemTemp.createTempSync('home_rail_0091_');
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(dir.path);
      late final Completer<void> held;
      debugPrintSynchronously('ARTWORK0091 PHASE.png');
      final png = (await tester.runAsync(
        () async => Future.wait([
          for (var index = 0; index < count; index++) _poster(index),
        ]),
      ))!;
      var network = 0;
      var sawHeld = false;
      debugPrintSynchronously('ARTWORK0091 PHASE.cache');
      await tester.runAsync(() async {
        held = Completer<void>.sync();
        await http
            .runWithClient(
              () => posterCacheManager.getFileFromCache('setup-0091'),
              () => MockClient((request) async {
                final index = int.parse(
                  request.url.pathSegments.last.split('.').first,
                );
                network++;
                if (index == 8) {
                  sawHeld = true;
                  await held.future;
                }
                return http.Response.bytes(
                  png[index],
                  200,
                  headers: const {
                    'Content-Type': 'image/png',
                    'Cache-Control': 'max-age=3600',
                  },
                );
              }),
            )
            .timeout(const Duration(seconds: 5));
      });
      addTearDown(() async {
        if (!held.isCompleted) held.complete();
        // The repository mock may need real IO to settle on failing tests.
        await tester.runAsync(() async {
          try {
            await posterCacheManager.dispose().timeout(
              const Duration(seconds: 4),
            );
          } finally {
            PathProviderPlatform.instance = original;
            if (dir.existsSync()) dir.deleteSync(recursive: true);
          }
        });
      });

      final items = [
        for (var index = 0; index < count; index++)
          MultimediaItem(
            title: '$title $index',
            url: 'https://unused.invalid/show/$index',
            posterUrl: url(index),
          ),
      ];
      Widget home() => ProviderScope(
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: MediaHorizontalList(
                title: title,
                mediaList: items,
                category: ViewAllCategory.providerContent,
                warmProviderPosters: true,
                forcePortrait: true,
                showViewAll: false,
                onTap: (_) {},
              ),
            ),
          ),
        ),
      );
      final rail = find.byType(PagedRail);
      Finder keyFor(int i) =>
          find.byKey(ValueKey('$title-rail-$i'), skipOffstage: false);
      Map<int, RawImage?> shown() {
        final window = tester.getRect(rail);
        final result = <int, RawImage?>{};
        for (var index = 0; index < count; index++) {
          final finder = keyFor(index);
          if (finder.evaluate().isEmpty) continue;
          final clipped = tester.getRect(finder).intersect(window);
          if (clipped.width < 24 || clipped.height < 30) continue;
          final images = tester.widgetList<RawImage>(
            find.descendant(of: finder, matching: find.byType(RawImage)),
          );
          result[index] = images
              .where((image) => image.image != null)
              .firstOrNull;
        }
        return result;
      }

      Future<void> waitFor(bool Function() check, [int frames = 100]) async {
        for (var i = 0; i < frames && !check(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(check(), isTrue);
      }

      Future<List<String>> colors() async {
        final current = shown();
        expect(current, isNotEmpty);
        final marks = <String>[];
        for (final (id, raw) in current.entries.map(
          (entry) => (entry.key, entry.value),
        )) {
          expect(raw?.image, isNotNull, reason: 'poster $id');
          final data = (await tester.runAsync(
            () => raw!.image!.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          final (r, g, b) = _triple(id);
          expect(
            [data.getUint8(0), data.getUint8(1), data.getUint8(2)],
            [r, g, b],
          );
          marks.add('$id:$r,$g,$b');
        }
        return marks;
      }

      debugPrintSynchronously('ARTWORK0091 PHASE.cold');
      await tester.pumpWidget(home());
      await tester.pump();
      expect(find.byType(PagedRail), findsOneWidget);
      final coldMounted = find
          .byType(MultimediaCard, skipOffstage: false)
          .evaluate()
          .length;
      await waitFor(
        () => shown().isNotEmpty && shown().values.every((v) => v != null),
      );
      debugPrintSynchronously('ARTWORK0091 PHASE.coldVisible');
      final coldColors = await colors();
      await waitFor(() => sawHeld);
      expect(held.isCompleted, isFalse);
      await tester.runAsync(() async => held.complete());

      // Replay the same route with an empty decoded-memory cache, but real
      // persistent encoded files; cold native decode still occurs under fling.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      debugPrintSynchronously('ARTWORK0091 PHASE.diskFill');
      var seeded = false;
      Object? seedFailure;
      // Some cold requests began in the widget test's zone and still need
      // Flutter pumps. Let disk fill and both zones make progress together.
      await tester.runAsync(() async {
        unawaited(
          Future<void>(() async {
            try {
              for (var index = 0; index < count; index++) {
                await posterCacheManager.getSingleFile(url(index));
              }
            } catch (error) {
              seedFailure = error;
            } finally {
              seeded = true;
            }
          }),
        );
      });
      await waitFor(() => seeded, 300);
      expect(seedFailure, isNull);
      debugPrintSynchronously('ARTWORK0091 PHASE.fling');
      final warmNetwork = network;
      imageCache
        ..clear()
        ..clearLiveImages();
      await tester.pumpWidget(home());
      await tester.pump();
      final warmMounted = find
          .byType(MultimediaCard, skipOffstage: false)
          .evaluate()
          .length;
      await waitFor(
        () => shown().isNotEmpty && shown().values.every((v) => v != null),
      );
      expect(await colors(), coldColors);
      expect(tester.widget<PagedRail>(rail).controller!.offset, 0);

      final arrived = <int>{...shown().keys};
      final missed = <int>{};
      await tester.fling(rail, const Offset(310, 0), 1800);
      for (var frame = 0; frame < 60; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        for (final entry in shown().entries) {
          if (arrived.add(entry.key) && entry.value == null)
            missed.add(entry.key);
        }
      }
      await waitFor(
        () => shown().isNotEmpty && shown().values.every((v) => v != null),
      );
      final settled = await colors();
      expect(arrived.length, greaterThan(coldColors.length));
      expect(network, warmNetwork);
      debugPrintSynchronously(
        'ARTWORK0091 TRACE ${jsonEncode({'coldMounted': coldMounted, 'warmMounted': warmMounted, 'cold': coldColors, 'settled': settled, 'arrived': arrived.toList()..sort(), 'missed': missed.toList()..sort()})}',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
