import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/widget_completion.dart';

const _rasterKey = ValueKey<String>('search-typing-test-raster');

const _commit = 'العنوان الأصلي';
const _panelKey = ValueKey<String>('search-results-panel');
const _committedBackKey = ValueKey<String>('search-results-back');

MultimediaItem _work(String id, String title) => MultimediaItem(
  url: 'https://fixtures.invalid/watch/$id',
  title: title,
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: 'fixture.typing',
);

class _Catalogue extends AnimeWitcherProvider {
  final committed = <(String, int)>[];
  final previews = <String>[];
  final page = [
    for (var i = 0; i < 30; i++) _work('committed-$i', 'النتيجة $i'),
  ];
  final preview = _work('preview', 'العنوان المقترح');

  @override
  String get packageName => 'fixture.typing';
  @override
  String get name => 'Search typing catalogue fixture';
  @override
  String get mainUrl => 'https://fixtures.invalid';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<MultimediaItem> getDetails(String url) async =>
      throw StateError('Unexpected route: $url');
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    previews.add(query);
    return [preview];
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    if (query.isEmpty) {
      return const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false);
    }
    committed.add((query, offset));
    return ProviderMediaPage(
      items: query == _commit ? page : const [],
      nextOffset: query == _commit ? page.length : 0,
      hasMore: false,
    );
  }
}

class _Manager extends ExtensionManager {
  _Manager(this.catalogue);
  final _Catalogue catalogue;

  @override
  List<AnimeWitcherProvider> build() => [catalogue];
}

