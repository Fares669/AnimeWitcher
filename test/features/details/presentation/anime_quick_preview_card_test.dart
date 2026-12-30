import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_quick_preview.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/interface_effects_scope.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../support/haptic_probe.dart';
import '../../../support/memory_storage_service.dart';

const _preview = ValueKey('anime-quick-preview');
const _synopsis = ValueKey('quick-preview-synopsis');
const _fakeDetails = ValueKey('fixture-full-details');
const _fakeMangaDetails = ValueKey('fixture-full-manga-details');
const _morph = ValueKey('card-flight-preview-morph');
const _summary = ValueKey('quick-preview-summary');

MultimediaItem _item({
  String? provider = animeWitcherNativeProviderId,
  String url = 'https://animewitcher.com/watch/fixture-show',
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'رحلة النجوم',
  url: url,
  posterUrl: '',
  provider: provider,
  contentType: type,
  catalogType: 'مسلسل',
);

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _PreviewOwner extends AnimeWitcherAccountService {
  _PreviewOwner(StorageService storage, LibraryCategory category)
    : membership = (category: category, favorite: false),
      super(storage: storage, secureStorage: SecureTokenStorage(storage));

  final LibraryMembership membership;

  @override
  bool get isSignedIn => true;

  @override
  String get accountUid => 'anchored-preview-fixture';

  @override
  Object get animeLibrarySessionIdentity => accountUid;

  @override
  LibraryMembership? peekAnimeLibraryMembership(String url) => membership;

  @override
  AnimeLibraryRead startAnimeLibraryRead(String url) => (
    category: Future.value((category: membership.category)),
    membership: Future.value(membership),
  );
}

class _PreviewMangaArtwork extends ArtworkFallbackService {
  _PreviewMangaArtwork() : super(Dio(), MemoryStorageService());

  final pending = Completer<({String? cover, String? banner})>();
  final mangaReads = <int?>[];
  int animeReads = 0;

  @override
  ({String? cover, String? banner})? cachedManga(int? malId, String title) =>
      malId == null ? (cover: null, banner: null) : null;

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) {
    mangaReads.add(malId);
    return pending.future;
  }

  @override
  Future<String?> bannerFor(int malId) async {
    animeReads++;
    return null;
  }
}

