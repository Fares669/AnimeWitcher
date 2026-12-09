import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _stock = bool.fromEnvironment('AW_LIBRARY_NATIVE_STOCK');
const _poster = 'https://library-page-test.invalid/one.png';
const _boundary = ValueKey<String>('native-library-page-hydration-raster');
const _owner = 'fixture-account';
const _profile = 'fixture-profile';
const _phase = #libraryPageHydrationSample;

String _anime(int index) => 'https://animewitcher.com/watch/shelf-$index';
String _manga(int index) => 'https://animewitcher.com/manga/manga-$index';
const _alias = 'https://animewitcher.com/WATCH/shelf-0?variant=older';
const _aliasTitle = 'العنوان البديل الأخير';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Sample {
  int urls = 0;
  int hydrations = 0;
}

// Hive stores each supplied map in its real synchronous in-memory frame.
// isDubbed is read once by _hydrateLibraryCard, not by the shape guard or
// alias ranking. Restrict accounting to the real cloud page call's Zone.
class _ObservedRow extends MapBase<dynamic, dynamic> {
  _ObservedRow(this._values);
  final Map<dynamic, dynamic> _values;

  @override
  Iterable<dynamic> get keys => _values.keys;
  @override
  dynamic operator [](Object? key) {
    if (Zone.current[_phase] case final _Sample sample) {
      if (key == 'url') sample.urls++;
      if (key == 'isDubbed') sample.hydrations++;
    }
    return _values[key];
  }

  @override
  void operator []=(dynamic key, dynamic value) => _values[key] = value;
  @override
  void clear() => _values.clear();
  @override
  dynamic remove(Object? key) => _values.remove(key);
}

_ObservedRow _row(
  String url,
  String title, {
  String type = 'anime',
  num updatedAt = 300,
  Object? year = 2021,
}) => _ObservedRow({
  'url': url,
  'title': title,
  'posterUrl': _poster,
  'bannerUrl': _poster,
  'description': 'وصف $title',
  'type': type,
  'year': year,
  'catalogType': 'tv',
  'isDubbed': false,
  'status': 'completed',
  'updatedAt': updatedAt,
  // All real Library UI cards come from the remote watching page rather than
  // a merged local watching shelf; raw Hive rows still supply their fallbacks.
  'libraryCategory': 'completed',
});

Map<dynamic, dynamic> _rows({int length = 360}) => {
  for (var i = 0; i < length; i++)
    i: i < 280
        ? _row(
            _anime(i),
            'مسلسل محفوظ $i',
            updatedAt: 2000 - i.toDouble(),
            year: 2011 + i % 10 + 0.9,
          )
        : _row(_manga(i - 280), 'مانجا محفوظة ${i - 280}', type: 'manga'),
};

Dio _offlineDio(List<String> rejected) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        rejected.add(options.path);
        handler.reject(DioException(requestOptions: options));
      },
    ),
  );

class _Firestore extends FirestoreRestClient {
  _Firestore(List<String> unexpected) : super(dio: _offlineDio(unexpected));

  final docs = <FirestoreDocument>[];
  final cursors = <String?>[];
  final counts = <String?>[];
  final catalog = <(bool, List<String>)>[];
  Completer<void>? heldPage;

  void put(String id, {bool manga = false, bool compact = false}) {
    final collection = manga ? 'user_manga' : 'user_anime';
    final docRef = manga ? 'manga_list' : 'anime_list';
    final type = manga ? 'manga' : 'anime';
    docs.add(
      FirestoreDocument(
        id: 'legacy-$id',
        path: 'users/$_profile/$collection/legacy-$id',
        fields: {
          'type': 'watching',
          'doc_ref': '$docRef/$id',
          'date': DateTime.utc(2026, 1, 1),
          if (compact)
            'animewitcher_item': {
              'title': 'من الخادم $id',
              'url': manga
                  ? 'https://animewitcher.com/manga/$id'
                  : 'https://animewitcher.com/watch/$id',
              'posterUrl': _poster,
              'type': type,
            },
        },
      ),
    );
  }

  Iterable<FirestoreDocument> _matching(String collection, String? type) =>
      docs.where(
        (doc) =>
            doc.path.startsWith('$collection/') &&
            (type == null || doc.fields['type'] == type),
      );

  @override
  Future<List<FirestoreDocument>> queryLibraryDocumentsPage(
    String collectionPath,
    String idToken, {
    String? type,
    FirestoreDocument? startAfter,
    int limit = 30,
  }) async {
    expect(idToken, 'fixture-token');
    expect(limit, 30);
    cursors.add(startAfter?.id);
    await heldPage?.future;
    final ordered = _matching(collectionPath, type).toList(growable: false);
    final start = startAfter == null ? 0 : ordered.indexOf(startAfter) + 1;
    return ordered.skip(start).take(limit).toList(growable: false);
  }

