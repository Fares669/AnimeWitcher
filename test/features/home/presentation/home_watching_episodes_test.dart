import 'dart:async';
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
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/catalog_label.dart'
    show MultimediaCardTiming;
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/debug_shots.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';

const _latestTitle = 'حلقات جديدة';
const _otherTitle = 'آخر الأعمال المضافة';
const _watchingLabel = 'أشاهده حاليًا';
const _native = AnimeWitcherAccountService.animeWitcherProvider;
const _frameKey = ValueKey('watching-home-frame');
const _markerKey = ValueKey('watching-poster-indicator');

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
  bool isDubbed = false,
}) => MultimediaItem(
  title: title,
  url: 'https://$domain/watch/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: provider,
  episodeBadge: 'الحلقة $number',
  isDubbed: isDubbed,
);

final _recent = List<MultimediaItem>.unmodifiable([
  _item('new-one', 'نجمة الصباح', 10),
  _item('watch-one', 'رحلة إلى القمر', 11, isDubbed: true),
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
    originalHomeConfigurationProvider.overrideWith(
      (_) async => [
        for (final (order, (title, type, index)) in const [
          (_latestTitle, 'anime_recent', 'recent'),
          (_otherTitle, 'anime', 'series_date_created'),
        ].indexed)
          AnimeWitcherHomeSection(
            title: title,
            type: type,
            indexName: index,
            searchText: '',
            hitsPerPage: 10,
            order: order,
            enabled: true,
            autoScroll: false,
          ),
      ],
    ),
    deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
  ],
);

Widget _app(ProviderContainer container, AppDarkPalette palette) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createPaletteTheme(palette),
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
  await tester.pumpWidget(_app(container, AppTheme.amberPalette));
  await _pump(tester);
  return (container: container, tokens: tokens, account: account);
}

Finder _posterOf(Finder card) => find.descendant(
  of: card,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is ClipRRect &&
        widget.child is Stack &&
        (widget.child! as Stack).children.any((child) => child is Hero),
  ),
);

Future<List<int>> _posterEdgePixels(WidgetTester tester, Finder poster) async {
  const ratio = 2.0;
  const depth = 6; // Pixel samples in the outer 3 logical pixels of the poster.
  final frame = find.byKey(_frameKey);
  final rect = tester
      .getRect(poster)
      .shift(Offset.zero - tester.getTopLeft(frame));
  final left = (rect.left * ratio).round();
  final top = (rect.top * ratio).round();
  final right = (rect.right * ratio).round();
  final bottom = (rect.bottom * ratio).round();
  return (await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(frame);
    final image = await boundary.toImage(pixelRatio: ratio);
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return <int>[
        for (int y = top; y < bottom; y++)
          for (int x = left; x < right; x++)
            if (x < left + depth ||
                x >= right - depth ||
                y < top + depth ||
                y >= bottom - depth)
              rgba.getUint32((y * image.width + x) * 4),
      ];
    } finally {
      image.dispose();
    }
  }))!;
}

