import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/debug_shots.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';

const _latestTitle = 'الحلقات الجديدة';
const _otherTitle = 'آخر الأعمال المضافة';
const _watchingLabel = 'أشاهده حاليًا';
const _native = AnimeWitcherAccountService.animeWitcherProvider;
const _frameKey = ValueKey('watching-home-frame');
const _markerKey = ValueKey('watching-poster-indicator');
const _gold = Color(0xfff6cf55);
const _rose = Color(0xffffb1c8);

final class _OfflineHome extends HomeData {
  _OfflineHome(this.data);

  final Map<String, List<MultimediaItem>> data;

  @override
  HomeState build() => HomeSuccess(data);
}

final class _History extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
}

final class _NativeSource extends AnimeWitcherNativeProvider {
  _NativeSource(StorageService storage)
    : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) => handler.reject(
                DioException(requestOptions: options, error: 'Offline fixture'),
              ),
            ),
          ),
        SettingsRepository(storage),
      );
}

final class _HomeStorage extends MemoryStorageService {
  @override
  Future<void> remove(String key) async => settings.remove(key);
}

final class _MemoryTokens extends SecureTokenStorage {
  _MemoryTokens(super.legacy);

  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> delete(String key) async => values.remove(key);

  void seed(String owner) {
    values['animewitcher_account_session_v1'] = jsonEncode(
      AnimeWitcherSession(
        uid: 'uid-$owner',
        idToken: 'offline-fixture-$owner',
        refreshToken: 'offline-only',
        expiresAt: DateTime.utc(2099),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    values['animewitcher_account_profile_v1'] = jsonEncode(
      AnimeWitcherProfile(
        documentId: 'profile-$owner',
        uid: 'uid-$owner',
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
  }
}

final class _PendingPointRead {
  final category = Completer<String>();
  final favorite = Completer<void>();
  final requests = <String>[];
}

final class _AccountBatches {
  _PendingPointRead? sharedPoint;
  final calls = <({String owner, List<String> ids, Object? mask})>[];
  final pending = <String, Completer<Map<String, String>>>{};
  final failures = <String>{};

  // All responses, even the delayed response from the previous account,
  // are generated in memory. An unexpected endpoint is never forwarded.
  Dio get dio => Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (sharedPoint case final point? when options.method == 'GET') {
            final path = options.uri.path;
            const base = '/documents/users/profile-a';
            final kind = switch (path) {
              String _ when path.endsWith('$base/user_anime/watch-one') =>
                'category',
              String _ when path.endsWith('$base/fav_anime/watch-one') =>
                'favorite',
              _ => null,
            };
            if (kind != null) {
              point.requests.add(kind);
              final fields = kind == 'category'
                  ? {
                      'type': {'stringValue': await point.category.future},
                    }
                  : await point.favorite.future.then((_) => <String, Object>{});
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  data: {'name': path, 'fields': fields},
                ),
              );
              return;
            }
          }
          final data = options.data;
          if (!options.path.endsWith(':batchGet') || data is! Map) {
            handler.reject(
              DioException(requestOptions: options, error: 'Offline fixture'),
            );
            return;
          }
          final documents = List<String>.from(data['documents'] as List);
          final owner =
              options.headers['Authorization'] == 'Bearer offline-fixture-b'
              ? 'b'
              : 'a';
          final ids = documents.map((path) => path.split('/').last).toList();
          calls.add((owner: owner, ids: ids, mask: data['mask']));
          expect(
            documents,
            everyElement(
              contains('/documents/users/profile-$owner/user_anime/'),
            ),
          );
          final categories =
              await (pending[owner]?.future ??
                  Future.value(const <String, String>{}));
          if (failures.contains(owner)) {
            handler.reject(DioException(requestOptions: options));
            return;
          }
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              data: [
                // Firestore does not promise response order matches the input.
                for (final (index, path) in documents.indexed.toList().reversed)
                  if (categories[ids[index]] case final category?)
                    {
                      'found': {
                        'name': path,
                        'fields': {
                          'type': {'stringValue': category},
                        },
                      },
                    }
                  else
                    {'missing': path},
              ],
            ),
          );
        },
      ),
    );
}

MultimediaItem _item(
  String id,
  String title,
  int number, {
  String provider = _native,
  String domain = 'animewitcher.com',
}) => MultimediaItem(
  title: title,
  url: 'https://$domain/watch/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: provider,
  episodeBadge: 'الحلقة $number',
);

