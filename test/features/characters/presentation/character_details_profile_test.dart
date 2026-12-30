import 'dart:async';
import 'dart:ui' as ui;
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/characters/presentation/anime_characters_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_animes_grid.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/character_details_screen.dart';
import 'package:animewitcher/features/characters/presentation/character_profile_panel.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:crypto/crypto.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../../../support/memory_storage_service.dart';

const _characterId = 'luffy-test';
const _name = 'Luffy Monkey D.';
const _malUrl = 'https://myanimelist.net/character/40/Luffy_Monkey_D';
final _bio = List.filled(
  7,
  'He sets out with his crew to explore the sea and find the One Piece.',
).join(' ');
final _arabicBio = List.filled(
  7,
  'ينطلق مع طاقمه لاستكشاف البحار والبحث عن كنز ون بيس.',
).join(' ');

class _CharacterSettings extends MemoryStorageService {
  @override
  String getLanguage() => getString('language') ?? 'ar';

  @override
  Future<void> setLanguage(String value) => setString('language', value);
}

class _Native extends AnimeWitcherNativeProvider {
  _Native(MemoryStorageService storage, this.includeProfile, this.animeRoles)
    : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, _) =>
                  throw StateError('Unexpected HTTP: ${options.uri}'),
            ),
          ),
        SettingsRepository(storage),
      );

  final bool includeProfile;
  final List<String> animeRoles;
  final calls = <String>[];

  @override
  Future<List<Actor>> getAnimeCharactersByRole(String id, String role) async {
    calls.add('cast:$id:$role');
    return [Actor(id: _characterId, name: _name, image: '')];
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
    calls.add('profile:$id');
    return AnimeWitcherCharacterDocument.fromFields(id, {
      'likes': 125,
      'data': {
        'name': _name,
        'url': _malUrl,
        if (includeProfile) ...{
          'about': _bio,
          'name_kanji': 'モンキー・D・ルフィ',
          'nicknames': ['Straw Hat'],
          'favorites': 140000,
          'voices': [
            {
              'person': {'name': 'Mayumi Tanaka'},
              'language': 'Japanese',
            },
          ],
          'manga': [
            {
              'manga': {'title': 'One Piece'},
              'role': 'Main',
            },
          ],
        },
      },
      if (includeProfile) 'about_translated': {'ar': _arabicBio},
    });
  }

  @override
  Future<List<AnimeWitcherCharacterShow>> getCharacterAnimes(
    AnimeWitcherCharacterDocument character,
  ) async {
    calls.add('anime:${character.id}');
    return [
      for (final (index, role) in animeRoles.indexed)
        AnimeWitcherCharacterShow(
          item: MultimediaItem(
            title: index == 0 ? 'One Piece' : 'Original appearance $index',
            url: index == 0
                ? 'https://example.invalid/watch/one-piece'
                : 'https://example.invalid/watch/appearance-$index',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            year: 1999,
          ),
          role: role,
        ),
    ];
  }
}

class _Account extends AnimeWitcherAccountService {
  _Account(MemoryStorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  bool favorite = false;
  int favoriteReads = 0;
  String? favoriteUid;
  int favoriteSession = 0;
  Future<bool> Function()? holdFavoriteRead;
  Future<bool> Function()? holdFavoriteWrite;

  @override
  String? get accountUid => favoriteUid;
  @override
  Object? get animeLibrarySessionIdentity => favoriteUid == null ? null : (favoriteUid, favoriteSession);
  final favoriteWrites = <String>[];
  final openedComments = <AnimeWitcherCommentTarget>[];

  @override
  bool get isSignedIn => true;

  @override
  Future<bool> isFavoriteCharacter(String id) async {
    favoriteReads++;
    final hold = holdFavoriteRead;
    return hold == null ? favorite : await hold();
  }

  @override
  Future<bool> toggleFavoriteCharacter(String id) async {
    favoriteWrites.add(id);
    final hold = holdFavoriteWrite;
    if (hold != null) return hold();
    return favorite = !favorite;
  }

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    openedComments.add(target);
    return const AnimeWitcherCommentPage(
      items: [],
      cursor: null,
      hasMore: false,
    );
  }
}

