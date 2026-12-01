import 'package:animewitcher/core/services/artwork_fallback_service.dart';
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

void main() {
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
}