final _recent = List<MultimediaItem>.unmodifiable([
  _item('new-one', 'نجمة الصباح', 10),
  _item('watch-one', 'رحلة إلى القمر', 11),
  _item('new-two', 'أحلام في الشتاء', 13),
  _item('watch-two', 'مدينة الغيوم', 8, domain: 'www.animewitcher.com'),
  _item('watch-one', 'مصدر مستقل', 3, provider: 'offline-foreign'),
]);

final _other = [_item('watch-one', 'عنوان في قسم آخر', 1)];

ProviderContainer _container(
  _NativeSource source,
  StorageService storage,
  AnimeWitcherAccountService account,
) => ProviderContainer(
  overrides: [
    storageServiceProvider.overrideWithValue(storage),
    animeWitcherAccountServiceProvider.overrideWithValue(account),
    activeProviderProvider.overrideWithValue(source),
    extensionManagerProvider.overrideWithValue([source]),
    mangaHasOwnTabProvider.overrideWithValue(true),
    continueWatchingProvider.overrideWith(_History.new),
    homeDataProvider.overrideWith(
      () => _OfflineHome({
        'Trending': const [],
        _latestTitle: _recent,
        _otherTitle: _other,
      }),
    ),
    homeMalRankingPageProvider.overrideWith(
      (_, _) async =>
          const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false),
    ),
    deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
  ],
);

Widget _app(ProviderContainer container, Color accent) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: const Color(0xff141316),
          colorScheme: ColorScheme.dark(
            primary: accent,
            onPrimary: const Color(0xff201c20),
          ),
          fontFamily: 'Readex Pro',
        ),
        home: const RepaintBoundary(key: _frameKey, child: HomeScreen()),
      ),
    );

Finder _rail(String title) => find.byWidgetPredicate(
  (widget) => widget is MediaHorizontalList && widget.title == title,
);

List<MultimediaItem> _order(
  WidgetTester tester, [
  String title = _latestTitle,
]) => tester.widget<MediaHorizontalList>(_rail(title)).mediaList;

Finder _markers([String title = _latestTitle]) =>
    find.descendant(of: _rail(title), matching: find.byKey(_markerKey));