Future<void> _mount(
  WidgetTester tester, {
  required MultimediaItem item,
  required VoidCallback onTap,
  VoidCallback? onLongPress,
  bool? selection,
  FocusNode? focusNode,
  FutureOr<MultimediaItem?> Function(MultimediaItem)? seed,
  Size size = const Size(430, 932),
  double textScale = 1,
  NavigationMode? navigationMode,
  bool routeDetails = false,
  bool latestManga = false,
  ArtworkFallbackService? artwork,
  Alignment cardAlignment = Alignment.center,
  FakeViewPadding? safePadding,
  LibraryCategory? initialCategory,
  bool blurEnabled = true,
}) async {
  final storage = MemoryStorageService();
  if (!blurEnabled) await storage.setString('interface_blur', 'off');
  final service = initialCategory == null
      ? AnimeWitcherAccountService(
          storage: storage,
          secureStorage: SecureTokenStorage(storage),
        )
      : _PreviewOwner(storage, initialCategory);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  if (safePadding != null) {
    tester.view.padding = safePadding;
    tester.view.viewPadding = safePadding;
  }
  addTearDown(tester.view.reset);
  final home = Scaffold(
    body: Align(
      alignment: cardAlignment,
      child: SizedBox(
        width: 130,
        height: 250,
        child: latestManga
            ? LatestMangaChapterCard(
                entry: MangaLatestChapter(
                  manga: item,
                  chapter: const MangaChapter(
                    id: 'preview-chapter',
                    mangaId: 'fixture-manga',
                    url: 'https://example.invalid/chapter/preview',
                    name: 'الفصل',
                    number: 12,
                  ),
                ),
                heroTag: 'quick-preview-fixture',
                onTap: onTap,
              )
            : MultimediaCard.fromItem(
                item: item,
                heroTag: 'quick-preview-fixture',
                onTap: onTap,
                onLongPress: onLongPress,
                selection: selection,
                focusNode: focusNode,
              ),
      ),
    ),
  );
  final router = routeDetails
      ? GoRouter(
          routes: [
            GoRoute(path: '/', builder: (_, _) => home),
            GoRoute(
              path: '/manga-details',
              pageBuilder: (_, state) {
                final extra = state.extra! as MangaDetailsRouteExtra;
                final child = Scaffold(
                  key: _fakeMangaDetails,
                  body: Text(extra.item.title),
                );
                return extra.flight == null
                    ? MaterialPage<void>(key: state.pageKey, child: child)
                    : CardFlightPage<void>(
                        key: state.pageKey,
                        flight: extra.flight!,
                        child: child,
                      );
              },
            ),
            GoRoute(
              path: '/details',
              pageBuilder: (_, state) {
                final extra = state.extra! as DetailsRouteExtra;
                final child = Scaffold(
                  key: _fakeDetails,
                  body: Text(extra.item.title),
                );
                return extra.flight == null
                    ? MaterialPage<void>(key: state.pageKey, child: child)
                    : CardFlightPage<void>(
                        key: state.pageKey,
                        flight: extra.flight!,
                        child: child,
                      );
              },
            ),
          ],
        )
      : null;
  if (router != null) addTearDown(router.dispose);
  final theme = AppTheme.createDarkTheme(null);
  Widget builder(BuildContext context, Widget? child) => InterfaceEffectsScope(
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        navigationMode: navigationMode,
      ),
      child: child!,
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
        if (artwork != null)
          artworkFallbackServiceProvider.overrideWithValue(artwork),
        nativeQuickPreviewSeedProvider.overrideWith(
          (ref, requested) => seed?.call(requested),
        ),
      ],
      child: router == null
          ? MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: theme,
              builder: builder,
              home: home,
            )
          : MaterialApp.router(
              routerConfig: router,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: theme,
              builder: builder,
            ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('only native media with canonical document links preview', () {
    expect(canOpenAnimeQuickPreview(_item()), isTrue);
    expect(canOpenAnimeQuickPreview(_item(type: MultimediaContentType.movie)), isTrue);
    expect(canOpenAnimeQuickPreview(_item(type: MultimediaContentType.manga)), isFalse);
    expect(canOpenAnimeQuickPreview(_item(type: MultimediaContentType.other)), isFalse);
    expect(canOpenAnimeQuickPreview(_item(provider: 'other-source')), isFalse);
    expect(canOpenAnimeQuickPreview(_item(provider: 'Local')), isFalse);
    expect(canOpenAnimeQuickPreview(_item(url: 'https://other.test/watch/fixture-show')), isFalse);
    expect(canOpenAnimeQuickPreview(_item(url: 'https://animewitcher.com/watch/a%2Fb')), isFalse);
  });

  test('manga preview rejects chapter paths and ambiguous or foreign IDs', () {
    final manga = _item(
      type: MultimediaContentType.manga,
      url: 'https://animewitcher.com/manga/a%2520b',
    );
    expect(canOpenAnimeQuickPreview(manga), isTrue);
    expect(canOpenAnimeQuickPreview(manga.copyWith(
      syncData: {'mangaId': 'a%20b'},
    )), isTrue);
    for (final url in [
      'https://animewitcher.com/manga/a%2Fb',
      'https://animewitcher.com/manga/a%5Cb',
      'https://animewitcher.com/manga/a%00b',
      'https://animewitcher.com/manga/a/chapter-1',
      'https://other.invalid/manga/a',
    ]) {
      expect(canOpenAnimeQuickPreview(manga.copyWith(url: url)), isFalse);
    }
    expect(canOpenAnimeQuickPreview(manga.copyWith(
      syncData: {'mangaId': 'a b'},
    )), isFalse);
    expect(canOpenAnimeQuickPreview(manga.copyWith(provider: 'Remote')), isFalse);
  });

  testWidgets('latest manga chapter card previews, shrinks, and opens typed manga Details', (tester) async {
    final pending = Completer<MultimediaItem?>();
    final art = _PreviewMangaArtwork();
    final manga = _item(
      type: MultimediaContentType.manga,
      url: 'https://animewitcher.com/manga/fixture-manga',
    ).copyWith(title: 'أوراق النجوم');
    var reads = 0;
    var taps = 0;
    await _mount(
      tester,
      item: manga,
      latestManga: true,
      routeDetails: true,
      artwork: art,
      onTap: () => taps++,
      seed: (_) {
        reads++;
        return pending.future;
      },
    );
    expect(reads, 0);
    expect(art.mangaReads, isEmpty);
    final card = find.byType(LatestMangaChapterCard);
    final blank = find.byKey(const ValueKey('quick-preview-blank-artwork'));
    final crop = find.byKey(const ValueKey('quick-preview-poster-crop'));
    await tester.longPress(card);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(_preview), findsOneWidget);
    expect(blank, findsOneWidget);
    expect(crop, findsNothing);
    expect(reads, 1);
    expect(art.mangaReads, isEmpty);

    pending.complete(manga.copyWith(
      description: 'تتبع القارئة أثر المكتبة القديمة في السماء.',
      tags: ['مغامرة، خيال'],
      syncData: {'malId': '42'},
    ));
    await tester.pumpAndSettle();
    expect(blank, findsOneWidget);
    expect(crop, findsNothing);
    expect(art.mangaReads, [42]);
    expect(tester.widget<FallbackPosterImage>(find.byKey(const ValueKey('quick-preview-manga-banner'))).quietNativeDisk, isTrue);
    expect(art.animeReads, 0);
    expect(tester.widget<Text>(find.byKey(_synopsis)).maxLines, 5);
    expect(find.text('مغامرة  •  خيال'), findsOneWidget);

    art.pending.complete((cover: null, banner: null));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(4, 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    expect(find.byKey(_morph), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(taps, 0);

    await tester.longPress(card);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_synopsis).hitTestable());
    await tester.pumpAndSettle();
    final route = ModalRoute.of(tester.element(find.byKey(_fakeMangaDetails)));
    expect(CardFlight.isFlightRoute(route), isTrue);
    expect(find.byKey(_fakeDetails), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(find.byKey(_preview), findsNothing);
    expect(find.byKey(_fakeMangaDetails), findsNothing);
    expect(taps, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long press opens metadata lazily; dismiss never activates the card', (tester) async {
    var taps = 0;
    var seedReads = 0;
    final first = Completer<MultimediaItem?>();
    final item = _item();
    await _mount(
      tester,
      item: item,
      onTap: () => taps++,
      seed: (_) {
        seedReads++;
        return first.future;
      },
    );
    final card = find.byType(MultimediaCard);
    expect(seedReads, 0);
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(seedReads, 0);

    await tester.longPress(card);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_preview), findsOneWidget);
    expect(seedReads, 1);
    expect(taps, 1);
    // No banner URL has been established yet. Do not mount a crop while the
    // initial native seed read is still pending.
    expect(find.byKey(const ValueKey('quick-preview-blank-artwork')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick-preview-poster-crop')), findsNothing);
    first.complete(item.copyWith(
      description: 'تبدأ المغامرة تحت سماء مليئة بالنجوم بحثًا عن مدينة منسية.',
      year: 2026,
      tags: ['مغامرة', 'خيال'],
      syncData: const {
        'awState': 'مستمر',
        'awScore': '8.75',
        'awType': 'مسلسل',
        'awAge': '+17',
      },
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(_synopsis), findsOneWidget);
    // This fixture has neither banner nor poster, even after resolution.
    expect(
      find.descendant(
        of: find.byKey(_summary),
        matching: find.byKey(const ValueKey('quick-preview-blank-artwork')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(_summary),
        matching: find.byType(FallbackPosterImage),
      ),
      findsNothing,
    );
    final title = tester.widget<Text>(
      find.byKey(const ValueKey('quick-preview-title')),
    );
    expect(title.maxLines, 1);
    expect(title.overflow, TextOverflow.ellipsis);
    expect(title.style?.fontSize, 17);
    final synopsis = tester.widget<Text>(find.byKey(_synopsis));
    expect(synopsis.data, contains('مدينة منسية'));
    expect(synopsis.maxLines, 5);
    expect(synopsis.overflow, TextOverflow.ellipsis);
    expect(synopsis.style?.fontSize, 12);
    final genres = find.byKey(const ValueKey('quick-preview-genres'));
    expect(tester.widget<Text>(genres).data, contains('مغامرة'));
    expect(
      tester.getRect(genres).top,
      greaterThanOrEqualTo(tester.getRect(find.byKey(_synopsis)).bottom),
    );
    for (final hiddenMetadata in ['2026', 'مستمر', '8.75', 'مسلسل', '+17']) {
      expect(
        find.descendant(
          of: find.byKey(_preview),
          matching: find.textContaining(hiddenMetadata),
        ),
        findsNothing,
      );
    }
    expect(find.byKey(const ValueKey('anime-preview-favorite')), findsOneWidget);
    expect(find.byKey(const ValueKey('anime-preview-choose-list')), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('summary story opens full CardFlight directly and Back returns to the shelf', (tester) async {
    var taps = 0;
    await _mount(
      tester,
      item: _item(),
      onTap: () => taps++,
      routeDetails: true,
      seed: (item) => item.copyWith(description: 'قصة اختبار قصيرة لرحلة الفريق.'),
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    final previewRoute =
        ModalRoute.of(tester.element(find.byKey(_preview)));
    expect(CardFlight.isFlightRoute(previewRoute), isTrue);

    await tester.tap(find.byKey(_synopsis).hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final detailRoute = ModalRoute.of(
      tester.element(find.byKey(_fakeDetails)),
    );
    expect(CardFlight.isFlightRoute(detailRoute), isTrue);
    expect(find.byKey(const ValueKey('card-flight-clip')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(_fakeDetails), findsOneWidget);
    expect(find.byKey(_preview, skipOffstage: false), findsNothing);
    expect(taps, 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(MultimediaCard), findsOneWidget);
    expect(find.byKey(_preview), findsNothing);
    expect(find.byKey(_fakeDetails), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('actual preview morph expands from poster and shrinks on backdrop dismiss', (tester) async {
    await _mount(
      tester,
      item: _item(),
      onTap: () {},
      seed: (item) => item.copyWith(description: 'قصة جاهزة على البطاقة.'),
    );
    final card = find.byType(MultimediaCard);
    final source = find.descendant(
      of: card,
      matching: find.byType(CardFlightSource),
    );
    final sourceRect = tester.getRect(source);
    await tester.longPress(card);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    expect(find.byKey(_morph), findsOneWidget);
    final opening = tester.getRect(find.byKey(_morph));
    expect(opening.width, greaterThan(sourceRect.width));
    expect(tester.renderObject<RenderOpacity>(source).opacity, 0);
    final textReveal = find.byWidgetPredicate(
      (widget) => widget is CardFlightPreviewReveal && widget.start == .78,
    );
    final textOpacity = find.descendant(
      of: textReveal,
      matching: find.byType(Opacity),
    ).first;
    expect(tester.widget<Opacity>(textOpacity).opacity, 0);
    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(textOpacity).opacity, 1);
    final target = tester.getRect(find.byKey(_summary));
    expect(opening.width, lessThan(target.width));

    // This point is outside the preview panel and its menu.
    await tester.tapAt(const Offset(4, 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    expect(find.byKey(_morph), findsOneWidget);
    final closing = tester.getRect(find.byKey(_morph));
    expect(closing.width, lessThan(target.width));
    expect(closing.width, greaterThan(sourceRect.width));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(tester.renderObject<RenderOpacity>(source).opacity, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom long press and selection preserve their existing actions', (tester) async {
    final haptics = recordHapticVibrations();
    var toggles = 0;
    var seedReads = 0;
    await _mount(
      tester,
      item: _item(),
      selection: false,
      onTap: () => toggles++,
      onLongPress: () => toggles++,
      seed: (_) {
        seedReads++;
        return null;
      },
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    expect(toggles, 1);
    expect(seedReads, 0);
    expect(find.byKey(_preview), findsNothing);
    expect(haptics, isEmpty);
    await tester.tap(find.byType(MultimediaCard));
    expect(toggles, 2);
  });

  testWidgets('remote short select navigates; held select previews only once', (tester) async {
    final haptics = recordHapticVibrations();
    var taps = 0;
    var seedReads = 0;
    final node = FocusNode();
    addTearDown(node.dispose);
    await _mount(
      tester,
      item: _item(),
      focusNode: node,
      onTap: () => taps++,
      seed: (_) {
        seedReads++;
        return null;
      },
    );
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(taps, 1);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select, platform: 'android');
    expect(taps, 1);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    // Further OS key repeats arrive with the modal already focused.
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsOneWidget);
    expect(seedReads, 1);
    expect(taps, 1);
    expect(haptics, isEmpty);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsNothing);
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone touch long press confirms exactly once; pointer menu does not vibrate', (tester) async {
    final nativeCalls = <String>[];
    final haptics = recordHapticVibrations(nativeCalls: nativeCalls);
    await _mount(tester, item: _item(), onTap: () {});
    final card = find.byType(MultimediaCard);
    final touch = await tester.startGesture(tester.getCenter(card));
    await tester.pump(kLongPressTimeout ~/ 2);
    final beforeAccepted = [
      if (defaultTargetPlatform == TargetPlatform.iOS) 'prepareLongPress',
    ];
    expect(nativeCalls, beforeAccepted);
    expect(haptics, isEmpty);
    expect(find.byKey(_preview), findsNothing);
    await tester.pump(kLongPressTimeout ~/ 2 + const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsOneWidget);
    expect(haptics.length, 1);
    expect(nativeCalls, [...beforeAccepted, nativeLongPressImpact]);
    expect(haptics.single, nativeLongPressImpact);
    // Keeping the initiating finger down cannot replay the confirmation.
    await tester.pump(const Duration(seconds: 1));
    await touch.up();
    await tester.pumpAndSettle();
    expect(haptics.length, 1);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    final mouse = await tester.startGesture(
      tester.getCenter(card),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsOneWidget);
    expect(haptics.length, 1);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('desktop and TV touch previews do not vibrate', (tester) async {
    final haptics = recordHapticVibrations();
    final directional = defaultTargetPlatform == TargetPlatform.android;
    await _mount(
      tester,
      item: _item(),
      onTap: () {},
      navigationMode: directional ? NavigationMode.directional : null,
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    expect(find.byKey(_preview), findsOneWidget);
    expect(haptics, isEmpty);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.android}));

  testWidgets(
    'source height fixes the preview above the midpoint with every option visible',
    (tester) async {
      const viewportSize = Size(390, 844);
      const safeTop = 47.0;
      const safeBottom = 34.0;
      const viewport = ValueKey('quick-preview-viewport');
      const chooseList = ValueKey('anime-preview-choose-list');
      final summary = find.byKey(_summary);
      final panel = find.byType(BlurredMenuPanel);
      final longStory = List.filled(
        12,
        'يحاول الفريق العثور على مدينة منسية في قلب الغابة القديمة تحت ضوء النجوم.',
      ).join(' ');
      final seed = _item().copyWith(
        description: longStory,
        status: ShowStatus.completed,
        tags: [
          'مغامرات ومطاردات في عالم خيالي واسع',
          'أحداث وتحديات ما بين المدن والجبال',
          'صداقة وأسرار تكتشف عند الرحيل',
        ],
      );

      Future<double> openFrom(Alignment source, {required bool blur}) async {
        final response = Completer<MultimediaItem?>();
        await _mount(
          tester,
          item: _item(),
          size: viewportSize,
          safePadding: const FakeViewPadding(top: safeTop, bottom: safeBottom),
          cardAlignment: source,
          initialCategory: LibraryCategory.watching,
          blurEnabled: blur,
          onTap: () {},
          seed: (_) => response.future,
        );
        await tester.longPress(find.byType(MultimediaCard));
        await tester.pump(const Duration(milliseconds: 350));
        final loadingTop = tester.getTopLeft(summary).dy;
        response.complete(seed);
        await tester.pumpAndSettle();
        final top = tester.getTopLeft(summary).dy;
        expect(top, closeTo(loadingTop, .01));
        expect(top, greaterThanOrEqualTo(safeTop));
        expect(top, lessThan(viewportSize.height / 2));
        final scrollView = tester.widget<SingleChildScrollView>(
          find.byKey(viewport),
        );
        expect(scrollView.physics, isA<NeverScrollableScrollPhysics>());

        await tester.tap(find.byKey(chooseList));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(summary).dy, closeTo(top, .01));
        expect(panel, findsOneWidget);
        final chooser = tester.widget<BlurredMenuPanel>(panel);
        expect(chooser.opaqueSurface, !blur);
        expect(
          find.descendant(of: panel, matching: find.byType(BackdropFilter)),
          blur ? findsOneWidget : findsNothing,
        );
        expect(chooser.items, hasLength(6));
        expect(
          tester.getBottomRight(panel).dy,
          lessThanOrEqualTo(viewportSize.height - safeBottom + .01),
        );
        for (final item in chooser.items) {
          expect(
            find.descendant(of: panel, matching: find.text(item.label))
                .hitTestable(),
            findsOneWidget,
          );
        }
        await tester.drag(summary, const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(summary).dy, closeTo(top, .01));
        await tester.drag(panel, const Offset(0, 130));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(summary).dy, closeTo(top, .01));
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
        expect(find.byKey(_preview), findsNothing);
        expect(find.byType(MultimediaCard).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        return top;
      }

      final high = await openFrom(Alignment.topCenter, blur: true);
      final low = await openFrom(Alignment.bottomCenter, blur: false);
      expect(low - high, greaterThan(8));
    },
  );

  testWidgets('narrow landscape and enlarged Arabic keep the actions reachable', (tester) async {
    await _mount(
      tester,
      item: _item(),
      size: const Size(667, 375),
      textScale: 2,
      onTap: () {},
      seed: (item) => item.copyWith(
        description: 'قصة قصيرة عن رحلة الفريق والبحث عن الصداقة والمستقبل.',
      ),
    );
    await tester.longPress(find.byType(MultimediaCard));
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('anime-preview-choose-list'));
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    expect(action.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