class _Launcher extends UrlLauncherPlatform {
  final launches = <(String, PreferredLaunchMode)>[];

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launches.add((url, options.mode));
    return true;
  }
}

Future<(_Account, _Launcher)> _openFromCast(
  WidgetTester tester, {
  Size viewport = const Size(390, 844),
  Locale locale = const Locale('ar'),
  bool followSystemLanguage = false,
  double textScale = 1,
  bool includeProfile = true,
  bool light = false,
  bool reduceMotion = false,
  List<String> animeRoles = const ['Main'],
  String? initialFavoriteUid,
  Key? screenBoundary,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final oldLauncher = UrlLauncherPlatform.instance;
  final launcher = _Launcher();
  UrlLauncherPlatform.instance = launcher;
  addTearDown(() => UrlLauncherPlatform.instance = oldLauncher);
  final storage = _CharacterSettings();
  if (followSystemLanguage) {
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }
  await storage.setLanguage(
    followSystemLanguage ? AppLanguage.system.preference : locale.languageCode,
  );
  final native = _Native(storage, includeProfile, animeRoles);
  final account = _Account(storage)..favoriteUid = initialFavoriteUid;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        activeProviderProvider.overrideWithValue(native),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
      ],
      child: Consumer(
        builder: (context, ref, _) => MaterialApp(
          locale: ref.watch(localeProvider).localeOverride,
          localeListResolutionCallback: resolveAppLocale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: light
              ? AppTheme.createLightTheme(null)
              : AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: reduceMotion,
            ),
            child: screenBoundary == null ? child! : RepaintBoundary(key: screenBoundary, child: child!),
          ),
          home: const AnimeCharactersScreen(
            animeId: 'original-series',
            characterType: 'Main',
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(CharacterPosterCard).hitTestable());
  await tester.pumpAndSettle();
  expect(find.byType(CharacterDetailsScreen), findsOneWidget);
  expect(native.calls, [
    'cast:original-series:Main',
    'profile:$_characterId',
    'anime:$_characterId',
  ]);
  return (account, launcher);
}