DecoratedBox _badgeDecoration(WidgetTester tester, Finder label) =>
    tester.element(label).findAncestorWidgetOfExactType<DecoratedBox>()!;

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first >= second
      ? (first + 0.05) / (second + 0.05)
      : (second + 0.05) / (first + 0.05);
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

  for (final (language, width, scale) in [
    ('ar', 320.0, 2.0),
    ('en', 430.0, 1.0),
  ]) {
    testWidgets(
      'Home Watching presentation preserves the poster in $language at $width',
      (tester) async {
        final rtl = language == 'ar';
        final platform = debugDefaultTargetPlatformOverride;
        final fallback = artworkFallbackEnabled.value;
        final unreachable = malArtworkUnreachable.value;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        artworkFallbackEnabled.value = false;
        malArtworkUnreachable.value = false;
        tester.view.physicalSize = Size(width, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = platform;
          artworkFallbackEnabled.value = fallback;
          malArtworkUnreachable.value = unreachable;
          tester.view.reset();
        });
        final theme = rtl
            ? AppTheme.createAmberTheme()
            : AppTheme.createLightTheme(null);
        final phrase = rtl ? _watchingLabel : 'Currently watching';
        final title = rtl ? 'مدينة الغيوم' : 'City of Clouds';
        final label = rtl ? 'عمل مرتبط بالشخصيات' : 'Related character stories';
        final episode = rtl ? 'الحلقة ١' : 'Episode 1';
        final now = DateTime.utc(2027, 1, 23, 18);
        final item = MultimediaItem(
          title: title,
          url: '/local/watching-appearance',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          relationLabel: label,
          episodeBadge: episode,
          catalogEpisodeNumber: 1,
          publishedAt: now.add(const Duration(hours: 5, minutes: 20)),
        );
        final highlighted = ValueNotifier(false);
        addTearDown(highlighted.dispose);
        var taps = 0;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              locale: Locale(language),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: RepaintBoundary(
                key: _frameKey,
                child: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: rtl ? 95 : 130,
                      height: 236,
                      child: ValueListenableBuilder<bool>(
                        valueListenable: highlighted,
                        builder: (_, watching, _) => MultimediaCard.fromItem(
                          item: item,
                          heroTag: 'local-watching-appearance',
                          onTap: () => taps++,
                          showRelationBadge: true,
                          timing: MultimediaCardTiming.latestEpisode,
                          airingClock: () => now,
                          highlightWatching: watching,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byType(MultimediaCard);
        final poster = _posterOf(card);
        final marker = find.byKey(_markerKey);
        final ordinaryPoster = tester.getRect(poster);
        final ordinaryCorners = tester.widget<ClipRRect>(poster).borderRadius;
        final originalEpisode = tester.getRect(find.text(episode));
        final originalEpisodeText = tester.widget<Text>(find.text(episode));
        final originalEpisodeBadge = _badgeDecoration(
          tester,
          find.text(episode),
        );
        final originalCornerBadge = _badgeDecoration(tester, find.text(label));
        // Preserve the clock caption before/after without requiring English
        // to use a particular translation; the separate clock tests own copy.
        final airing = find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                (widget.data?.contains(RegExp('[5٥]')) ?? false),
          ),
        );
        final originalAiring = tester.getRect(airing);
        final airingLabel = tester.widget<Text>(airing).data;
        final before = await _posterEdgePixels(tester, poster);
        expect(
          Directionality.of(tester.element(card)),
          rtl ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(marker, findsNothing);
        expect(
          tester.getRect(find.byWidget(originalCornerBadge)).left,
          greaterThanOrEqualTo(ordinaryPoster.left + 6),
        );
        await _capture(
          tester,
          'watching-card-$language-${width.toInt()}-plain',
        );

        highlighted.value = true;
        await tester.pumpAndSettle();
        await _capture(tester, 'watching-card-$language-${width.toInt()}');
        final watchedPoster = tester.getRect(poster);
        final after = await _posterEdgePixels(tester, poster);
        final iconBox = tester.getRect(marker);
        final labelBadge = _badgeDecoration(tester, find.text(label));
        final labelBox = tester.getRect(find.byWidget(labelBadge));
        expect(after, hasLength(before.length));
        final changedEdges = before.indexed
            .where((entry) => entry.$2 != after[entry.$1])
            .length;
        final topInset = iconBox.top - watchedPoster.top;
        final rightInset = watchedPoster.right - iconBox.right;
        debugPrint(
          'WATCHING_POSTER $language width=$width scale=$scale '
          'edges=$changedEdges/${before.length} right=$rightInset top=$topInset '
          'labelGap=${iconBox.left - labelBox.right} poster=${watchedPoster.size}',
        );
        expect(watchedPoster, ordinaryPoster);
        expect(tester.widget<ClipRRect>(poster).borderRadius, ordinaryCorners);
        expect(
          changedEdges,
          0,
          reason: 'Watching must not repaint the poster edges',
        );
        expect(rightInset, 6);
        expect(topInset, 6);
        expect(iconBox.left - labelBox.right, greaterThanOrEqualTo(4));
        expect(labelBox.left, greaterThanOrEqualTo(watchedPoster.left + 6));
        expect(labelBadge.decoration, originalCornerBadge.decoration);
        expect(tester.getRect(find.text(episode)), originalEpisode);
        final episodeBadge = _badgeDecoration(tester, find.text(episode));
        expect(episodeBadge.decoration, originalEpisodeBadge.decoration);
        expect(
          iconBox.bottom,
          lessThan(tester.getTopLeft(find.byWidget(episodeBadge)).dy),
        );
        expect(
          tester.widget<Text>(find.text(episode)).style,
          originalEpisodeText.style,
        );
        expect(tester.getRect(airing), originalAiring);
        expect(tester.widget<Text>(airing).data, airingLabel);
        final glyph = find.descendant(
          of: marker,
          matching: find.byIcon(Icons.play_circle_fill_rounded),
        );
        expect(glyph, findsOneWidget);
        final ink = tester.widget<Icon>(glyph).color!;
        final back = tester.widget<DecoratedBox>(
          find.descendant(of: marker, matching: find.byType(DecoratedBox)),
        );
        final backing = (back.decoration as BoxDecoration).color!;
        expect(ink, theme.colorScheme.primary);
        expect(backing, theme.colorScheme.onPrimary);
        final contrast = _contrast(ink, backing);
        expect(contrast, greaterThanOrEqualTo(4.5));
        debugPrint(
          'WATCHING_POSTER $language glyph contrast=${contrast.toStringAsFixed(2)}:1',
        );
        final spoken = find.semantics.byLabel(
          RegExp(
            '${RegExp.escape(title)}.*${RegExp.escape(phrase)}.*${RegExp.escape(label)}',
          ),
        );
        expect(spoken, findsOne);
        expect(
          spoken.evaluate().single.getSemanticsData().hasAction(
            ui.SemanticsAction.tap,
          ),
          isTrue,
        );
        await tester.tapAt(iconBox.center);
        await tester.pump();
        expect(taps, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'Home Watching highlights matching anime in original chronological order',
    (tester) async {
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

      // Keep the provider's original chronological order without boosting
      // watching titles ahead of newer releases.
      expect(_order(tester), orderedEquals(_recent));
      expect(_recent.first.title, 'نجمة الصباح');
      expect(
        tester
            .widget<MediaHorizontalList>(_rail(_latestTitle))
            .highlightWatchingInViewAll,
        isTrue,
      );
      expect(
        tester
            .widget<MediaHorizontalList>(_rail(_otherTitle))
            .highlightWatchingInViewAll,
        isFalse,
      );
      expect(
        tester
            .widget<MediaHorizontalList>(_rail(_latestTitle))
            .highlightedWatching,
        unorderedEquals([_recent[1], _recent[3]]),
      );
      expect(_markers(), findsOneWidget);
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
      final newestRight = tester.getTopRight(episodeCard(_recent[0])).dx;
      final firstWatchRight = tester.getTopRight(episodeCard(_recent[1])).dx;
      expect(newestRight, greaterThan(firstWatchRight));
      expect(firstWatchRight, greaterThan(0));
      debugPrint(
        'HOME_WATCHING RTL right edges=$newestRight,$firstWatchRight '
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

      await tester.pumpWidget(_app(container, AppTheme.sakuraPalette));
      await tester.pump(const Duration(milliseconds: 240));
      await _pump(tester);
      expect(_order(tester), orderedEquals(_recent));
      expect(batches.calls, hasLength(1));
      final glyphs = find.descendant(
        of: _markers(),
        matching: find.byIcon(Icons.play_circle_fill_rounded),
      );
      expect(glyphs, findsOneWidget);
      for (final glyph in tester.widgetList<Icon>(glyphs)) {
        expect(glyph.color, AppTheme.sakuraPalette.accent);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
    expect(_order(tester), orderedEquals(_recent));
    expect(
      tester
          .widget<MediaHorizontalList>(_rail(_latestTitle))
          .highlightedWatching,
      unorderedEquals([_recent[3]]),
    );
    await tester.scrollUntilVisible(
      find.byKey(
        ValueKey((_recent[3].provider, _recent[3].url, _recent[3].contentType)),
      ),
      200,
      scrollable: find.descendant(
        of: _rail(_latestTitle),
        matching: find.byType(Scrollable),
      ),
    );
    await _pump(tester);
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
        expect(_order(tester), orderedEquals(_recent));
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

  testWidgets(
    'View All for New Episodes keeps watching badges visible in original order',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final response = Completer<Map<String, String>>();
      final batches = _AccountBatches()..pending['a'] = response;
      final storage = _HomeStorage();
      final tokens = _MemoryTokens(storage)..seed('a');
      final account = AnimeWitcherAccountService(
        storage: storage,
        secureStorage: tokens,
        firestore: FirestoreRestClient(dio: batches.dio),
      );
      await account.restoreCachedSession();
      final container = _container(_NativeSource(storage), storage, account);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.amberPalette),
            home: ViewAllScreen(
              title: _latestTitle,
              initialMediaList: _recent,
              category: ViewAllCategory.providerContent,
              initialHasMore: false,
              forcePortrait: true,
              highlightWatching: true,
            ),
          ),
        ),
      );
      await _pump(tester);
      expect(find.byKey(_markerKey), findsNothing);

      response.complete({'watch-one': 'watching', 'watch-two': 'watching'});
      await _pump(tester);

      final cards = tester
          .widgetList<MultimediaCard>(find.byType(MultimediaCard))
          .toList();
      expect(
        cards.map((c) => c.title).toList(),
        _recent.take(4).map((item) => item.title).toList(),
      );
      expect(find.byKey(_markerKey), findsNWidgets(2));
      expect(cards[0].highlightWatching, isFalse);
      expect(cards[1].highlightWatching, isTrue);
      expect(cards[2].highlightWatching, isFalse);
      expect(cards[3].highlightWatching, isTrue);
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
