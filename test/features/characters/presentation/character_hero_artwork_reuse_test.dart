import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/characters/presentation/anime_characters_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/character_details_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_portrait_image.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';

const _stock = bool.fromEnvironment('STOCK_CHARACTER_HERO_ART');
const _url = 'https://portrait.fixture.invalid/cast.png';
const _nextUrl = 'https://portrait.fixture.invalid/updated.png';
const _badUrl = 'https://portrait.fixture.invalid/broken.png';
const _shot = ValueKey('character-hero-app-shot');

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _LocalPhotos extends BaseCacheManager {
  _LocalPhotos(this.files);
  final Map<String, package_file.File> files;
  final requests = <(String, bool)>[];

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    requests.add((url, withProgress));
    final file = files[url];
    if (file == null) throw StateError('offline fixture portrait missing');
    yield FileInfo(file, FileSource.Cache, DateTime.utc(2099), url);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PortraitAccount extends AnimeWitcherAccountService {
  _PortraitAccount(MemoryStorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));
  final favoriteWrite = Completer<bool>();
  int favoriteWrites = 0;
  bool favorite = false;

  @override
  bool get isSignedIn => true;
  @override
  String get accountUid => 'fixture-character-account';

  @override
  Future<bool> isFavoriteCharacter(String id) async => favorite;

  @override
  Future<bool> toggleFavoriteCharacter(String id) async {
    expect(id, 'art-cast');
    favoriteWrites++;
    return favorite = await favoriteWrite.future;
  }
}

class _PortraitNative extends AnimeWitcherNativeProvider {
  _PortraitNative(MemoryStorageService storage)
    : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (url, _) =>
                  throw StateError('Unexpected HTTP: ${url.uri}'),
            ),
          ),
        SettingsRepository(storage),
      );

  final calls = <String>[];
  Completer<AnimeWitcherCharacterDocument?>? pendingDocument;
  Completer<List<AnimeWitcherCharacterShow>>? pendingShows =
      Completer<List<AnimeWitcherCharacterShow>>();
  AnimeWitcherCharacterDocument? document = const AnimeWitcherCharacterDocument(
    id: 'art-cast',
    name: 'الشخصية الأولى',
    imageUrl: _url,
    likes: 9,
  );

  @override
  Future<List<Actor>> getAnimeCharactersByRole(String id, String role) async {
    calls.add('cast:$id:$role');
    return [Actor(id: 'art-cast', name: 'الشخصية الأولى', image: _url)];
  }

  @override
  Future<AnimeWitcherCastPage> getAnimeCharacterPage(
    String animeId, {
    String? role,
    AnimeWitcherCastCursor? cursor,
    bool forceRefresh = false,
  }) async => AnimeWitcherCastPage(
    items: role == null
        ? await getAnimeCharacters(animeId)
        : await getAnimeCharactersByRole(animeId, role),
  );

  @override
  Future<AnimeWitcherCharacterDocument?> getCharacterDocument(String id) async {
    calls.add('doc:$id');
    final pending = pendingDocument;
    pendingDocument = null;
    return pending == null ? document : await pending.future;
  }

  @override
  Future<List<AnimeWitcherCharacterShow>> getCharacterAnimes(
    AnimeWitcherCharacterDocument doc,
  ) async {
    calls.add('shows:${doc.id}');
    final pending = pendingShows;
    pendingShows = null;
    return pending == null ? const [] : await pending.future;
  }
}

typedef _Config = ({
  Hero hero,
  CharacterPortraitImage portrait,
  ImageProvider<Object> provider,
  Object key,
  (int, int) dimensions,
});

final _screen = find.byType(CharacterDetailsScreen);
Finder get _photo =>
    find.descendant(of: _screen, matching: find.byType(CharacterPortraitImage));
Finder get _raw => find.descendant(
  of: _photo,
  matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
);
Finder _toolbar(String tooltip) => find.byTooltip(tooltip);

Future<void> _pulse(WidgetTester tester, [int count = 4]) async {
  for (var i = 0; i < count; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 45));
  }
}

Future<void> _await(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 160 && !ready(); i++) {
    await _pulse(tester, 1);
  }
  expect(ready(), isTrue);
}