Future<String> _raster(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_rasterKey),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256.convert(bytes.buffer.asUint8List()).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  for (final size in [const Size(412, 760), const Size(1100, 800)]) {
    testWidgets(
      'typing leaves the loaded catalogue alone at ${size.width.toInt()}',
      (tester) async {
        final phone = size.width < 600;
        final oldPlatform = debugDefaultTargetPlatformOverride;
        final oldFallback = artworkFallbackEnabled.value;
        final oldUnreachable = malArtworkUnreachable.value;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        artworkFallbackEnabled.value = false;
        malArtworkUnreachable.value = false;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = oldPlatform;
          artworkFallbackEnabled.value = oldFallback;
          malArtworkUnreachable.value = oldUnreachable;
          tester.view.reset();
        });

        final appearance = ValueNotifier((
          locale: const Locale('ar'),
          brightness: Brightness.light,
        ));
        final provider = _Catalogue();
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            extensionManagerProvider.overrideWith(() => _Manager(provider)),
            activeProviderProvider.overrideWithValue(provider),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
        );
        addTearDown(appearance.dispose);
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ValueListenableBuilder(
              valueListenable: appearance,
              builder: (_, current, child) => MaterialApp(
                locale: current.locale,
                theme: ThemeData(brightness: current.brightness),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: const [Locale('ar'), Locale('ar', 'JO')],
                home: child,
              ),
              child: const RepaintBoundary(
                key: _rasterKey,
                child: SearchScreen(),
              ),
            ),
          ),
        );

        if (!phone) {
          tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester
                .binding
                .platformDispatcher
                .clearAccessibilityFeaturesTestValue,
          );
          await tester.pump();
        }
        final field = find.byType(TextField);
        final section = find.byType(SearchResultSection);
        final viewport = find.byType(CustomScrollView);
        final preview = phone
            ? find.byType(PhoneSuggestionBox)
            : find.byKey(_panelKey);
        final search = find.byType(SearchScreen);
        await tester.enterText(field, '  $_commit  ');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await pumpUntil(tester, () => section.evaluate().isNotEmpty, 'commit');
        await tester.pump(const Duration(milliseconds: 400));
        expect(provider.committed, [(_commit, 0)]);
        expect(provider.previews, isEmpty);
        expect(find.byKey(ValueKey(provider.page.first.url)), findsOneWidget);
        expect(tester.widget<TextField>(field).controller!.text, _commit);
        await tester.tap(field);
        await tester.pump();
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
        expect(
          tester.widget<TextField>(field).textDirection,
          TextDirection.rtl,
        );

        final initialPixels = await _raster(tester);
        final bounds = tester.getRect(viewport);
        final cardBounds = tester.getRect(
          find.byKey(ValueKey(provider.page.first.url)),
        );
        final catalogueCards = find.descendant(
          of: section,
          matching: find.byType(MultimediaCard),
        );
        Set<MultimediaCard> currentCards() =>
            Set.identity()
              ..addAll(tester.widgetList<MultimediaCard>(catalogueCards));
        var previousCards = currentCards();
        final mountedCardCount = previousCards.length;
        expect(mountedCardCount, greaterThan(1));
        var before = tester.widget<SearchResultSection>(section);
        var replacements = 0;
        var cardReplacements = 0;
        var frames = 0;
        final committedItems = before.results;
        void sample() {
          frames++;
          final next = tester.widget<SearchResultSection>(section);
          if (!identical(before, next)) replacements++;
          before = next;
          final cards = currentCards();
          expect(cards.length, mountedCardCount);
          cardReplacements += cards.difference(previousCards).length;
          previousCards = cards;
          expect(next.results, same(committedItems));
          expect(next.results, orderedEquals(provider.page));
          expect(tester.getRect(viewport), bounds);
          expect(
            tester.getRect(find.byKey(ValueKey(provider.page.first.url))),
            cardBounds,
          );
          expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
          expect(container.read(searchQueryProvider), _commit);
        }

        for (final (query, direction, open) in [
          ('a', TextDirection.ltr, false),
          ('ab', TextDirection.ltr, true),
          ('abc', TextDirection.ltr, true),
          ('123', TextDirection.rtl, true),
          ('ع', TextDirection.rtl, false),
          ('عر', TextDirection.rtl, true),
          ('عرب', TextDirection.rtl, true),
          ('عربي', TextDirection.rtl, true),
          ('  ', TextDirection.rtl, false),
          ('', TextDirection.rtl, false),
          ('新', TextDirection.ltr, false),
          ('日本', TextDirection.ltr, true),
        ]) {
          await tester.enterText(field, query);
          await tester.pump();
          expect(tester.widget<TextField>(field).textDirection, direction);
          expect(preview, open ? findsOneWidget : findsNothing);
          if (!phone && open) {
            final tween = find.ancestor(
              of: preview,
              matching: find.byType(TweenAnimationBuilder<double>),
            );
            if (tween.evaluate().isNotEmpty) {
              final animation = tester.widget<TweenAnimationBuilder<double>>(
                tween.first,
              );
              expect(
                animation.duration,
                Duration.zero,
                reason: 'explicit reduced motion makes the panel immediately visible',
              );
            }
          }
          sample();
        }

        // Only the last query reaches the provider, and resolving the preview
        // changes the panel without touching the committed results below it.
        await tester.pump(const Duration(milliseconds: 351));
        await tester.pump(const Duration(milliseconds: 170));
        sample();
        expect(provider.previews, ['日本']);
        expect(preview, findsOneWidget);
        expect(find.text(provider.preview.title), findsOneWidget);
        expect(provider.committed, [(_commit, 0)]);
        print(
          'SEARCH_TYPING_ISOLATION width=${size.width.toInt()} '
          'frames=$frames sectionConfigs=$replacements cardConfigs=$cardReplacements '
          'committed=${provider.committed.length} previews=${provider.previews.length}',
        );

        final previewPixels = await _raster(tester);
        print(
          'SEARCH_TYPING_RASTERS width=${size.width.toInt()} '
          'committed=$initialPixels preview=$previewPixels',
        );
        expect(previewPixels, isNot(initialPixels));

        // A locale change still propagates, while Japanese keeps its LTR script.
        appearance.value = (
          locale: const Locale('ar', 'JO'),
          brightness: Brightness.dark,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          Localizations.localeOf(tester.element(search)).countryCode,
          'JO',
        );
        expect(Directionality.of(tester.element(search)), TextDirection.rtl);
        expect(Theme.of(tester.element(search)).brightness, Brightness.dark);
        expect(
          tester.widget<TextField>(field).textDirection,
          TextDirection.ltr,
        );
        expect(preview, findsOneWidget);

        final scrollable = find
            .descendant(of: viewport, matching: find.byType(Scrollable))
            .first;
        final position = tester.state<ScrollableState>(scrollable).position;
        expect(position.maxScrollExtent, greaterThan(66));
        position.jumpTo(66);
        await tester.pump();
        await tester.enterText(field, 'edited preview');
        await tester.pump();
        expect(preview, findsOneWidget);
        expect(
          tester.state<ScrollableState>(scrollable).position,
          same(position),
        );
        expect(position.pixels, 66);
        expect(provider.committed, [(_commit, 0)]);

        Future<void> goBack() async {
          if (phone) {
            await tester.tap(find.byKey(_committedBackKey));
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pump(const Duration(milliseconds: 200));
        }

        // First Back/Escape dismisses the draft, not the committed results.
        await goBack();
        expect(tester.widget<TextField>(field).controller!.text, _commit);
        expect(container.read(searchQueryProvider), _commit);
        expect(preview, findsNothing);
        expect(
          tester.widget<SearchResultSection>(section).results,
          same(committedItems),
        );
        expect(position.pixels, 66);
        expect(provider.committed, [(_commit, 0)]);

        // A second Back with no draft returns to the Search start page.
        await goBack();
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        expect(container.read(searchQueryProvider), isEmpty);
        expect(preview, findsNothing);
        expect(section, findsNothing);
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, !phone);

        await tester.enterText(field, '  Missing title  ');
        await tester.pump();
        expect(preview, findsOneWidget);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await pumpUntil(
          tester,
          () => find.text('لم يتم العثور على نتائج').evaluate().isNotEmpty,
          'empty committed page',
        );
        expect(provider.committed, [(_commit, 0), ('Missing title', 0)]);
        expect(preview, findsNothing);
        await tester.enterText(field, '');
        await tester.pump();
        expect(find.text('لم يتم العثور على نتائج'), findsNothing);
        expect(container.read(searchQueryProvider), 'Missing title');
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        if (Platform.environment['AW_SEARCH22_STOCK'] == '1') {
          expect(replacements, frames);
          expect(cardReplacements, greaterThan(frames));
        } else {
          expect(replacements, 0);
          expect(cardReplacements, 0);
        }
      },
    );
  }
}
