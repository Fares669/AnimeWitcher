import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_library_actions.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _boundary = ValueKey('anime-membership-design-fixture');
const _watching = (category: LibraryCategory.watching, favorite: true);

final class _Storage extends MemoryStorageService {
  @override
  String? getString(String key) => settings[key] as String?;

  @override
  int getPosition(String url) => 0;
}

final class _Account extends AnimeWitcherAccountService {
  _Account(_Storage storage, this.initial)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  final LibraryMembership? initial;
  final category = Completer<AnimeLibraryCategoryAnswer?>();
  final membership = Completer<LibraryMembership?>();
  int targetedReads = 0;

  @override
  bool get isSignedIn => true;
  @override
  String get accountUid => 'fixture-owner';
  @override
  LibraryMembership? peekAnimeLibraryMembership(String url) => initial;
  @override
  AnimeLibraryRead startAnimeLibraryRead(String url) {
    targetedReads++;
    return (category: category.future, membership: membership.future);
  }

  @override
  Future<int?> loadAnimeUserRating(String animeId) async => null;
}

final class _Details extends DetailsController {
  _Details(this.item, {this.trailers = const <Trailer>[]});
  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    item: item,
    details: AsyncData(item),
    episodes: const AsyncData(<Episode>[]),
    cast: const AsyncData(<Actor>[]),
    trailers: AsyncData(trailers),
    related: const AsyncData(<MultimediaItem>[]),
    recommendations: const AsyncData(<MultimediaItem>[]),
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  final List<Trailer> trailers;

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}
}

Future<_Account> _openDetails(
  WidgetTester tester, {
  double width = 428,
  double scale = 1,
  bool english = false,
  bool light = false,
  ThemeData? theme,
  LibraryMembership? initial = _watching,
  List<Trailer> trailers = const <Trailer>[],
}) async {
  tester.view
    ..physicalSize = Size(width, 830)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  const secureStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(secureStorage, (_) async => null);
  addTearDown(() => messenger.setMockMethodCallHandler(secureStorage, null));
  final storage = _Storage();
  final account = _Account(storage, initial);
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, error: 'Offline fixture'),
        ),
      ),
    );
  addTearDown(() => dio.close(force: true));
  final anime = MultimediaItem(
    title: english ? 'A Quiet Sky' : 'سماء هادئة',
    url: 'https://animewitcher.com/watch/fixture-membership',
    posterUrl: '',
    duration: 24,
    contentType: MultimediaContentType.anime,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        dioClientProvider.overrideWithValue(dio),
        libraryProvider.overrideWith(() {
          throw StateError('Details must not initialize the shelf');
        }),
        detailsControllerProvider(anime.url)
            .overrideWith(() => _Details(anime, trailers: trailers)),
      ],
      child: RepaintBoundary(
        key: _boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: Locale(english ? 'en' : 'ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme:
              theme ??
              (light
                  ? AppTheme.createLightTheme(null)
                  : AppTheme.createDarkTheme(null)),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                key: const ValueKey('open-test-details'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DetailsScreen(item: anime),
                  ),
                ),
                child: const Text('Open test details'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-test-details')));
  await tester.pumpAndSettle();
  expect(account.targetedReads, 1);
  expect(
    find.byKey(const ValueKey<String>('details-hero-portrait-banner')),
    findsOneWidget,
    reason: 'MediaQuery must enter the actual compact portrait layout',
  );
  expect(tester.takeException(), isNull);
  return account;
}

Finder _pillLabel(String label) => find.descendant(
  of: find.byType(DetailsHeroPill),
  matching: find.text(label),
);

void _expectFullLabel(WidgetTester tester, String label) {
  final finder = _pillLabel(label);
  expect(finder, findsOneWidget);
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final box = tester.getSize(finder);
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    textAlign: paragraph.textAlign,
  )..layout(maxWidth: box.width);
  final naturalHeight = painter.height;
  final naturalWidth = painter.maxIntrinsicWidth;
  painter.dispose();
  debugPrint(
    'MEMBERSHIP_DESIGN label=$label layout=$box naturalWidth=$naturalWidth naturalHeight=$naturalHeight truncated=${paragraph.didExceedMaxLines}',
  );
  expect(
    paragraph.didExceedMaxLines,
    isFalse,
    reason: 'Status must not ellipsize',
  );
  expect(
    box.height + 0.1,
    greaterThanOrEqualTo(naturalHeight),
    reason: 'Multiline status must fit vertically',
  );
  expect(paragraph.text.style?.fontFamily, AppTheme.appFontFamily);
  expect(find.bySemanticsLabel(RegExp(RegExp.escape(label))), findsWidgets);
}

