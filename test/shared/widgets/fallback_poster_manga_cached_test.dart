import 'dart:async';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:dio/dio.dart';
// Match the route's Material compatibility API.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _MeasuredArtwork extends ArtworkFallbackService {
  _MeasuredArtwork() : super(Dio(), MemoryStorageService());

  var containsCalls = 0;
  var cachedCalls = 0;
  final fetched = <int?>[];
  final animeFetched = <int>[];

  @override
  bool hasResolved(int malId) => false;

  @override
  Future<String?> posterFor(int malId) async {
    animeFetched.add(malId);
    return null;
  }

  @override
  bool hasResolvedManga(int? malId, String title) {
    containsCalls++;
    return malId != null;
  }

  @override
  ({String? cover, String? banner})? cachedManga(int? malId, String title) {
    cachedCalls++;
    return malId == null ? null : (cover: null, banner: null);
  }

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) async {
    fetched.add(malId);
    return (cover: null, banner: null);
  }
}

class _RetitledArtwork extends ArtworkFallbackService {
  _RetitledArtwork() : super(Dio(), MemoryStorageService());

  final mangaCalls = <(int?, String)>[];
  final bannerCalls = <int>[];
  final mangaResult = Completer<({String? cover, String? banner})>();
  final bannerResult = Completer<String?>();

  @override
  ({String? cover, String? banner})? cachedManga(int? malId, String title) =>
      null;

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) {
    mangaCalls.add((malId, title));
    return mangaResult.future;
  }

  @override
  bool hasResolvedBanner(int malId) => false;

  @override
  Future<String?> bannerFor(int malId) {
    bannerCalls.add(malId);
    return bannerResult.future;
  }
}

void main() {
  for (final (label, manga, malId) in [
    ('known manga id', true, 2761940),
    ('manga title lookup', true, null),
    ('anime wide id', false, 2761941),
  ]) {
    testWidgets(
      'a metadata-only rename preserves the needed artwork route ($label)',
      (tester) async {
        const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0046_BASELINE');
        final service = _RetitledArtwork();
        final title = ValueNotifier<String>('Original label');
        final oldEnabled = artworkFallbackEnabled.value;
        applyArtworkFallbackEnabled(true);
        addTearDown(() {
          applyArtworkFallbackEnabled(oldEnabled);
          title.dispose();
        });
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              artworkFallbackServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<String>(
                  valueListenable: title,
                  builder: (_, label, _) => FallbackPosterImage(
                    imageUrl: '',
                    malId: malId,
                    title: label,
                    manga: manga,
                    preferBanner: !manga,
                    placeholder: (_) => const SizedBox.shrink(),
                    errorWidget: (_) => Text(label),
                  ),
                ),
              ),
            ),
          ),
        );
        title.value = 'Updated label';
        await tester.pump();
        if (manga) {
          expect(service.mangaCalls, [
            (malId, 'Original label'),
            if (baseline || malId == null) (malId, 'Updated label'),
          ]);
          service.mangaResult.complete((cover: null, banner: null));
        } else {
          expect(service.bannerCalls, [malId, if (baseline) malId]);
          service.bannerResult.complete(null);
        }
        await tester.pump();
        expect(find.text('Updated label'), findsOneWidget);
        expect(find.text('Original label'), findsNothing);
      },
    );
  }

  testWidgets(
    'a cached manga miss skips duplicate key construction and fetch',
    (tester) async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_BASELINE');
      final service = _MeasuredArtwork();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            artworkFallbackServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Wrap(
                children: [
                  for (var i = 1; i <= 25; i++)
                    SizedBox(
                      width: 44,
                      height: 45,
                      child: FallbackPosterImage(
                        imageUrl: '',
                        malId: i == 25 ? null : i,
                        title: i == 25 ? 'Unresolved manga' : 'Cached manga $i',
                        manga: true,
                        preferBanner: i.isEven,
                        placeholder: (_) => const SizedBox.shrink(),
                        errorWidget: (_) => const Text('no art'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (baseline) {
        expect(service.containsCalls, 25);
        expect(service.cachedCalls, 24);
      } else {
        expect(service.containsCalls, 0);
        expect(service.cachedCalls, 25);
      }
      expect(service.fetched, [
        null,
      ], reason: 'only the unresolved card may fetch');
      expect(find.text('no art'), findsNWidgets(25));
    },
  );

  testWidgets(
    'a reused manga card follows the anime switch only in anime mode',
    (tester) async {
      final service = _MeasuredArtwork();
      final initial = artworkFallbackEnabled.value;
      applyArtworkFallbackEnabled(false);
      addTearDown(() => applyArtworkFallbackEnabled(initial));
      const id = 792419;
      Future<void> mount({required bool manga}) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              artworkFallbackServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: FallbackPosterImage(
                  imageUrl: '',
                  malId: id,
                  manga: manga,
                  placeholder: (_) => const SizedBox.shrink(),
                  errorWidget: (_) => const Text('no art'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount(manga: true);
      final card = tester.state(find.byType(FallbackPosterImage));
      applyArtworkFallbackEnabled(true);
      tester.binding.scheduleFrame();
      await tester.pumpAndSettle();
      expect(service.animeFetched, isEmpty);
      applyArtworkFallbackEnabled(false);
      await mount(manga: false);
      expect(tester.state(find.byType(FallbackPosterImage)), same(card));
      applyArtworkFallbackEnabled(true);
      // The callback defers lookup to the next frame without scheduling one.
      tester.binding.scheduleFrame();
      await tester.pumpAndSettle();
      expect(service.animeFetched, [id]);
      await mount(manga: true);
      expect(tester.state(find.byType(FallbackPosterImage)), same(card));
      applyArtworkFallbackEnabled(false);
      applyArtworkFallbackEnabled(true);
      tester.binding.scheduleFrame();
      await tester.pumpAndSettle();
      expect(service.animeFetched, [id]);
      expect(service.fetched, isEmpty, reason: 'known manga misses are cached');
    },
  );
}