  @override
  Future<int> countLibraryDocuments(
    String collectionPath,
    String idToken, {
    String? type,
  }) async {
    expect(idToken, 'fixture-token');
    counts.add(type);
    return _matching(collectionPath, type).length;
  }

  @override
  Future<Map<String, Map<String, dynamic>>> fetchCatalogLibraryFields(
    List<String> ids,
    String idToken, {
    required bool manga,
  }) async {
    expect(idToken, 'fixture-token');
    catalog.add((manga, List.of(ids)));
    return {
      for (final id in ids)
        if (id.startsWith('catalog-'))
          id: {'name': 'معلومات $id', 'image': _poster},
    };
  }
}

class _Secure extends SecureTokenStorage {
  _Secure(super.storage, this.values);
  final Map<String, String> values;
  @override
  Future<String?> read(String key) async => values[key];
}

class _Account extends AnimeWitcherAccountService {
  _Account(StorageService storage, _Firestore firestore)
    : super(
        storage: storage,
        firestore: firestore,
        secureStorage: _Secure(storage, {
          'animewitcher_account_session_v1': jsonEncode(
            AnimeWitcherSession(
              uid: _owner,
              idToken: 'fixture-token',
              refreshToken: 'unused-fixture-refresh',
              expiresAt: DateTime.utc(2090),
              signInMethod: AnimeWitcherSignInMethod.email,
              email: 'fixture@example.invalid',
            ).toJson(),
          ),
          'animewitcher_account_profile_v1': jsonEncode(
            const AnimeWitcherProfile(
              documentId: _profile,
              uid: _owner,
              signInMethod: AnimeWitcherSignInMethod.email,
              email: 'fixture@example.invalid',
              userName: 'Fixture',
            ).toJson(),
          ),
        }),
      );

  final samples = <_Sample>[];
  final pages = <AnimeWitcherLibraryPage>[];

  @override
  Future<AnimeWitcherLibraryPage> fetchLibraryPage({
    required LibraryCategory category,
    bool manga = false,
    AnimeWitcherLibraryCursor? cursor,
  }) async {
    final sample = _Sample();
    samples.add(sample);
    final page = await runZoned(
      () => super.fetchLibraryPage(
        category: category,
        manga: manga,
        cursor: cursor,
      ),
      zoneValues: {_phase: sample},
    );
    pages.add(page);
    return page;
  }
}

class _NoNetworkProfile extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
  @override
  Future<void> refreshFromServer() async {}
}

// Isolate only the settings count sidecar from FakeAsync file writes. All
// local cards are still persisted/projected through the real StorageService.
class _WidgetStorage extends StorageService {
  final _counts = <(String, String, String), Map<String, int>>{};

  @override
  Map<String, int> getCachedLibraryCounts({
    required String providerKey,
    required String accountKey,
    required String mediaKindKey,
  }) => _counts[(providerKey, accountKey, mediaKindKey)] ?? const {};

  @override
  Future<void> setCachedLibraryCounts({
    required String providerKey,
    required String accountKey,
    required String mediaKindKey,
    required Map<String, int> counts,
    bool merge = true,
  }) async {
    final key = (providerKey, accountKey, mediaKindKey);
    _counts[key] = {...?merge ? _counts[key] : null, ...counts};
  }
}

Future<({StorageService storage, Box<dynamic> box})> _storage({
  bool widget = false,
}) async {
  final temp = await Directory.systemTemp.createTemp('aw-native-shelf-');
  final before = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _Paths(temp.path);
  addTearDown(() async {
    try {
      await Hive.close();
      await temp.delete(recursive: true);
    } finally {
      PathProviderPlatform.instance = before;
    }
  });
  final storage = widget ? _WidgetStorage() : StorageService();
  await storage.init();
  await storage.setHighQualityPostersEnabled(false);
  await storage.setSelectedLibraryCategory('watching');
  return (storage: storage, box: Hive.box<dynamic>(StorageService.kLibraryBox));
}

Future<void> _cachePoster() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const Color(0xff2671c2), BlendMode.src);
  canvas.drawCircle(
    const Offset(26, 42),
    23,
    ui.Paint()..color = const Color(0xffe6bb50),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(45, 70);
  picture.dispose();
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await posterCacheManager.putFile(
      _poster,
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      fileExtension: 'png',
      maxAge: const Duration(days: 1),
    );
  } finally {
    image.dispose();
  }
}

