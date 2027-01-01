import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/characters_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('CHARACTER_PANE_BASELINE');
const _frameKey = ValueKey('character-pane-work-frame');
const _firstAccount = AnimeWitcherProfile(
  documentId: 'first-character-reader',
  uid: 'first-character-owner',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ',
);
const _secondAccount = AnimeWitcherProfile(
  documentId: 'second-character-reader',
  uid: 'second-character-owner',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ آخر',
);

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _firstAccount);

  void publish(AnimeWitcherProfile? profile) =>
      state = AsyncData(AnimeWitcherAccountSnapshot(profile: profile));
}

class _Favorites extends AnimeWitcherAccountService {
  _Favorites(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  String? owner = _firstAccount.uid;
  final requests = <Completer<AnimeWitcherFavoriteCharacterPage>>[];

  @override
  bool get isSignedIn => owner != null;

  @override
  String? get accountUid => owner;

  @override
  Future<AnimeWitcherFavoriteCharacterPage> loadFavoriteCharacters({
    FirestoreDocument? cursor,
    int limit = 30,
  }) {
    final gate = Completer<AnimeWitcherFavoriteCharacterPage>();
    requests.add(gate);
    return gate.future;
  }
}

class _Catalogue extends AnimeWitcherNativeProvider {
  _Catalogue(StorageService storage)
    : super(Dio(), SettingsRepository(storage));

  final pages = <int>[];
  final requests = <Completer<AnimeWitcherCharacterPage>>[];