Future<_Config> _capture(WidgetTester tester) async {
  final octo = tester.widget<OctoImage>(
    find.descendant(of: _photo, matching: find.byType(OctoImage)),
  );
  final img = tester.widget<RawImage>(_raw).image!;
  return (
    hero: tester.widget<Hero>(
      find.descendant(
        of: _screen,
        matching: find.byWidgetPredicate(
          (w) => w is Hero && w.tag == 'character-art-cast',
        ),
      ),
    ),
    portrait: tester.widget<CharacterPortraitImage>(_photo),
    provider: octo.image,
    key: await octo.image.obtainKey(ImageConfiguration.empty),
    dimensions: (img.width, img.height),
  );
}

Future<String> _raster(WidgetTester tester) async {
  final render = tester.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  return (await tester.runAsync(() async {
    final frame = await render.toImage();
    try {
      final bytes = (await frame.toByteData())!;
      return sha256.convert(bytes.buffer.asUint8List()).toString();
    } finally {
      frame.dispose();
    }
  }))!;
}

Future<Uint8List> _pattern(bool swapped) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(Color(swapped ? 0xff77559c : 0xff4b73ae), ui.BlendMode.src);
  for (int i = 0; i < 13; i++) {
    canvas.drawRect(
      Rect.fromLTWH(23.0 * i, 57.0 * i, 115, 193),
      Paint()
        ..color = Color.fromARGB(255, i * 19, swapped ? 151 : 87, 205 - i * 11),
    );
  }
  final picture = recorder.endRecording();
  final img = await picture.toImage(640, 960);
  picture.dispose();
  try {
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
    return png.buffer.asUint8List();
  } finally {
    img.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late BaseCacheManager originalManager;
  late PathProviderPlatform originalPaths;
  late Map<String, package_file.File> files;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('af-cast-hero-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(temp.path);
    originalManager = CachedNetworkImageProvider.defaultCacheManager;
    if (originalManager is CacheManager) {
      await (originalManager as CacheManager).config.repo.open();
      await (originalManager as CacheManager).config.fileSystem.createFile(
        'prep',
      );
    }
    const fs = LocalFileSystem();
    files = {
      for (final (url, name, changed) in [
        (_url, 'cast.png', false),
        (_nextUrl, 'updated.png', true),
      ])
        url: await fs
            .file('${temp.path}/$name')
            .writeAsBytes(await _pattern(changed), flush: true),
    };
  });

  tearDownAll(() async {
    CachedNetworkImageProvider.defaultCacheManager = originalManager;
    if (originalManager is CacheManager) await originalManager.dispose();
    PathProviderPlatform.instance = originalPaths;
    await temp.delete(recursive: true);
  });

  testWidgets(
    'a real RTL cast hero skips same-artwork updates and keeps native visual behavior',
    (tester) async {
      final oldQuality = highQualityArtwork.value;
      final cache = PaintingBinding.instance.imageCache;
      cache
        ..clear()
        ..clearLiveImages();
      highQualityArtwork.value = true;
      final photos = _LocalPhotos(files);
      CachedNetworkImageProvider.defaultCacheManager = photos;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.reset();
        highQualityArtwork.value = oldQuality;
        CachedNetworkImageProvider.defaultCacheManager = originalManager;
        cache
          ..clear()
          ..clearLiveImages();
      });
      final storage = MemoryStorageService();
      final account = _PortraitAccount(storage);
      final native = _PortraitNative(storage);
      final firstShows = native.pendingShows!;
      addTearDown(() {
        if (!firstShows.isCompleted) firstShows.complete(const []);
        if (!account.favoriteWrite.isCompleted)
          account.favoriteWrite.complete(false);
      });
      await tester.runAsync(TestFonts.loadWalkthroughFonts);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            activeProviderProvider.overrideWithValue(native),
            animeWitcherAccountServiceProvider.overrideWithValue(account),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(fontFamily: 'NotoSansArabic'),
            builder: (_, child) => RepaintBoundary(key: _shot, child: child),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  child: const Text('قائمة الممثلين'),
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const AnimeCharactersScreen(
                        animeId: 'original-series',
                        characterType: 'Main',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final castCard = find.byType(CharacterPosterCard);
      await tester.tap(find.text('قائمة الممثلين'));
      await _await(tester, () => castCard.hitTestable().evaluate().isNotEmpty);
      await _pulse(tester, 35);
      await tester.tap(castCard.hitTestable());
      await _await(tester, () => _raw.evaluate().length == 1);
      await _pulse(tester, 35);
      expect(Directionality.of(tester.element(_screen)), TextDirection.rtl);
      expect(photos.requests, [(_url, false)]);
      final changes = <_Config>[await _capture(tester)];

      firstShows.complete(const []);
      await _pulse(tester);
      changes.add(await _capture(tester));
      final detailInitial = await _raster(tester);

      await tester.tap(_toolbar('إضافة إلى المفضلة').hitTestable());
      await _pulse(tester);
      expect(account.favoriteWrites, 1);
      expect(_toolbar('إزالة من المفضلة'), findsOneWidget);
      changes.add(await _capture(tester));
      account.favoriteWrite.complete(true);
      await _pulse(tester);
      changes.add(await _capture(tester));
      expect(_toolbar('إزالة من المفضلة'), findsOneWidget);
      await _pulse(tester, 12);
      final favorited = await _raster(tester);
      expect(favorited, isNot(detailInitial));

      final unchangingDocument = Completer<AnimeWitcherCharacterDocument?>();
      final sameShows = Completer<List<AnimeWitcherCharacterShow>>();
      native.pendingDocument = unchangingDocument;
      native.pendingShows = sameShows;
      addTearDown(() {
        if (!unchangingDocument.isCompleted) unchangingDocument.complete(null);
        if (!sameShows.isCompleted) sameShows.complete(const []);
      });
      final refreshIndicator = tester.state<RefreshIndicatorState>(
        find.descendant(of: _screen, matching: find.byType(RefreshIndicator)),
      );
      final refresh = refreshIndicator.show();
      await _await(
        tester,
        () => native.calls.where((v) => v.startsWith('doc:')).length == 2,
      );
      await _pulse(tester);
      changes.add(await _capture(tester));
      unchangingDocument.complete(native.document);
      await _await(
        tester,
        () => native.calls.where((v) => v.startsWith('shows:')).length == 2,
      );
      await refresh;
      await _pulse(tester);
      changes.add(await _capture(tester));
      sameShows.complete(const []);
      await _pulse(tester, 20);
      changes.add(await _capture(tester));
      expect(await _raster(tester), favorited);
      expect(photos.requests, [(_url, false)]);

      final original = changes.first;
      for (final after in changes.skip(1)) {
        expect(after.key, original.key);
        expect(after.dimensions, original.dimensions);
      }
      final heroes = Set<Hero>.identity()..addAll(changes.map((c) => c.hero));
      final portraits = Set<CharacterPortraitImage>.identity()
        ..addAll(changes.map((c) => c.portrait));
      final providers = Set<ImageProvider<Object>>.identity()
        ..addAll(changes.map((c) => c.provider));
      expect(heroes.length, _stock ? changes.length : 1);
      expect(portraits.length, _stock ? changes.length : 1);
      expect(providers.length, _stock ? changes.length : 1);

      // Inherited attributes must still reach a reused portrait.
      tester.view.physicalSize = const Size(844, 390);
      await _pulse(tester, 8);
      final landscape = await _capture(tester);
      final landscapeHash = await _raster(tester);
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1688, 780);
      await _await(tester, () {
        return _raw.evaluate().length == 1 &&
            tester.widget<RawImage>(_raw).image!.width !=
                landscape.dimensions.$1;
      });
      await _pulse(tester, 30);
      final dense = await _capture(tester);
      expect(dense.key, isNot(landscape.key));
      final denseHash = await _raster(tester);
      highQualityArtwork.value = false;
      await _await(tester, () {
        return _raw.evaluate().length == 1 &&
            tester.widget<RawImage>(_raw).image!.width != dense.dimensions.$1;
      });
      await _pulse(tester, 30);
      final standard = await _capture(tester);
      expect(standard.key, isNot(dense.key));
      final standardHash = await _raster(tester);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      highQualityArtwork.value = true;
      await _pulse(tester, 30);

      AnimeWitcherCharacterDocument updated(String? restartUrl, String label) =>
          AnimeWitcherCharacterDocument(
            id: 'art-cast',
            name: label,
            imageUrl: restartUrl,
            likes: 9,
          );

      // A genuinely changed source or error label must not reuse the old input.
      native.document = updated(_badUrl, 'صورة متعذرة');
      final badRefresh = refreshIndicator.show();
      await _await(
        tester,
        () => find
            .descendant(
              of: _photo,
              matching: find.byType(ThumbnailErrorPlaceholder),
            )
            .evaluate()
            .isNotEmpty,
      );
      await badRefresh;
      await _pulse(tester, 12);
      expect(tester.widget<CharacterPortraitImage>(_photo).name, 'صورة متعذرة');

      native.document = updated(_nextUrl, 'الشخصية المحدثة');
      final recovered = refreshIndicator.show();
      await _await(
        tester,
        () =>
            _photo.evaluate().isNotEmpty &&
            tester.widget<CharacterPortraitImage>(_photo).url == _nextUrl &&
            _raw.evaluate().length == 1,
      );
      await recovered;
      await _pulse(tester, 32);
      final replacement = await _capture(tester);
      expect(replacement.portrait.name, 'الشخصية المحدثة');
      expect(replacement.key, isNot(original.key));
      expect(replacement.dimensions, original.dimensions);
      final refreshedHash = await _raster(tester);
      expect(refreshedHash, isNot(favorited));

      final afterReplacement = photos.requests.length;
      native.document = updated(_nextUrl, 'الاسم المحدث فقط');
      final rename = refreshIndicator.show();
      await _await(
        tester,
        () =>
            tester.widget<CharacterPortraitImage>(_photo).name ==
            'الاسم المحدث فقط',
      );
      await rename;
      await _pulse(tester, 16);
      final renamed = await _capture(tester);
      expect(renamed.key, replacement.key);
      expect(renamed.portrait, isNot(same(replacement.portrait)));
      expect(photos.requests, hasLength(afterReplacement));

      // The tapped cast card now owns the route's CardFlight, rather
      // than launching a separate portrait Hero shuttle over the handoff.
      final activeState = tester.state<State>(_screen);
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      expect(
        CardFlight.isFlightRoute(ModalRoute.of(activeState.context)),
        isTrue,
      );
      final flightClip = find.byKey(const ValueKey('card-flight-clip'));
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(flightClip, findsOneWidget);
      expect(castCard.hitTestable(), findsNothing);
      await _pulse(tester, 34);
      expect(activeState.mounted, isFalse);
      expect(flightClip, findsNothing);
      expect(castCard.hitTestable(), findsOneWidget);

      // No character hero is retained across a route pop. A fresh route with a
      // missing document displays the existing retry, then loads its new art.
      native.document = null;
      await tester.tap(castCard.hitTestable());
      await _await(
        tester,
        () => find.text('إعادة المحاولة').hitTestable().evaluate().isNotEmpty,
      );
      expect(_photo, findsNothing);
      native.document = updated(_nextUrl, 'شخصية بعد العودة');
      await tester.tap(find.text('إعادة المحاولة').hitTestable());
      await _await(tester, () => _raw.evaluate().length == 1);
      await _pulse(tester, 32);
      expect(tester.state<State>(_screen), isNot(same(activeState)));
      expect(
        tester.widget<CharacterPortraitImage>(_photo).name,
        'شخصية بعد العودة',
      );
      final reopened = await _raster(tester);
      expect(tester.takeException(), isNull);
      debugPrint(
        'CAST_HERO_CONFIGS samples=${changes.length} heroes=${heroes.length} portraits=${portraits.length} providers=${providers.length} initial=${original.dimensions}',
      );
      debugPrint(
        'CAST_HERO_PARITY hashes=$detailInitial,$favorited,$landscapeHash,$denseHash,$standardHash,$refreshedHash,$reopened dims=${landscape.dimensions}/${dense.dimensions}/${standard.dimensions} art=${photos.requests} native=${native.calls}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