Future<String> _raster(WidgetTester tester) async {
  final layer = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  return (await tester.runAsync(() async {
    final image = await layer.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

Future<void> _wait(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail(reason);
}

Map<String, dynamic> _json(MultimediaItem card) => card.toJson();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'native short page and closed Hive retain the original behavior',
    () async {
      final (storage: storage, box: box) = await _storage();
      await box.putAll(_rows(length: 12));
      final unexpected = <String>[];
      final firestore = _Firestore(unexpected)
        ..put('shelf-2')
        ..put('catalog-missing');
      final account = _Account(storage, firestore);
      await account.restoreCachedSession();
      final page = await account.fetchLibraryPage(
        category: LibraryCategory.watching,
      );
      expect(page.items.map((item) => item.title), [
        'مسلسل محفوظ 2',
        'معلومات catalog-missing',
      ]);
      expect(page.total, 2);
      expect(page.hasMore, isFalse);
      expect(account.samples.single.urls, 12);
      expect(account.samples.single.hydrations, 12);
      expect(firestore.catalog.single.$1, isFalse);
      expect(firestore.catalog.single.$2, ['catalog-missing']);
      await box.close();
      await expectLater(
        account.fetchLibraryPage(category: LibraryCategory.watching),
        throwsA(isA<HiveError>()),
      );
      expect(unexpected, isEmpty);
    },
  );

  test(
    'legacy snapshots preserve numeric ranks and updated alias winners',
    () async {
      final (storage: storage, box: box) = await _storage();
      await box.putAll({
        ..._rows(),
        360: _row(
          ' HTTP://WWW.ANIMEWITCHER.COM/watch/shelf-0/extra?x=1 ',
          'bad canonical duplicate',
          type: 'manga',
          updatedAt: 9999,
        ),
        361: _row(_alias, 'old title', updatedAt: -2),
        362: _row(
          'https://animewitcher.com/WATCH/shelf-1?alias=a',
          'A ordered title',
          updatedAt: -6.2,
        ),
        363: _row(
          'https://animewitcher.com/WATCH/shelf-1?alias=z',
          'z ordered title',
          updatedAt: -6.4,
        ),
        364: _row(
          '${_manga(2)}?alias=second',
          'بديل مانجا',
          type: 'manga',
          updatedAt: 12,
        ),
      });
      final unexpected = <String>[];
      final firestore = _Firestore(unexpected)
        ..put('shelf-0')
        ..put('shelf-1')
        ..put('manga-2', manga: true);
      final account = _Account(storage, firestore);
      await account.restoreCachedSession();
      final hold = Completer<void>();
      firestore.heldPage = hold;
      final inFlight = account.fetchLibraryPage(
        category: LibraryCategory.watching,
      );
      await Future<void>.delayed(Duration.zero);
      expect(firestore.cursors, [null]);
      await box.put(361, _row(_alias, _aliasTitle, updatedAt: -1));
      hold.complete();

      final page = await inFlight;
      final manga = await account.fetchLibraryPage(
        category: LibraryCategory.watching,
        manga: true,
      );
      final oracle = storage.getLibraryItems();
      expect(page.items.map(_json), [
        _json(oracle.singleWhere((item) => item.url == _alias)),
        _json(oracle.singleWhere((item) => item.title == 'z ordered title')),
      ]);
      expect(manga.items.map(_json), [
        _json(oracle.singleWhere((item) => item.title == 'بديل مانجا')),
      ]);
      expect(page.items.first.title, _aliasTitle);
      expect(page.items.first.year, 2021);
      expect(firestore.catalog, isEmpty);
      expect(unexpected, isEmpty);
      expect(account.samples.map((s) => s.urls), [365, 365]);
      expect(
        account.samples.map((s) => s.hydrations),
        _stock ? [364, 364] : [2, 1],
      );

      // A malformed unrelated row must still throw after the preceding
      // canonical card, even though it isn't one of the remote page's IDs.
      await box.put(
        10,
        _row(_anime(10), 'malformed row', updatedAt: 1998.5, year: '2019'),
      );
      await expectLater(
        account.fetchLibraryPage(category: LibraryCategory.watching),
        throwsA(isA<TypeError>()),
      );
      expect(account.samples.last.hydrations, 2);
    },
  );

  testWidgets(
    'Arabic native shelf keeps scrolling artwork and hydrates only visible IDs',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      final visibility = VisibilityDetectorController.instance.updateInterval;
      final quality = highQualityArtwork.value;
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      highQualityArtwork.value = true;
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value = quality;
        VisibilityDetectorController.instance.notifyNow();
        VisibilityDetectorController.instance.updateInterval = visibility;
        imageCache
          ..clear()
          ..clearLiveImages();
      });

      final unexpected = <String>[];
      final firestore = _Firestore(unexpected);
      for (var i = 0; i < 65; i++) {
        if (i == 45) {
          firestore.put('remote-only', compact: true);
        } else {
          firestore.put('shelf-$i');
        }
      }
      final fixture = (await tester.runAsync(() async {
        final result = await _storage(widget: true);
        await result.box.putAll({
          ..._rows(),
          360: _row(_alias, _aliasTitle, updatedAt: -1),
        });
        expect(result.box.get(0), isA<_ObservedRow>());
        await _cachePoster();
        final font = FontLoader('Readex Pro')
          ..addFont(
            rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
          );
        await font.load();
        final account = _Account(result.storage, firestore);
        await account.restoreCachedSession();
        return (storage: result.storage, account: account);
      }))!;
      final source = AnimeWitcherNativeProvider(
        _offlineDio(unexpected),
        SettingsRepository(fixture.storage),
      );
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(fixture.storage),
          secureTokenStorageProvider.overrideWithValue(
            _Secure(fixture.storage, {}),
          ),
          animeWitcherAccountServiceProvider.overrideWithValue(fixture.account),
          animeWitcherAccountControllerProvider.overrideWith(
            _NoNetworkProfile.new,
          ),
          activeProviderProvider.overrideWithValue(source),
          extensionManagerProvider.overrideWithValue([source]),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
          watchHistoryProvider.overrideWith(_History.new),
        ],
      );
      addTearDown(container.dispose);
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              locale: Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: RepaintBoundary(key: _boundary, child: LibraryScreen()),
            ),
          ),
        );
        final grid = find.byKey(
          const ValueKey<String>('library-grid-anime-watching'),
        );
        LibraryItemsGrid shelf() => tester.widget<LibraryItemsGrid>(grid);
        bool settledPage(int count) =>
            grid.evaluate().isNotEmpty &&
            shelf().items.length == count &&
            !shelf().loadingMore;
        expect(tester.takeException(), isNull);
        await _wait(
          tester,
          () => settledPage(30),
          'First native Arabic page was not visible and settled',
        );
        expect(Directionality.of(tester.element(grid)), TextDirection.rtl);
        expect(
          tester.widget<LibraryItemsGrid>(grid).items.first.title,
          _aliasTitle,
        );
        Finder paintedPoster() => find.descendant(
          of: grid,
          matching: find.byWidgetPredicate(
            (widget) => widget is RawImage && widget.image != null,
          ),
        );
        await _wait(
          tester,
          () => paintedPoster().evaluate().isNotEmpty,
          'Fixture posters never decoded',
        );
        await tester.pump(const Duration(milliseconds: 300));
        final first = await _raster(tester);

        final scrollable = find.descendant(
          of: grid,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          ),
        );
        for (final rowCount in [60, 65]) {
          expect(shelf().hasMore, isTrue);
          expect(shelf().loadFailed, isFalse);
          expect(shelf().onLoadMore, isNotNull);
          expect(scrollable, findsOneWidget);
          final position = tester.state<ScrollableState>(scrollable).position;
          final max = position.maxScrollExtent;
          expect(max, greaterThan(900));
          // Position just outside the pagination window, then use an actual
          // upward gesture to enter it. This exercises the real notification.
          position.jumpTo(max - 850);
          await tester.pump();
          await tester.drag(scrollable, const Offset(0, -630));
          await _wait(
            tester,
            () => settledPage(rowCount),
            'Missing Arabic dragged page $rowCount',
          );
        }
        final position = tester.state<ScrollableState>(scrollable).position;
        position.jumpTo(position.maxScrollExtent - 10);
        await _wait(
          tester,
          () => paintedPoster().evaluate().isNotEmpty,
          'Last-page artwork never decoded',
        );
        await tester.pump(const Duration(milliseconds: 300));
        final last = await _raster(tester);

        expect(fixture.account.pages.map((page) => page.items.length), [
          30,
          30,
          5,
        ]);
        expect(fixture.account.pages.map((page) => page.total), [65, 65, 65]);
        expect(fixture.account.pages.map((page) => page.hasMore), [
          true,
          true,
          false,
        ]);
        expect(
          fixture.account.pages[1].items[15].title,
          'من الخادم remote-only',
        );
        expect(firestore.cursors, [null, 'legacy-shelf-29', 'legacy-shelf-59']);
        expect(firestore.catalog, isEmpty);
        expect(unexpected, isEmpty);
        expect(first, isNot(last));
        expect(fixture.account.samples.map((s) => s.urls), [361, 361, 361]);
        final hydration = fixture.account.samples
            .map((s) => s.hydrations)
            .join(',');
        expect(hydration, _stock ? '361,361,361' : '30,29,5');
        debugPrint(
          'NATIVE_LIBRARY_HYDRATION pages=30,30,5 raw_visits=361,361,361 hydrated=$hydration counts=${firestore.counts.length}',
        );
        debugPrint('NATIVE_LIBRARY_RASTER phone=$first,$last');
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        // Expire the dependency's 10-second cleanup timer after collecting
        // both screenshots and unmounting, not during the paging measurement.
        await tester.pump(const Duration(seconds: 11));
        await tester.runAsync(() => posterCacheManager.dispose());
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
    },
  );
}
