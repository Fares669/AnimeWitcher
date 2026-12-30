import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/more/presentation/global_statistics_screen.dart';
import 'package:animewitcher/features/more/presentation/more_catalog_card.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_RANKING_REVISION_STOCK');

final class _Storage extends MemoryStorageService {
  int modelProjectionReads = 0;
  bool highQuality = false;

  @override
  bool isHighQualityPostersEnabled() {
    // Native _mapHit consults this getter once at MultimediaItem construction.
    // Exclude the app's unrelated poster settings reads.
    if (StackTrace.current.toString().contains(
      'AnimeWitcherNativeProvider._mapHit',
    )) {
      modelProjectionReads++;
    }
    return highQuality;
  }
}

final class _LocalAccount extends Fake implements AnimeWitcherAccountService {
  AnimeWitcherProfile? profile = const AnimeWitcherProfile(
    documentId: 'private-fixture-profile',
    uid: 'private-fixture-owner',
    signInMethod: AnimeWitcherSignInMethod.email,
    userName: 'حساب محلي',
  );
  int profileWrites = 0;
  int policyWrites = 0;
  int signOuts = 0;

  @override
  bool get hasRestorableSession => false;
  @override
  AnimeWitcherAccountSnapshot get snapshot =>
      AnimeWitcherAccountSnapshot(profile: profile);
  @override
  Future<AnimeWitcherAccountSnapshot> restoreCachedSession() async => snapshot;

  @override
  Future<AnimeWitcherAccountSnapshot> updateProfile({
    required String userName,
    required String bio,
    required String country,
    required String birthYear,
    Uint8List? avatarBytes,
    Uint8List? coverBytes,
  }) async {
    profile = profile!.copyWith(
      userName: userName,
      bio: bio,
      country: country,
      birthYear: birthYear,
    );
    profileWrites++;
    return snapshot;
  }

  @override
  Future<AnimeWitcherAccountSnapshot> updatePrivacySettings(
    AnimeWitcherPrivacySettings settings,
  ) async {
    profile = profile!.copyWith(privacySettings: settings);
    policyWrites++;
    return snapshot;
  }

  @override
  Future<void> signOut() async {
    profile = null;
    signOuts++;
  }
}

final class _ActiveCatalog extends ActiveProvider {
  _ActiveCatalog(this.initial);
  final AnimeWitcherNativeProvider initial;
  @override
  AnimeWitcherNativeProvider build() => initial;
  void switchTo(AnimeWitcherNativeProvider provider) => state = provider;
}

ResponseBody _json(Object data, int status) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

final class _Ranking {
  _Ranking(this.options);
  final RequestOptions options;
  final result = Completer<ResponseBody>();

  Map get query => (options.data as Map)['structuredQuery'] as Map;

  void release({int status = 200, int count = 23, int start = 0}) {
    result.complete(
      _json([
        for (var index = start; index < start + count; index++)
          {
            'document': {
              'name':
                  'projects/fixture/databases/(default)/documents/anime_list/fixture-$index',
              'fields': {
                'name': {'stringValue': 'عنوان الترتيب $index'},
                'details': {
                  'mapValue': {
                    'fields': {
                      'state': {'stringValue': 'مستمر'},
                    },
                  },
                },
                if (index == 0)
                  'tags': {
                    'arrayValue': {
                      'values': [
                        {'stringValue': 'ايتشي'},
                      ],
                    },
                  },
              },
            },
          },
      ], status),
    );
  }
}

final class _LocalRanking implements HttpClientAdapter {
  final requests = <_Ranking>[];
  final unexpected = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await requestStream?.drain<void>();
    final uri = options.uri;
    if (uri.host == 'firestore.googleapis.com' &&
        uri.path.endsWith('/documents:runQuery') &&
        options.method == 'POST') {
      final call = _Ranking(options);
      requests.add(call);
      return call.result.future;
    }
    unexpected.add(uri);
    return _json(const {}, 503);
  }

  @override
  void close({bool force = false}) {
    for (final request in requests) {
      if (!request.result.isCompleted) request.release(status: 503);
    }
  }
}