  @override
  Future<AnimeWitcherCharacterPage> getCharactersPage({
    int page = 0,
    int hitsPerPage = animeWitcherCharacterBrowseHitsPerPage,
  }) {
    pages.add(page);
    final gate = Completer<AnimeWitcherCharacterPage>();
    requests.add(gate);
    return gate.future;
  }
}

AnimeWitcherCharacterPage _catalogPage(int page, {required bool more}) =>
    AnimeWitcherCharacterPage(
      items: [
        for (var i = 0; i < 30; i++)
          AnimeWitcherCharacterHit(
            id: '${page * 30 + i}',
            name: 'شخصية ${page * 30 + i}',
            likes: i + 1,
          ),
      ],
      page: page,
      hasMore: more,
    );

AnimeWitcherFavoriteCharacterPage _favoritePage(String prefix) =>
    AnimeWitcherFavoriteCharacterPage(
      items: [
        for (var i = 0; i < 12; i++)
          AnimeWitcherFavoriteCharacter(
            id: '$prefix-$i',
            malId: '$prefix-$i',
            name: '$prefix $i',
          ),
      ],
      hasMore: false,
    );

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frameKey));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256
          .convert(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

Future<void> _mount(
  WidgetTester t, {
  required _Catalogue catalogue,
  required _Favorites favorites,
  required _Account account,
  required StorageService storage,
  required Widget screen,
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(favorites),
        animeWitcherAccountControllerProvider.overrideWith(() => account),
        activeProviderProvider.overrideWithValue(catalogue),
        extensionManagerProvider.overrideWithValue([catalogue]),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.android),
        home: RepaintBoundary(key: _frameKey, child: screen),
      ),
    ),
  );
  await t.pump();
  expect(find.byType(CharactersScreen), findsOneWidget);
  expect(catalogue.pages, [0]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('hidden character favorites do not rebuild the visible catalog', (
    t,
  ) async {
    final storage = MemoryStorageService();
    final catalogue = _Catalogue(storage);
    final favorites = _Favorites(storage);
    final account = _Account();
    await _mount(
      t,
      catalogue: catalogue,
      favorites: favorites,
      account: account,
      storage: storage,
      screen: const CharactersScreen(),
    );
    expect(favorites.requests, hasLength(1));
    catalogue.requests.single.complete(_catalogPage(0, more: false));
    favorites.requests.single.complete(_favoritePage('مفضلة'));
    await t.pumpAndSettle();
    final route = t.element(find.byType(CharactersScreen));
    final header = t.element(find.byType(AppPageAppBar));
    final field = t.element(find.byType(TextField));
    final grid = find.byType(GridView).hitTestable();
    expect(grid, findsOneWidget);
    final first = find.byKey(const ValueKey('catalog-0'));
    expect(first.hitTestable(), findsOneWidget);
    final focus = t.widget<Focus>(
      find.descendant(
        of: find.descendant(of: first, matching: find.byType(CardsWrapper)),
        matching: find.byType(Focus),
      ).first,
    ).focusNode!;
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    final cards = find
        .byType(CharacterPosterCard)
        .hitTestable()
        .evaluate()
        .toList();
    expect(cards.length, greaterThanOrEqualTo(6));
    final originalOffset = t.widget<GridView>(grid).controller!.offset;
    final frame = await _pixels(t);
    final frames = <String>[frame];
    final container = ProviderScope.containerOf(route, listen: false);
    final revisions = container.read(accountDataRevisionProvider.notifier);
    var routeBuilds = 0;
    var headerBuilds = 0;
    var fieldBuilds = 0;
    var cardBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (identical(element, route)) routeBuilds++;
      if (identical(element, header)) headerBuilds++;
      if (identical(element, field)) fieldBuilds++;
      if (cards.contains(element)) cardBuilds++;
    };
    try {
      for (var i = 0; i < 6; i++) {
        revisions.bump();
        await t.pump(const Duration(milliseconds: 16));
        expect(favorites.requests, hasLength(i + 2));
        expect(favorites.requests.last.isCompleted, isFalse);
        expect(first.hitTestable(), findsOneWidget);
        if (i == 0) frames.add(await _pixels(t));
        favorites.requests.last.complete(_favoritePage('مفضلة'));
        await t.pumpAndSettle();
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    frames.add(await _pixels(t));
    debugPrint(
      'CHARACTER_FAVORITE_PANE_BUILDS route=$routeBuilds header=$headerBuilds '
      'field=$fieldBuilds cards=$cardBuilds mounted=${cards.length}',
    );
    debugPrint('CHARACTER_FAVORITE_PANE_INITIAL=${frames.join(",")}');
    expect(routeBuilds, _stock ? 12 : 0);
    expect(headerBuilds, _stock ? 12 : 0);
    expect(fieldBuilds, _stock ? 12 : 0);
    expect(cardBuilds, _stock ? 12 * cards.length : 0);
    expect(frames, [frame, frame, frame]);
    expect(catalogue.pages, [0]);
    expect(FocusManager.instance.primaryFocus, same(focus));
    expect(t.widget<GridView>(grid).controller!.offset, originalOffset);
    expect(
      find.byType(CharacterPosterCard).hitTestable().evaluate(),
      orderedEquals(cards),
    );

    await t.tap(find.widgetWithText(Tab, 'المفضلة').hitTestable());
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('fav-مفضلة-0')).hitTestable(),
      findsOneWidget,
    );
    frames.add(await _pixels(t));

    // A new owner receives the current private pane, never the old pending
    // response. Both the request and owner checks remain unchanged.
    revisions.bump();
    await t.pump();
    final retired = favorites.requests.last;
    expect(find.text('مفضلة 0'), findsNothing);
    favorites.owner = _secondAccount.uid;
    account.publish(_secondAccount);
    revisions.bump();
    await t.pump();
    expect(favorites.requests.last, isNot(same(retired)));
    retired.complete(_favoritePage('متروكة'));
    await t.pump();
    expect(find.text('متروكة 0'), findsNothing);
    favorites.requests.last.complete(_favoritePage('حالية'));
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('fav-حالية-0')).hitTestable(),
      findsOneWidget,
    );
    expect(find.text('متروكة 0'), findsNothing);
    frames.add(await _pixels(t));

    final beforeSignOut = favorites.requests.length;
    favorites.owner = null;
    account.publish(null);
    revisions.bump();
    await t.pumpAndSettle();
    expect(find.text('يجب تسجيل الدخول'), findsOneWidget);
    expect(find.text('حالية 0'), findsNothing);
    expect(favorites.requests, hasLength(beforeSignOut));
    frames.add(await _pixels(t));
    debugPrint('CHARACTER_FAVORITE_PANE_FRAMES=${frames.join(",")}');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('popular character pagination changes the body not its fitted header', (
    t,
  ) async {
    final storage = MemoryStorageService();
    final catalogue = _Catalogue(storage);
    final favorites = _Favorites(storage);
    final account = _Account();
    await _mount(
      t,
      catalogue: catalogue,
      favorites: favorites,
      account: account,
      storage: storage,
      screen: const CharactersScreen.popular(title: 'الشخصيات الأكثر شهرة'),
    );
    catalogue.requests.single.complete(_catalogPage(0, more: true));
    await t.pumpAndSettle();
    expect(favorites.requests, isEmpty);
    final route = t.element(find.byType(CharactersScreen));
    final header = t.element(find.byType(AppPageAppBar));
    final headerRect = t.getRect(find.byType(AppPageAppBar));
    final controller = t.widget<GridView>(find.byType(GridView)).controller!;
    final frames = <String>[await _pixels(t)];
    var routeBuilds = 0;
    var headerBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (identical(element, route)) routeBuilds++;
      if (identical(element, header)) headerBuilds++;
    };
    try {
      for (var page = 1; page <= 3; page++) {
        controller.jumpTo(controller.position.maxScrollExtent);
        await t.pump(const Duration(milliseconds: 16));
        expect(catalogue.pages, List<int>.generate(page + 1, (i) => i));
        expect(catalogue.requests.last.isCompleted, isFalse);
        expect(
          find.byType(AnimePosterShimmer, skipOffstage: false),
          findsWidgets,
        );
        expect(t.getRect(find.byType(AppPageAppBar)), headerRect);
        catalogue.requests.last.complete(_catalogPage(page, more: page < 3));
        await t.pumpAndSettle();
        expect(t.getRect(find.byType(AppPageAppBar)), headerRect);
        expect(
          t.widget<GridView>(find.byType(GridView)).controller,
          same(controller),
        );
        frames.add(await _pixels(t));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    debugPrint(
      'CHARACTER_POPULAR_PANE_BUILDS route=$routeBuilds header=$headerBuilds',
    );
    debugPrint('CHARACTER_POPULAR_PANE_FRAMES=${frames.join(",")}');
    expect(routeBuilds, _stock ? 6 : 0);
    expect(headerBuilds, _stock ? 6 : 0);
    expect(catalogue.pages, [0, 1, 2, 3]);
    expect(favorites.requests, isEmpty);
    controller.jumpTo(controller.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('catalog-119')).hitTestable(), findsOneWidget);
    controller.jumpTo(0);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('catalog-0')).hitTestable(), findsOneWidget);
    expect(catalogue.pages, [0, 1, 2, 3]);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