Future<void> _pump(WidgetTester tester) async {
  for (var n = 0; n < 6; n++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  final directory = debugShotDirectory();
  if (directory == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_frameKey),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${directory.path}/$name.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

Future<
  ({
    ProviderContainer container,
    _MemoryTokens tokens,
    AnimeWitcherAccountService account,
  })
>
_openHome(
  WidgetTester tester,
  _AccountBatches batches, {
  bool signedIn = true,
  void Function(AnimeWitcherAccountService)? beforeMount,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final storage = _HomeStorage();
  final tokens = _MemoryTokens(storage);
  final account = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: tokens,
    firestore: FirestoreRestClient(dio: batches.dio),
  );
  if (signedIn) {
    tokens.seed('a');
    await account.restoreCachedSession();
  }
  beforeMount?.call(account);
  final container = _container(_NativeSource(storage), storage, account);
  addTearDown(container.dispose);
  await tester.pumpWidget(_app(container, _gold));
  await _pump(tester);
  return (container: container, tokens: tokens, account: account);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader('Readex Pro');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await fonts.load();
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });

  testWidgets('Home Watching pins matching anime in stable original cohorts', (
    tester,
  ) async {
    final response = Completer<Map<String, String>>();
    final batches = _AccountBatches()..pending['a'] = response;
    final (:container, account: _, tokens: _) = await _openHome(
      tester,
      batches,
    );
    expect(_order(tester), orderedEquals(_recent));
    expect(_markers(), findsNothing);
    await _capture(tester, 'home-watching-before');
    response.complete({
      'watch-one': 'watching',
      'watch-two': 'watching',
      'new-two': 'pin',
    });
    await _pump(tester);
    await _capture(tester, 'home-watching-after');

    final expected = [
      _recent[1],
      _recent[3],
      _recent[0],
      _recent[2],
      _recent[4],
    ];
    expect(_order(tester), orderedEquals(expected));
    expect(_recent.first.title, 'نجمة الصباح');
    expect(_markers(), findsNWidgets(2));
    expect(_order(tester, _otherTitle), orderedEquals(_other));
    expect(_markers(_otherTitle), findsNothing);
    final firstWatch = find.semantics.byLabel(
      RegExp('رحلة إلى القمر.*$_watchingLabel'),
    );
    expect(firstWatch, findsOne);
    expect(
      firstWatch.evaluate().single.getSemanticsData().hasAction(
        ui.SemanticsAction.tap,
      ),
      isTrue,
    );
    expect(find.text('الحلقة 11'), findsOneWidget);
    Finder episodeCard(MultimediaItem item) => find.descendant(
      of: _rail(_latestTitle),
      matching: find.byKey(
        ValueKey((item.provider, item.url, item.contentType)),
      ),
    );
    final firstRight = tester.getTopRight(episodeCard(_recent[1])).dx;
    final secondRight = tester.getTopRight(episodeCard(_recent[3])).dx;
    expect(firstRight, greaterThan(secondRight));
    expect(secondRight, greaterThan(0));
    debugPrint(
      'HOME_WATCHING RTL right edges=$firstRight,$secondRight '
      'order=${_order(tester).map((item) => item.title).toList()}',
    );
    final call = batches.calls.single;
    expect(call.owner, 'a');
    expect(
      call.ids,
      unorderedEquals(['new-one', 'watch-one', 'new-two', 'watch-two']),
    );
    expect(call.mask, {
      'fieldPaths': ['type'],
    });

    await tester.pumpWidget(_app(container, _rose));
    await tester.pump(const Duration(milliseconds: 240));
    await _pump(tester);
    expect(_order(tester), orderedEquals(expected));
    expect(batches.calls, hasLength(1));
    for (final badge in tester.widgetList<DecoratedBox>(_markers())) {
      expect((badge.decoration as BoxDecoration).color, _rose);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home Watching ignores delayed previous owner and guest lists', (
    tester,
  ) async {
    final first = Completer<Map<String, String>>();
    final second = Completer<Map<String, String>>();
    final batches = _AccountBatches()
      ..pending['a'] = first
      ..pending['b'] = second;
    final (:container, :account, :tokens) = await _openHome(tester, batches);
    final revision = container.read(accountDataRevisionProvider.notifier);
    await account.signOut();
    revision.bump();
    await _pump(tester);
    expect(_order(tester), orderedEquals(_recent));
    expect(_markers(), findsNothing);
    tokens.seed('b');
    await account.restoreCachedSession();
    revision.bump();
    await _pump(tester);

    first.complete({'watch-one': 'watching'});
    await _pump(tester);
    expect(_order(tester), orderedEquals(_recent));
    expect(_markers(), findsNothing);
    second.complete({'watch-two': 'watching'});
    await _pump(tester);
    expect(
      _order(tester),
      orderedEquals([
        _recent[3],
        _recent[0],
        _recent[1],
        _recent[2],
        _recent[4],
      ]),
    );
    expect(_markers(), findsOneWidget);
    expect(batches.calls.map((call) => call.owner), ['a', 'b']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Home Watching joins a known category request without favorites',
    (tester) async {
      final point = _PendingPointRead();
      final batches = _AccountBatches()..sharedPoint = point;
      var membershipFinished = false;
      await _openHome(
        tester,
        batches,
        beforeMount: (account) {
          final read = account.startAnimeLibraryRead(_recent[1].url)!;
          read.membership.then((_) => membershipFinished = true).ignore();
        },
      );
      try {
        expect(_order(tester), orderedEquals(_recent));
        expect(point.requests, unorderedEquals(['category', 'favorite']));
        expect(
          batches.calls.single.ids,
          unorderedEquals(['new-one', 'new-two', 'watch-two']),
        );
        point.category.complete('watching');
        await _pump(tester);
        expect(_order(tester).first, _recent[1]);
        expect(_markers(), findsOneWidget);
        expect(membershipFinished, isFalse);
        expect(batches.calls, hasLength(1));
        debugPrint(
          'HOME_WATCHING reused in-flight category before favorite settled',
        );
      } finally {
        if (!point.category.isCompleted) point.category.complete('watching');
        point.favorite.complete();
        await _pump(tester);
      }
      expect(membershipFinished, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Home Watching failure leaves the existing public feed usable', (
    tester,
  ) async {
    final batches = _AccountBatches()..failures.add('a');
    await _openHome(tester, batches);
    expect(_order(tester), orderedEquals(_recent));
    expect(_markers(), findsNothing);
    expect(find.text('الحلقة 10'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(batches.calls, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home Watching guests keep provider order and make no reads', (
    tester,
  ) async {
    final batches = _AccountBatches();
    await _openHome(tester, batches, signedIn: false);
    expect(_order(tester), orderedEquals(_recent));
    expect(_markers(), findsNothing);
    expect(batches.calls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