Future<void> _tapVisible(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  for (final reduceMotion in [false, true]) {
    testWidgets(
      'iOS Character Details preserves scroll on system language change '
      '(reduceMotion: $reduceMotion)',
      (tester) async {
        await _openFromCast(
          tester,
          locale: const Locale('en'),
          followSystemLanguage: true,
          includeProfile: false,
          reduceMotion: reduceMotion,
          animeRoles: List<String>.filled(30, 'Supporting'),
        );
        final page = find.byType(CharacterDetailsScreen);
        final pageElement = tester.element(page);
        final route = ModalRoute.of(pageElement)!;
        expect(CardFlight.isFlightRoute(route), isTrue);
        final source =
            ProviderScope.containerOf(
                  pageElement,
                  listen: false,
                ).read(activeProviderProvider)!
                as _Native;
        final scroll = find
            .descendant(of: page, matching: find.byType(Scrollable))
            .first;
        double offset() =>
            tester.state<ScrollableState>(scroll).position.pixels;

        const leftEdge = Offset(1, 400);
        const rightEdge = Offset(389, 400);
        const inwardFling = Offset(-100, 0);
        await tester.flingFrom(rightEdge, inwardFling, 1800);
        await tester.pumpAndSettle();
        expect(page, findsOneWidget, reason: 'English has no right-edge Back');
        await tester.dragFrom(rightEdge, const Offset(-8, -565));
        await tester.pumpAndSettle();
        final before = offset();
        expect(
          before,
          greaterThan(250),
          reason: 'Scroll works at the English right edge',
        );
        final requests = List<String>.of(source.calls);
        final work = List.generate(
          30,
          (index) => find
              .byKey(ValueKey('character-animes-grid-$index'))
              .hitTestable(),
        ).firstWhere((card) => card.evaluate().isNotEmpty);
        final workTitle = tester.widget<MultimediaCard>(work).title;
        final workCenter = tester.getCenter(work);

        void expectViewport() {
          expect(page, findsOneWidget);
          expect(ModalRoute.of(tester.element(page)), same(route));
          expect(
            offset(),
            closeTo(before, 0.5),
            reason: 'Character reads before: $requests; after: ${source.calls}',
          );
          expect(work, findsOneWidget);
          expect(tester.widget<MultimediaCard>(work).title, workTitle);
          expect(tester.getCenter(work).dx, closeTo(workCenter.dx, 0.5));
          expect(tester.getCenter(work).dy, closeTo(workCenter.dy, 0.5));
          expect(source.calls, requests);
        }

        Future<void> switchLocale(
          Locale locale,
          TextDirection direction,
        ) async {
          tester.platformDispatcher.localesTestValue = [locale];
          await tester.pumpAndSettle();
          expectViewport();
          expect(Directionality.of(tester.element(page)), direction);
        }

        Future<void> cancelNativeBack() async {
          final gesture = await tester.startGesture(leftEdge);
          await gesture.moveBy(
            const Offset(44, 0),
            timeStamp: const Duration(milliseconds: 140),
          );
          await tester.pump(const Duration(milliseconds: 140));
          await gesture.moveBy(
            const Offset(42, 0),
            timeStamp: const Duration(milliseconds: 280),
          );
          await tester.pump(const Duration(milliseconds: 140));
          if (!reduceMotion) {
            expect(route.popGestureInProgress, isTrue);
            expect(route.animation!.value, inExclusiveRange(0.5, 1));
          }
          // Stop moving before cancel: the native recognizer can end an
          // accepted PointerCancel with the last drag velocity.
          await tester.pump(const Duration(milliseconds: 60));
          await gesture.cancel(timeStamp: const Duration(milliseconds: 340));
          await tester.pumpAndSettle();
          expectViewport();
          expect(route.popGestureInProgress, isFalse);
        }

        await switchLocale(const Locale('ar'), TextDirection.rtl);
        await cancelNativeBack();
        final canceledRtlFling = await tester.startGesture(rightEdge);
        for (var index = 1; index <= 5; index++) {
          await canceledRtlFling.moveBy(
            const Offset(-24, 0),
            timeStamp: Duration(milliseconds: index * 10),
          );
        }
        await canceledRtlFling.cancel(
          timeStamp: const Duration(milliseconds: 51),
        );
        await tester.pumpAndSettle();
        expectViewport();
        await switchLocale(const Locale('en'), TextDirection.ltr);
        await cancelNativeBack();
        await tester.flingFrom(rightEdge, inwardFling, 1800);
        await tester.pumpAndSettle();
        expect(
          page,
          findsOneWidget,
          reason: 'Right-edge Back must turn off in English',
        );
        await switchLocale(const Locale('ar'), TextDirection.rtl);

        await tester.flingFrom(rightEdge, inwardFling, 1800);
        await tester.pumpAndSettle();
        expect(page, findsNothing, reason: 'Arabic keeps right-edge Back');
        expect(find.byType(CharacterPosterCard).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'Character Details role badges follow the live app language',
    (tester) async {
      const roles = ['Main', 'Supporting', '', 'ضيف خاص'];
      await _openFromCast(
        tester,
        locale: const Locale('en'),
        animeRoles: roles,
        includeProfile: false,
      );
      final route = find.byType(CharacterDetailsScreen);
      final routeElement = tester.element(route);
      final pageRoute = ModalRoute.of(routeElement)!;
      final container = ProviderScope.containerOf(routeElement, listen: false);
      final source = container.read(activeProviderProvider)! as _Native;
      final requests = List<String>.of(source.calls);
      final grid = find.byType(CharacterAnimesGrid);
      final originalGrid = tester.widget<CharacterAnimesGrid>(grid);

      Finder card(int index) =>
          find.byKey(ValueKey('character-animes-grid-$index'));
      void expectRoles(List<String> labels, TextDirection direction) {
        final currentElement = tester.element(route);
        final currentGrid = tester.widget<CharacterAnimesGrid>(grid);
        expect(ModalRoute.of(currentElement), same(pageRoute));
        expect(currentElement, same(routeElement));
        expect(currentGrid, same(originalGrid));
        expect(source.calls, requests);
        expect(currentGrid.items.map((item) => item.relationLabel), [
          'شخصية رئيسية',
          'شخصية ثانوية',
          'شخصية',
          'ضيف خاص',
        ]);
        expect(Directionality.of(currentElement), direction);
        expect(
          tester.getTopLeft(card(0)).dx,
          greaterThan(tester.getTopLeft(card(1)).dx),
        );
        for (final (index, label) in labels.indexed) {
          expect(
            find.descendant(of: card(index), matching: find.text(label)),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: card(index),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics &&
                    (widget.properties.label?.contains(label) ?? false),
              ),
            ),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
      }

      const english = ['Main', 'Supporting', 'Character', 'ضيف خاص'];
      const arabic = ['شخصية رئيسية', 'شخصية ثانوية', 'شخصية', 'ضيف خاص'];
      expectRoles(english, TextDirection.ltr);
      final language = container.read(localeProvider.notifier);
      await language.select(AppLanguage.arabic);
      await tester.pumpAndSettle();
      expectRoles(arabic, TextDirection.rtl);
      await language.select(AppLanguage.english);
      await tester.pumpAndSettle();
      expectRoles(english, TextDirection.ltr);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'Arabic iOS cast opens content shortcuts, real actions and profile',
    (tester) async {
      final (account, launcher) = await _openFromCast(tester);
      final shortcuts = find.byType(CharacterShortcuts);
      final profile = find.byType(CharacterProfilePanel);
      final likes = find.text('125 أعجب بهذه الشخصية');
      final comments = find.byTooltip('التعليقات');
      final favorite = find.byTooltip('إضافة إلى المفضلة');
      final more = find.byTooltip('المزيد');
      expect(
        tester.getTopLeft(shortcuts).dy,
        greaterThan(tester.getBottomLeft(likes).dy),
      );
      expect(
        tester.getTopLeft(profile).dy,
        greaterThan(tester.getBottomLeft(shortcuts).dy),
      );
      expect(
        tester.widget<AppPageAppBar>(find.byType(AppPageAppBar)).actions,
        isEmpty,
      );
      expect(
        tester.getCenter(comments).dx,
        greaterThan(tester.getCenter(favorite).dx),
      );
      expect(
        tester.getCenter(favorite).dx,
        greaterThan(tester.getCenter(more).dx),
      );

      await _tapVisible(tester, favorite);
      expect(account.favoriteWrites, [_characterId]);
      expect(find.byTooltip('إزالة من المفضلة'), findsOneWidget);
      await _tapVisible(tester, more);
      expect(launcher.launches, [
        (_malUrl, PreferredLaunchMode.externalApplication),
      ]);
      await _tapVisible(tester, comments);
      expect(find.byType(AnimeWitcherCommentsScreen), findsOneWidget);
      expect(
        account.openedComments.single.collectionPath,
        'characters_list/$_characterId/comments',
      );
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.byType(CharacterDetailsScreen), findsOneWidget);
      expect(find.byTooltip('إزالة من المفضلة'), findsOneWidget);

      final biography = find.text(_arabicBio);
      expect(tester.widget<Text>(biography).maxLines, 4);
      Future<double> toggleAt80ms(String label) async {
        final button = find.text(label);
        await Scrollable.ensureVisible(tester.element(button), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final height = tester.getSize(profile).height;
        await tester.pumpAndSettle();
        return height;
      }

      final collapsed = tester.getSize(profile).height;
      final opening = await toggleAt80ms('عرض المزيد');
      expect(tester.widget<Text>(biography).maxLines, isNull);
      final expanded = tester.getSize(profile).height;
      expect(opening, inExclusiveRange(collapsed, expanded));
      final closing = await toggleAt80ms('عرض أقل');
      expect(closing, inExclusiveRange(collapsed, expanded));
      expect(tester.getSize(profile).height, collapsed);
      expect(tester.widget<Text>(biography).maxLines, 4);
      await _tapVisible(tester, find.text('مؤدو الأصوات (1)'));
      expect(find.text('Mayumi Tanaka · Japanese'), findsOneWidget);
      await _tapVisible(tester, find.text('أعمال المانجا (1)'));
      expect(find.text('One Piece · شخصية رئيسية'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'reduced motion reveals and collapses the full biography immediately',
    (tester) async {
      await _openFromCast(tester, reduceMotion: true);
      final panel = find.byType(CharacterProfilePanel);
      final collapsed = tester.getSize(panel).height;
      for (final label in ['عرض المزيد', 'عرض أقل']) {
        final button = find.text(label);
        await Scrollable.ensureVisible(tester.element(button), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pump();
        final height = tester.getSize(panel).height;
        await tester.pumpAndSettle();
        expect(tester.getSize(panel).height, height);
        expect(
          height,
          label == 'عرض المزيد' ? greaterThan(collapsed) : equals(collapsed),
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('wide layout does not reserve space for missing profile fields', (
    tester,
  ) async {
    await _openFromCast(
      tester,
      viewport: const Size(1200, 900),
      includeProfile: false,
    );
    final group = find.byType(CharacterShortcuts);
    expect(group.hitTestable(), findsOneWidget);
    expect(find.byType(CharacterProfilePanel), findsNothing);
    expect(
      tester.getTopLeft(find.text('الأنميات')).dy,
      greaterThan(tester.getBottomLeft(group).dy),
    );
    expect(
      find.byKey(const ValueKey('character-animes-grid-0')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow light English at 200% keeps labelled actions reachable', (
    tester,
  ) async {
    final (account, _) = await _openFromCast(
      tester,
      viewport: const Size(320, 844),
      locale: const Locale('en'),
      textScale: 2,
      light: true,
    );
    final comments = find.byTooltip('Comments');
    final favorite = find.byTooltip('Add to favorites');
    final more = find.byTooltip('More');
    expect(
      tester.getCenter(favorite).dy,
      greaterThan(tester.getCenter(comments).dy),
    );
    expect(
      tester.getCenter(more).dy,
      greaterThan(tester.getCenter(favorite).dy),
    );
    for (final finder in [comments, favorite, more]) {
      expect(tester.getSize(finder).height, greaterThanOrEqualTo(48));
    }
    expect(find.bySemanticsLabel('Add to favorites'), findsOneWidget);
    Focus.of(tester.element(find.text('Favorites'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(account.favoriteWrites, [_characterId]);
    expect(find.bySemanticsLabel('Remove from favorites'), findsOneWidget);
    await _tapVisible(tester, find.text('Show more'));
    expect(tester.widget<Text>(find.text(_bio)).maxLines, isNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets('character favorite changes rebuild only shortcuts', (tester) async {
    const boundary = ValueKey('character-favorite-trace');
    final (account, _) = await _openFromCast(
      tester,
      viewport: const Size(650, 1500),
      initialFavoriteUid: 'fixture-owner-a',
      screenBoundary: boundary,
      animeRoles: const ['Main', 'Supporting'],
    );
    final page = find.byType(CharacterDetailsScreen);
    final profile = find.byType(CharacterProfilePanel);
    final shortcuts = find.byType(CharacterShortcuts);
    final works = find.byType(CharacterAnimesGrid);
    final container = ProviderScope.containerOf(tester.element(page), listen: false);
    final native = container.read(activeProviderProvider)! as _Native;
    final requests = List<String>.of(native.calls);
    final pageElement = tester.element(page);
    final profileElement = tester.element(profile);
    final worksElement = tester.element(works);
    final profileRect = tester.getRect(profile);
    final shortcutsRect = tester.getRect(shortcuts);
    final worksRect = tester.getRect(works);
    final scroll = tester.state<ScrollableState>(find.descendant(
      of: page, matching: find.byType(Scrollable),
    ).first).position;
    final offset = scroll.pixels;
    final semantics = tester.ensureSemantics();
    try {
      Finder favorite(bool value) => find.byTooltip(value ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة');
      final favoriteElement = tester.element(favorite(false));
      final favoriteRect = tester.getRect(favorite(false));
      void expectState(bool selected, bool busy) {
        final bar = tester.widget<CharacterShortcuts>(shortcuts);
        expect(bar.isFavorite, selected);
        expect(bar.onFavorite == null, busy);
        expect(bar.onComments, isNotNull);
        expect(bar.onMore, isNotNull);
        expect(favorite(selected), findsOneWidget);
        if (!busy) expect(favorite(selected).hitTestable(), findsOneWidget);
        expect(favorite(!selected), findsNothing);
        expect(find.bySemanticsLabel(selected ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة'), findsOneWidget);
        expect(tester.element(favorite(selected)), same(favoriteElement));
        expect(tester.getRect(favorite(selected)), favoriteRect);
        expect(tester.element(profile), same(profileElement));
        expect(tester.element(works), same(worksElement));
        expect(tester.getRect(profile), profileRect);
        expect(tester.getRect(shortcuts), shortcutsRect);
        expect(tester.getRect(works), worksRect);
        expect(scroll.pixels, offset);
        expect(Directionality.of(pageElement), TextDirection.rtl);
      }
      Future<String> pixels() async => (await tester.runAsync(() async {
        final canvas = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
        final frame = await canvas.toImage();
        try {
          final data = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          return sha256.convert(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)).toString();
        } finally {
          frame.dispose();
        }
      }))!;
      expectState(false, false);
      final initial = await pixels();
      String? favorited;
      String? busyPixels;
      var pageBuilds = 0;
      var profileBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (identical(element, pageElement)) pageBuilds++;
        if (identical(element, profileElement)) profileBuilds++;
      };
      const baseline = bool.fromEnvironment('CHARACTER_FAVORITE_SHORTCUT_BASELINE');
      const toggles = 6;
      const revisions = 8;
      try {
        for (var i = 0; i < toggles; i++) {
          final next = i.isEven;
          final gate = Completer<bool>();
          account.holdFavoriteWrite = () => gate.future;
          await tester.tap(favorite(!next));
          await tester.pumpAndSettle();
          expectState(next, true);
          expect(account.favoriteWrites, hasLength(i + 1));
          await tester.tap(favorite(next));
          await tester.pumpAndSettle();
          expect(account.favoriteWrites, hasLength(i + 1));
          if (i == 0) busyPixels = await pixels();
          account.favorite = next;
          gate.complete(next);
          await tester.pumpAndSettle();
          expectState(next, false);
          final frame = await pixels();
          if (next) {
            favorited ??= frame;
            expect(frame, favorited);
            expect(frame, isNot(initial));
          } else {
            expect(frame, initial);
          }
        }
        debugPrint('CHARACTER_FAVORITE_LAYOUT toggles=$toggles page_builds=$pageBuilds profile_builds=$profileBuilds');
        expect(pageBuilds, baseline ? toggles * 2 : 0);
        expect(profileBuilds, baseline ? toggles * 2 : 0);
        account.holdFavoriteWrite = null;
        final focus = Focus.of(tester.element(find.text('المفضلة')));
        focus.requestFocus();
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        final focused = await pixels();
        final reads = account.favoriteReads;
        pageBuilds = 0;
        profileBuilds = 0;
        for (var i = 0; i < revisions; i++) {
          container.read(accountDataRevisionProvider.notifier).bump(progressOnly: true);
          await tester.pumpAndSettle();
          expectState(false, false);
          expect(focus.hasPrimaryFocus, isTrue);
          expect(await pixels(), focused);
        }
        debugPrint('CHARACTER_FAVORITE_REVISION reads=$revisions page_builds=$pageBuilds profile_builds=$profileBuilds');
        expect(account.favoriteReads, reads + revisions);
        expect(pageBuilds, baseline ? revisions : 0);
        expect(profileBuilds, baseline ? revisions : 0);
        debugPrint('CHARACTER_FAVORITE_PIXELS initial=$initial favorited=$favorited busy=$busyPixels focused=$focused');
        pageBuilds = 0;
        profileBuilds = 0;
        account.favorite = true;
        container.read(accountDataRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        expectState(true, false);
        expect(focus.hasPrimaryFocus, isTrue);
        expect(pageBuilds, baseline ? 1 : 0);
        expect(profileBuilds, baseline ? 1 : 0);
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(account.favoriteWrites, List.filled(toggles, _characterId));
      expect(native.calls, requests);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('character favorite shortcut retires former session results', (tester) async {
    final (account, _) = await _openFromCast(
      tester,
      viewport: const Size(650, 1300),
      initialFavoriteUid: 'fixture-owner-a',
    );
    final page = find.byType(CharacterDetailsScreen);
    final shortcuts = find.byType(CharacterShortcuts);
    final container = ProviderScope.containerOf(tester.element(page), listen: false);
    final revision = container.read(accountDataRevisionProvider.notifier);
    final toasts = container.read(notificationServiceProvider);
    Finder favorite(bool selected) => find.byTooltip(selected ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة');
    void expectFavorite(bool selected, bool busy) {
      final bar = tester.widget<CharacterShortcuts>(shortcuts);
      expect(bar.isFavorite, selected);
      expect(bar.onFavorite == null, busy);
      expect(favorite(selected), findsOneWidget);
    }
    expectFavorite(false, false);
    final oldRead = Completer<bool>();
    account.holdFavoriteRead = () => oldRead.future;
    final reads = account.favoriteReads;
    revision.bump();
    await tester.pump();
    expect(account.favoriteReads, reads + 1);
    final oldWrite = Completer<bool>();
    account.holdFavoriteWrite = () => oldWrite.future;
    await tester.tap(favorite(false));
    await tester.pumpAndSettle();
    expectFavorite(true, true);
    final newRead = Completer<bool>();
    account.favoriteUid = 'fixture-owner-b';
    account.favoriteSession++;
    account.favorite = false;
    account.holdFavoriteRead = () => newRead.future;
    revision.bump();
    await tester.pumpAndSettle();
    expect(account.favoriteReads, reads + 2);
    expectFavorite(false, false);
    account.favorite = true;
    newRead.complete(true);
    await tester.pumpAndSettle();
    expectFavorite(true, false);
    oldRead.complete(false);
    oldWrite.complete(false);
    await tester.pumpAndSettle();
    expectFavorite(true, false);
    expect(account.favoriteWrites, [_characterId]);
    account.holdFavoriteRead = null;
    final failedWrite = Completer<bool>();
    account.holdFavoriteWrite = () => failedWrite.future;
    await tester.tap(favorite(true));
    await tester.pumpAndSettle();
    expectFavorite(false, true);
    failedWrite.completeError(StateError('fixture write failed'));
    await tester.pumpAndSettle();
    expectFavorite(true, false);
    expect(toasts.toasts.last.type, ToastType.error);
    expect(toasts.toasts.last.message, 'تعذر تحديث المفضلة');
    await tester.pump(NotificationService.errorDuration);
    final retiredSessionRead = Completer<bool>();
    account.holdFavoriteRead = () => retiredSessionRead.future;
    revision.bump();
    await tester.pumpAndSettle();
    account.favoriteSession++;
    account.favorite = false;
    account.holdFavoriteRead = null;
    revision.bump();
    await tester.pumpAndSettle();
    expectFavorite(false, false);
    retiredSessionRead.complete(true);
    await tester.pumpAndSettle();
    expectFavorite(false, false);
    final disposedWrite = Completer<bool>();
    account.holdFavoriteWrite = () => disposedWrite.future;
    await tester.tap(favorite(false));
    await tester.pumpAndSettle();
    expectFavorite(true, true);
    expect(account.favoriteWrites, List.filled(3, _characterId));
    await tester.pumpWidget(const SizedBox.shrink());
    disposedWrite.completeError(StateError('late after disposal'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
