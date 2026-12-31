import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/characters/presentation/characters_screen.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/debug_shots.dart';

part 'characters_search_bar_work_cases.dart';

class _SignedOutAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    return const AnimeWitcherAccountSnapshot();
  }
}

Future<void> _loadWalkthroughFonts() => TestFonts.loadWalkthroughFonts();

Future<void> _writeShot(
  WidgetTester tester,
  String key,
  String filename,
) async {
  final artifacts = debugShotDirectory();
  if (artifacts == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  final image = await boundary.toImage(pixelRatio: 2);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  File('${artifacts.path}/$filename')
      .writeAsBytesSync(bytes!.buffer.asUint8List());
}

Widget _app({required Widget home, required Key shotKey}) {
  return ProviderScope(
    overrides: [
      storageServiceProvider.overrideWithValue(StorageService()),
      animeWitcherAccountControllerProvider.overrideWith(_SignedOutAccount.new),
      extensionManagerProvider.overrideWithValue(
        const <AnimeWitcherProvider>[],
      ),
      activeProviderProvider.overrideWithValue(null),
    ],
    child: MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: 'NotoSansArabic',
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFEEC60A),
          surface: Color(0xFF000000),
          onSurface: Color(0xFFE5E7EB),
        ),
      ),
      home: RepaintBoundary(key: shotKey, child: home),
    ),
  );
}

const _fakeOwner = AnimeWitcherProfile(
  documentId: 'offline-favorite-reader',
  uid: 'offline-favorite-owner',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ',
);

class _FavoriteProfile extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _fakeOwner);

  void publish(AnimeWitcherAccountSnapshot value) => state = AsyncData(value);
}

class _FavoriteFixture extends AnimeWitcherAccountService {
  _FavoriteFixture(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  bool ownerActive = true;
  int requests = 0;
  Completer<AnimeWitcherFavoriteCharacterPage>? pendingFavorite;
  @override
  bool get isSignedIn => ownerActive;

  @override
  Future<AnimeWitcherFavoriteCharacterPage> loadFavoriteCharacters({
    FirestoreDocument? cursor,
    int limit = 30,
  }) async {
    requests++;
    if (pendingFavorite case final pending?) return pending.future;
    return AnimeWitcherFavoriteCharacterPage(
      items: [
        for (var index = 0; index < 30; index++)
          AnimeWitcherFavoriteCharacter(
            id: 'local-$index',
            malId: '${1000 + index}',
            name: 'مفضلة $index',
          ),
      ],
      hasMore: false,
    );
  }
}

class _SlowCharacterSearch extends AnimeWitcherNativeProvider {
  _SlowCharacterSearch(StorageService storage)
    : super(Dio(), SettingsRepository(storage));

  final queries = <String>[];
  final pending = <Completer<AnimeWitcherCharacterPage>>[];
  final catalogPages = <int>[];
  Completer<AnimeWitcherCharacterPage>? pendingBrowse;

  @override
  Future<AnimeWitcherCharacterPage> getCharactersPage({
    int page = 0,
    int hitsPerPage = animeWitcherCharacterBrowseHitsPerPage,
  }) async {
    catalogPages.add(page);
    if (pendingBrowse case final pending?) return pending.future;
    return AnimeWitcherCharacterPage(items: [], page: page, hasMore: false);
  }

  @override
  Future<AnimeWitcherCharacterPage> searchCharacters(String query) {
    queries.add(query);
    final deferred = Completer<AnimeWitcherCharacterPage>();
    pending.add(deferred);
    return deferred.future;
  }
}

class _CountedCharacters<T> extends ListBase<T> {
  _CountedCharacters(this.rows);
  final List<T> rows;
  int reads = 0;
  @override
  int get length => rows.length;
  @override
  set length(int value) => throw UnsupportedError('read-only provider rows');
  @override
  T operator [](int index) {
    reads++;
    return rows[index];
  }