Future<void> _frames(WidgetTester tester, {int count = 15}) async {
  for (var index = 0; index < count; index++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets(
    'native Arabic Global Statistics isolates healthy rank rows on neutral profile changes',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final storage = _Storage();
      final localAccount = _LocalAccount();
      final transport = _LocalRanking();
      final dio = Dio()..httpClientAdapter = transport;
      addTearDown(() => dio.close(force: true));
      final provider = AnimeWitcherNativeProvider(
        dio,
        SettingsRepository(storage),
        isEcchiHidden: () =>
            (localAccount.profile?.privacySettings.hideEcchiAnime ?? false),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeProviderProvider.overrideWith(() => _ActiveCatalog(provider)),
            storageServiceProvider.overrideWithValue(storage),
            animeWitcherAccountServiceProvider.overrideWithValue(localAccount),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const MoreScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final entry = find.text('الإحصائيات العالمية').hitTestable();
      final route = find.byType(GlobalStatisticsScreen);
      expect(route, findsNothing);
      await tester.tap(entry);
      await _frames(tester);
      expect(route, findsOneWidget);
      expect(Directionality.of(tester.element(route)), TextDirection.rtl);
      expect(transport.requests, hasLength(1));
      final first = transport.requests.single;
      expect(first.query['limit'], 24);
      expect(first.query['offset'], isNull);
      expect(first.query['orderBy'], const [
        {
          'field': {'fieldPath': 'details.mal_rank'},
          'direction': 'ASCENDING',
        },
      ]);
      first.release();
      await tester.pumpAndSettle();
      expect(storage.modelProjectionReads, 23);
      final rank = AnimeWitcherGlobalRanking.all;
      final grid = find.byKey(
        PageStorageKey<String>('global-ranking-${rank.queryType}'),
      );
      ScrollPosition position() =>
          tester.widget<GridView>(grid).controller!.position;
      List<String> titles() {
        final delegate =
            tester.widget<GridView>(grid).childrenDelegate
                as SliverChildBuilderDelegate;
        final result = <String>[];
        for (var index = 0; index < delegate.estimatedChildCount!; index++) {
          final child = delegate.builder(tester.element(grid), index);
          if (child is MultimediaCard) result.add(child.title);
          if (child is MoreCatalogCard) result.add(child.item.title);
        }
        return result;
      }

      final originalTitles = titles();
      expect(originalTitles, [
        for (var index = 0; index < 23; index++) 'عنوان الترتيب $index',
      ]);
      final container = ProviderScope.containerOf(tester.element(route));
      final account = container.read(
        animeWitcherAccountControllerProvider.notifier,
      );
      final firstRevision = container.read(accountDataRevisionProvider);
      int neutralRestarts = 0;
      int preservedPositions = 0;
      for (var index = 0; index < 2; index++) {
        final oldPosition = position();
        expect(oldPosition.maxScrollExtent, greaterThan(0));
        oldPosition.jumpTo(oldPosition.maxScrollExtent * 0.4);
        await tester.pumpAndSettle();
        expect(oldPosition.pixels, greaterThan(0));
        final beforeOffset = oldPosition.pixels;
        await account.updateProfile(
          userName: 'اسم المحرر رقم $index',
          bio: 'غير مرتبط بالقائمة',
          country: '',
          birthYear: '',
        );
        expect(
          container.read(accountDataRevisionProvider),
          firstRevision + index + 1,
        );
        expect(
          (localAccount.profile?.privacySettings.hideEcchiAnime ?? false),
          isFalse,
        );
        await _frames(tester, count: 6);
        if (_stock) {
          expect(transport.requests, hasLength(index + 2));
          final neutral = transport.requests.last;
          expect(neutral.query, first.query);
          expect(grid, findsNothing);
          neutral.release();
          await tester.pumpAndSettle();
          expect(position(), isNot(same(oldPosition)));
          neutralRestarts++;
        } else {
          expect(transport.requests, hasLength(1));
          expect(position(), same(oldPosition));
          expect(position().pixels, beforeOffset);
          preservedPositions++;
        }
        expect(titles(), originalTitles);
      }
      expect(localAccount.profileWrites, 2);
      final extraQueries = _stock ? 2 : 0;
      final extraModels = _stock ? 46 : 0;
      expect(storage.modelProjectionReads, 23 + extraModels);
      debugPrint(
        'NATIVE_RANKING_REVISION_PAIR stock=$_stock neutral_restarts=$neutralRestarts '
        'requests=${transport.requests.length} rows=${titles().length} '
        'fresh_model_projections=${storage.modelProjectionReads - 23} '
        'preserved_positions=$preservedPositions',
      );

      await account.updatePrivacySettings(
        const AnimeWitcherPrivacySettings(hideEcchiAnime: true),
      );
      expect(localAccount.policyWrites, 1);
      expect(container.read(accountDataRevisionProvider), firstRevision + 3);
      await _frames(tester, count: 6);
      expect(transport.requests, hasLength(2 + extraQueries));
      final policy = transport.requests.last;
      expect(policy.query, first.query);
      policy.release();
      await tester.pumpAndSettle();
      expect(titles(), originalTitles.skip(1));
      expect(storage.modelProjectionReads, 45 + extraModels);

      position().jumpTo(0);
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(195, 245), const Offset(0, 365));
      await _frames(tester, count: 6);
      expect(transport.requests, hasLength(3 + extraQueries));
      final manual = transport.requests.last;
      expect(manual.query, first.query);
      manual.release(count: 24);
      await _frames(tester, count: 6);
      expect(titles().take(23), [
        for (var index = 1; index < 24; index++) 'عنوان الترتيب $index',
      ]);
      expect(storage.modelProjectionReads, 68 + extraModels);
      // Prefill can start the append; follow the ordinary scroll path while
      // that response is held so the footer is actually accessible on failure.
      position().jumpTo(position().maxScrollExtent);
      await _frames(tester, count: 6);
      expect(transport.requests, hasLength(4 + extraQueries));
      final failed = transport.requests.last;
      expect(failed.query['offset'], 24);
      failed.release(status: 503);
      await tester.pumpAndSettle();
      expect(storage.modelProjectionReads, 68 + extraModels);
      final retry = find
          .widgetWithText(TextButton, 'إعادة المحاولة')
          .hitTestable();
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await _frames(tester, count: 6);
      expect(transport.requests, hasLength(5 + extraQueries));
      final append = transport.requests.last;
      expect(append.query, failed.query);
      append.release(start: 24, count: 4);
      await tester.pumpAndSettle();
      expect(titles(), [
        for (var index = 1; index < 28; index++) 'عنوان الترتيب $index',
      ]);
      expect(storage.modelProjectionReads, 72 + extraModels);
      expect(transport.unexpected, isEmpty);
      expect(tester.takeException(), isNull);
      debugPrint(
        'NATIVE_RANKING_REVISION_PAIR_CONTROLS privacy=1 manual=1 '
        'append_error=1 retry=1 requests=${transport.requests.length} final_rows=27',
      );

      Future<void> editProfile(String bio) => account.updateProfile(
        userName: 'حساب محلي جديد',
        bio: bio,
        country: '',
        birthYear: '',
      );
      Future<_Ranking> waitForNewPageZero(int before) async {
        await _frames(tester, count: 6);
        expect(transport.requests, hasLength(before + 1));
        final request = transport.requests.last;
        expect(request.query, first.query);
        return request;
      }

      Future<_Ranking> pullHeld() async {
        position().jumpTo(0);
        await tester.pumpAndSettle();
        final before = transport.requests.length;
        await tester.dragFrom(const Offset(195, 245), const Offset(0, 365));
        return waitForNewPageZero(before);
      }

      // A settled rank must not hide a changed poster policy behind a profile
      // revision, even if the native account's ecchi policy stays the same.
      var before = transport.requests.length;
      storage.highQuality = true;
      await editProfile('poster quality changed');
      final highQuality = await waitForNewPageZero(before);
      expect(grid, findsNothing);
      highQuality.release();
      await tester.pumpAndSettle();
      expect(titles(), originalTitles.skip(1));

      // Preserve current reload/generation behavior during a real pending
      // pull, and never let its abandoned result overwrite the new view.
      final held = await pullHeld();
      before = transport.requests.length;
      await editProfile('request pending');
      final pendingReplacement = await waitForNewPageZero(before);
      held.release(start: 100, count: 7);
      await _frames(tester, count: 6);
      expect(grid, findsNothing);
      pendingReplacement.release();
      await tester.pumpAndSettle();
      expect(titles(), originalTitles.skip(1));

      // A genuine failed native query may still recover on a later update.
      final rejected = await pullHeld();
      rejected.release(status: 503);
      await tester.pumpAndSettle();
      before = transport.requests.length;
      await editProfile('recover failed request');
      final recovered = await waitForNewPageZero(before);
      recovered.release();
      await tester.pumpAndSettle();
      expect(titles(), originalTitles.skip(1));

      before = transport.requests.length;
      final replacementProvider = AnimeWitcherNativeProvider(
        dio,
        SettingsRepository(storage),
        isEcchiHidden: () =>
            (localAccount.profile?.privacySettings.hideEcchiAnime ?? false),
      );
      final active =
          container.read(activeProviderProvider.notifier) as _ActiveCatalog;
      active.switchTo(replacementProvider);
      await editProfile('same policies but different provider instance');
      final differentProvider = await waitForNewPageZero(before);
      differentProvider.release();
      await tester.pumpAndSettle();
      expect(titles(), originalTitles.skip(1));

      before = transport.requests.length;
      await account.signOut();
      expect(localAccount.signOuts, 1);
      final signedOut = await waitForNewPageZero(before);
      signedOut.release();
      await tester.pumpAndSettle();
      expect(titles(), originalTitles);
      expect(tester.takeException(), isNull);
      expect(transport.unexpected, isEmpty);
      debugPrint(
        'NATIVE_RANKING_REVISION_GUARDS quality=1 pending=1 failed=1 '
        'provider=1 signout=1 final_rows=${titles().length}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