double _contrast(Color foreground, Color background) {
  final values = [foreground.computeLuminance(), background.computeLuminance()];
  return (math.max(values[0], values[1]) + .05) /
      (math.min(values[0], values[1]) + .05);
}

Future<void> _capture(WidgetTester tester, String state) async {
  final kind = Platform.environment['MEMBERSHIP_DESIGN_KIND'] ?? 'candidate';
  await captureArabicSurface(tester, _boundary, 'memberships-$kind-$state');
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'known Arabic status is fully shown with the normal compact row',
    (tester) async {
      final account = await _openDetails(tester);
      await _capture(tester, 'ar-dark-428');
      _expectFullLabel(tester, 'أشاهده حاليًا');
      final pill = find.byType(DetailsHeroLibraryMenu);
      final heart = find.byType(DetailsHeroFavoriteButton);
      expect(tester.getCenter(pill).dy, tester.getCenter(heart).dy);
      expect(
        tester.getCenter(pill).dx,
        greaterThan(tester.getCenter(heart).dx),
      );
      expect(tester.getSize(pill).shortestSide, greaterThanOrEqualTo(44));
      expect(tester.getSize(heart).shortestSide, greaterThanOrEqualTo(44));
      expect(account.membership.isCompleted, isFalse);
    },
  );

  testWidgets(
    'a 320pt phone keeps the enlarged Arabic status and action targets',
    (tester) async {
      final onError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().startsWith('A RenderFlex overflowed')) {
          debugPrint(details.toString());
        }
        onError?.call(details);
      };
      try {
        await _openDetails(tester, width: 320, scale: 2);
      } finally {
        FlutterError.onError = onError;
      }
      await _capture(tester, 'ar-dark-320-200pct');
      _expectFullLabel(tester, 'أشاهده حاليًا');
      final pill = find.byType(DetailsHeroLibraryMenu);
      final heart = find.byType(DetailsHeroFavoriteButton);
      expect(tester.getSize(pill).shortestSide, greaterThanOrEqualTo(44));
      expect(tester.getSize(heart).shortestSide, greaterThanOrEqualTo(44));
      expect(heart.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'English uses the translated membership state and keeps physical-left Back',
    (tester) async {
      await _openDetails(tester, width: 500, english: true, light: true);
      await _capture(tester, 'en-light-500');
      final back = find.byType(AppBackButton);
      final glyph = find.descendant(
        of: back,
        matching: find.byIcon(Icons.arrow_back_ios_new_rounded),
      );
      expect(glyph, findsOneWidget);
      expect(Directionality.of(tester.element(glyph)), TextDirection.ltr);
      expect(tester.getTopLeft(back).dx, lessThan(24));
      expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byType(DetailsHeroPill))),
        TextDirection.ltr,
      );
      _expectFullLabel(tester, 'Watching');
      await tester.tap(find.byType(DetailsHeroLibraryMenu));
      await tester.pumpAndSettle();
      expect(find.text('Remove from list'), findsOneWidget);
      expect(find.text('إزالة من القائمة'), findsNothing);
      final menuContext = tester.element(find.text('Remove from list'));
      Navigator.of(menuContext).pop();
      await tester.pumpAndSettle();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('open-test-details')), findsOneWidget);
    },
  );

  testWidgets(
    'Arabic Back remains physical left with a localized accessibility label',
    (tester) async {
      await _openDetails(tester);
      final back = find.byType(AppBackButton);
      final glyph = find.descendant(
        of: back,
        matching: find.byIcon(Icons.arrow_back_ios_new_rounded),
      );
      expect(glyph, findsOneWidget);
      expect(Directionality.of(tester.element(glyph)), TextDirection.ltr);
      expect(tester.getTopLeft(back).dx, lessThan(24));
      final label = MaterialLocalizations.of(tester.element(back))
          .backButtonTooltip;
      expect(label, isNot('Back'));
      expect(find.byTooltip(label).hitTestable(), findsOneWidget);
      final button = find.descendant(
        of: back,
        matching: find.byType(IconButton),
      );
      final data = tester.getSemantics(button).getSemanticsData();
      // Flutter exposes IconButton's localized name as a native tooltip field.
      expect(data.tooltip, label);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('open-test-details')), findsOneWidget);
    },
  );

  testWidgets(
    'selected membership text has readable contrast on the light hero surface',
    (tester) async {
      await _openDetails(tester, width: 550, light: true);
      final text = _pillLabel('أشاهده حاليًا');
      final paragraph = tester.renderObject<RenderParagraph>(text);
      final theme = Theme.of(tester.element(text));
      final background = Color.alphaBlend(
        Colors.white54,
        theme.scaffoldBackgroundColor,
      );
      final contrast = _contrast(paragraph.text.style!.color!, background);
      debugPrint('MEMBERSHIP_DESIGN light selected contrast=$contrast');
      expect(contrast, greaterThanOrEqualTo(4.5));
    },
  );

  testWidgets('a readable dark theme accent stays unchanged', (tester) async {
    final theme = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
    await _openDetails(tester, width: 550, theme: theme);
    final text = _pillLabel('أشاهده حاليًا');
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final foreground = paragraph.text.style!.color!;
    final background = Color.alphaBlend(
      Colors.black45,
      theme.scaffoldBackgroundColor,
    );
    expect(foreground, theme.colorScheme.primary);
    expect(_contrast(foreground, background), greaterThanOrEqualTo(4.5));
  });

  testWidgets('a low contrast custom accent uses the neutral dark theme ink', (
    tester,
  ) async {
    final dark = AppTheme.createDarkTheme(null);
    final theme = dark.copyWith(
      colorScheme: dark.colorScheme.copyWith(primary: const Color(0xFF40373B)),
    );
    await _openDetails(tester, width: 550, theme: theme);
    final text = _pillLabel('أشاهده حاليًا');
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final foreground = paragraph.text.style!.color!;
    final background = Color.alphaBlend(
      Colors.black45,
      theme.scaffoldBackgroundColor,
    );
    expect(foreground, theme.colorScheme.onSurface);
    expect(_contrast(foreground, background), greaterThanOrEqualTo(4.5));
  });

  testWidgets(
    'cold status, partial reply and error keep buttons stable and anchored',
    (tester) async {
      final account = await _openDetails(tester, width: 375, initial: null);
      final comments = find.byTooltip('التعليقات');
      final start = tester.getCenter(comments);
      await _capture(tester, 'ar-dark-375-checking');
      _expectFullLabel(tester, 'أضف لقائمة');
      expect(find.byType(DetailsHeroLibraryMenu), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DetailsHeroLibraryMenu),
          matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);
      account.category.complete((category: LibraryCategory.watching));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final partial = tester.getCenter(comments);
      debugPrint(
        'MEMBERSHIP_DESIGN comments start=$start afterCategory=$partial',
      );
      expect(partial, start);
      expect(find.byType(DetailsHeroLibraryMenu), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DetailsHeroLibraryMenu),
          matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsNothing);
      _expectFullLabel(tester, 'أشاهده حاليًا');
      account.membership.completeError(StateError('offline favorite fixture'));
      await tester.pumpAndSettle();
      expect(tester.getCenter(comments), start);
      expect(
        find.byType(DetailsHeroFavoriteButton).hitTestable(),
        findsOneWidget,
      );
      expect(account.targetedReads, 1);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'ar-dark-375-retry');
    },
  );

  testWidgets(
    '390pt phone keeps hero actions on one row and places bare report icon at top-right',
    (tester) async {
      await _openDetails(
        tester,
        width: 390,
        trailers: [
          Trailer(url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
        ],
      );
      _expectFullLabel(tester, 'أشاهده حاليًا');
      final pill = find.byType(DetailsHeroLibraryMenu);
      final heart = find.byType(DetailsHeroFavoriteButton);
      final comments = find.byTooltip('التعليقات');
      final trailer = find.byTooltip('العرض الدعائي');
      final report = find.byTooltip('الإبلاغ عن مشكلة');
      final back = find.byType(AppBackButton);
      final rowY = tester.getCenter(pill).dy;
      expect(tester.getCenter(heart).dy, closeTo(rowY, 0.5));
      expect(tester.getCenter(comments).dy, closeTo(rowY, 0.5));
      expect(tester.getCenter(trailer).dy, closeTo(rowY, 0.5));
      // Report sits in the physical top-right corner at the same vertical level
      // as Back, with no glass circle, and is directly tappable.
      expect(tester.getCenter(report).dy, closeTo(tester.getCenter(back).dy, 2));
      expect(tester.getCenter(report).dx, greaterThan(340));
      expect(report.hitTestable(), findsOneWidget);
      expect(
        find.ancestor(of: report, matching: find.byType(DetailsHeroIconButton)),
        findsNothing,
      );
      expect(tester.getSize(pill).width, lessThanOrEqualTo(180));
      expect(tester.takeException(), isNull);
    },
  );
}