  @override
  void operator []=(int index, T value) =>
      throw UnsupportedError('read-only provider rows');
}

void main() {
  group('C49 native character editor chrome', _registerCharacterEditorWork);

  testWidgets('Characters ignores old browse rows after entering a search', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = MemoryStorageService();
    final source = _SlowCharacterSearch(storage)
      ..pendingBrowse = Completer<AnimeWitcherCharacterPage>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountControllerProvider.overrideWith(
            _SignedOutAccount.new,
          ),
          extensionManagerProvider.overrideWithValue([source]),
          activeProviderProvider.overrideWithValue(source),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CharactersScreen(),
        ),
      ),
    );
    await tester.pump();
    expect(source.catalogPages, [0]);
    final field = find.byType(TextField);
    await tester.enterText(field, 'خالد');
    await tester.pump(const Duration(milliseconds: 600));
    expect(source.queries, ['خالد']);
    source.pending.single.complete(
      const AnimeWitcherCharacterPage(
        items: [AnimeWitcherCharacterHit(id: 'found', name: 'خالد الصحيح')],
        page: 0,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('خالد الصحيح'), findsWidgets);

    final stale = _CountedCharacters<AnimeWitcherCharacterHit>([
      for (var index = 0; index < 20; index++)
        AnimeWitcherCharacterHit(id: 'previous-$index', name: 'قديم $index'),
    ]);
    source.pendingBrowse!.complete(
      AnimeWitcherCharacterPage(items: stale, page: 0, hasMore: false),
    );
    await tester.pumpAndSettle();
    final oldVisible = find.text('قديم 0').evaluate().isNotEmpty;
    debugPrint(
      'NAV0765 retired_browse_rows=${stale.reads} old_visible=$oldVisible browse_requests=${source.catalogPages.length} search_requests=${source.queries.length}',
    );
    expect(stale.reads, 0);
    expect(oldVisible, isFalse);
    expect(find.text('خالد الصحيح'), findsWidgets);

    source.pendingBrowse = null;
    await tester.enterText(field, 'معلق');
    await tester.pump(const Duration(milliseconds: 600));
    final priorSearch = source.pending.last;
    expect(source.queries, ['خالد', 'معلق']);
    await tester.enterText(field, '');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(source.catalogPages, [0, 0]);
    priorSearch.complete(
      const AnimeWitcherCharacterPage(
        items: [AnimeWitcherCharacterHit(id: 'old-query', name: 'بحث قديم')],
        page: 0,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('بحث قديم'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('popular characters never fetches the signed-in favorites list', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = MemoryStorageService();
    final source = _SlowCharacterSearch(storage);
    final service = _FavoriteFixture(storage);
    const heading = 'الشخصيات الأكثر شعبية';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountControllerProvider.overrideWith(
            _FavoriteProfile.new,
          ),
          animeWitcherAccountServiceProvider.overrideWithValue(service),
          activeProviderProvider.overrideWithValue(source),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: const CharactersScreen.popular(title: heading),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(CharactersScreen));
    final scope = ProviderScope.containerOf(context, listen: false);
    scope.read(accountDataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(service.requests, 0);
    expect(source.catalogPages, [0]);
    expect(source.queries, isEmpty);
    expect(
      tester
          .renderObject<RenderParagraph>(find.text(heading))
          .didExceedMaxLines,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Favorite Characters skips a held page after sign-out', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = MemoryStorageService();
    final service = _FavoriteFixture(storage)
      ..pendingFavorite = Completer<AnimeWitcherFavoriteCharacterPage>();
    final profile = _FavoriteProfile();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountControllerProvider.overrideWith(() => profile),
          animeWitcherAccountServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CharactersScreen(favoritesOnly: true, embedded: true),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(service.requests, 1);
    final context = tester.element(find.byType(CharactersScreen));
    final scope = ProviderScope.containerOf(context, listen: false);
    service.ownerActive = false;
    profile.publish(const AnimeWitcherAccountSnapshot());
    scope.read(accountDataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(find.text('يجب تسجيل الدخول'), findsOneWidget);

    final stale = _CountedCharacters<AnimeWitcherFavoriteCharacter>([
      for (var index = 0; index < 30; index++)
        AnimeWitcherFavoriteCharacter(
          id: 'retired-$index',
          malId: '${700 + index}',
          name: 'متروك $index',
        ),
    ]);
    service.pendingFavorite!.complete(
      AnimeWitcherFavoriteCharacterPage(items: stale, hasMore: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('يجب تسجيل الدخول'), findsOneWidget);
    expect(find.text('متروك 0'), findsNothing);
    debugPrint(
      'NAV0766 signed_out_favorite_rows=${stale.reads} old_requests=${service.requests}',
    );
    expect(stale.reads, 0);
    expect(service.requests, 1);

    service.pendingFavorite = null;
    service.ownerActive = true;
    profile.publish(const AnimeWitcherAccountSnapshot(profile: _fakeOwner));
    scope.read(accountDataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(find.text('مفضلة 0'), findsWidgets);
    expect(find.text('متروك 0'), findsNothing);
    expect(service.requests, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Characters joins repeated submissions of its pending search', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = MemoryStorageService();
    final source = _SlowCharacterSearch(storage);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountControllerProvider.overrideWith(
            _SignedOutAccount.new,
          ),
          extensionManagerProvider.overrideWithValue([source]),
          activeProviderProvider.overrideWithValue(source),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: CharactersScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.enterText(field, '  ناروتو  ');
    await tester.pump(const Duration(milliseconds: 600));
    expect(source.queries, ['ناروتو']);
    for (var i = 0; i < 3; i++) {
      await tester.showKeyboard(field);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump(const Duration(milliseconds: 100));
    }
    debugPrint(
      'NAV0752 matching_submissions=4 search_requests=${source.queries.length} catalog_requests=${source.catalogPages.length}',
    );
    expect(source.queries, ['ناروتو']);
    expect(source.catalogPages, [0]);

    source.pending.single.completeError(StateError('fixture offline'));
    await tester.pumpAndSettle();
    await tester.showKeyboard(field);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(source.queries, ['ناروتو', 'ناروتو']);
    source.pending.last.complete(
      const AnimeWitcherCharacterPage(
        items: [AnimeWitcherCharacterHit(id: '1', name: 'ناروتو أوتشيها')],
        page: 0,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('ناروتو أوتشيها'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'favorite Characters keeps its rendered grid on non-session account changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = MemoryStorageService();
      final service = _FavoriteFixture(storage);
      final account = _FavoriteProfile();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            animeWitcherAccountControllerProvider.overrideWith(() => account),
            animeWitcherAccountServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CharactersScreen(favoritesOnly: true, embedded: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final first = find.byKey(const ValueKey('fav-1000'));
      expect(first, findsOneWidget);
      expect(
        find.descendant(of: first, matching: find.text('مفضلة 0')),
        findsWidgets,
      );
      var configs = 0;
      for (var index = 0; index < 6; index++) {
        final prior = tester
            .widgetList<CharacterPosterCard>(find.byType(CharacterPosterCard))
            .toList();
        account.publish(
          AnimeWitcherAccountSnapshot(
            profile: _fakeOwner.copyWith(bio: 'نص $index'),
            lastSyncAt: DateTime.utc(2026, 12, 1, index),
          ),
        );
        await tester.pumpAndSettle();
        final next = tester
            .widgetList<CharacterPosterCard>(find.byType(CharacterPosterCard))
            .toList();
        expect(next.length, prior.length);
        expect(
          next.map((row) => row.key),
          orderedEquals(prior.map((row) => row.key)),
        );
        for (var i = 0; i < next.length; i++) {
          if (!identical(next[i], prior[i])) configs++;
        }
      }
      debugPrint(
        'NAV0738 account_updates=6 favorite_card_replacements=$configs favorite_requests=${service.requests}',
      );
      expect(service.requests, 1);
      service.ownerActive = false;
      account.publish(const AnimeWitcherAccountSnapshot());
      await tester.pumpAndSettle();
      expect(find.byType(CharacterPosterCard), findsNothing);
      expect(find.text('يجب تسجيل الدخول'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(configs, 0);
    },
  );

  testWidgets(
    'the characters page left More; its favourites are in the library',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(_loadWalkthroughFonts);

      await tester.pumpWidget(
        _app(
          home: const MoreScreen(),
          shotKey: const ValueKey('more-characters-shot'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('الشخصيات'), findsNothing);
      expect(find.text('تصفح الشخصيات وابحث عنها وأدر المفضلة'), findsNothing);

      await tester.runAsync(
        () => _writeShot(
          tester,
          'more-characters-shot',
          'more_characters_tile.png',
        ),
      );
    },
  );

  testWidgets('characters page shows an on-page search field', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    await tester.pumpWidget(
      _app(
        home: const CharactersScreen(),
        shotKey: const ValueKey('characters-search-shot'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('الشخصيات'), findsWidgets);
    expect(find.text('من الذي ترغب بالبحث عنه؟'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byIcon(Icons.search_rounded), findsOneWidget);
    expect(find.text('المفضلة'), findsOneWidget);

    await tester.runAsync(
      () => _writeShot(
        tester,
        'characters-search-shot',
        'characters_page_onpage_search.png',
      ),
    );
  });
}
