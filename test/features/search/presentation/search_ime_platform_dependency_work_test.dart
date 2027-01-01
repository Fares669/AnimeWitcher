import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';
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

const _frame = ValueKey('search-ime-platform-dependency-frame');
const _commit = 'العنوان الأصلي';
const _draft = 'عنوان جديد';
const _simulatedAndroid = bool.fromEnvironment('C49_SIMULATED_ANDROID_HOST');

MultimediaItem _item(String id, String title) => MultimediaItem(
  title: title,
  url: 'https://fixtures.invalid/watch/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: 'fixture.ime-layout',
);

class _Catalogue extends AnimeWitcherProvider {
  final committed = <(String, int)>[];
  final previews = <String>[];
  final page = List<MultimediaItem>.unmodifiable([
    for (var i = 0; i < 30; i++) _item('ime-$i', 'النتيجة $i'),
  ]);
  final preview = _item('preview', 'اقتراح محلي');

  @override
  String get packageName => 'fixture.ime-layout';
  @override
  String get name => 'Offline IME layout fixture';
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

List<double> _rect(Rect rect) => [
  rect.left,
  rect.top,
  rect.width,
  rect.height,
];

Future<String> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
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

  testWidgets('portrait Search receives keyboard geometry without reconfiguring TV layout', (
    tester,
  ) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldFallback = artworkFallbackEnabled.value;
    final oldUnreachable = malArtworkUnreachable.value;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    malArtworkUnreachable.value = false;
    const size = Size(412, 844);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(() {
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      tester.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
      artworkFallbackEnabled.value = oldFallback;
      malArtworkUnreachable.value = oldUnreachable;
    });

    final source = _Catalogue();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(() => _Manager(source)),
        activeProviderProvider.overrideWithValue(source),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null),
          home: const RepaintBoundary(
            key: _frame,
            child: SearchScreen(),
          ),
        ),
      ),
    );

    final route = find.byType(SearchScreen);
    final field = find.byType(TextField);
    final section = find.byType(SearchResultSection);
    final viewport = find.byType(CustomScrollView);
    final preview = find.byType(PhoneSuggestionBox);
    await tester.enterText(field, _commit);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(tester, () => section.evaluate().isNotEmpty, 'committed search');
    await tester.pump(const Duration(milliseconds: 400));
    expect(source.committed, [(_commit, 0)]);
    expect(source.previews, isEmpty);
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, _draft);
    await tester.pump(const Duration(milliseconds: 351));
    await pumpUntil(
      tester,
      () => find.text(source.preview.title).evaluate().isNotEmpty,
      'ready instant suggestion',
    );
    await tester.pump(const Duration(milliseconds: 170));

    final state = tester.state(route);
    final editor = tester.widget<TextField>(field).controller!;
    final focus = tester.widget<TextField>(field).focusNode!;
    final editing = editor.value;
    final results = tester.widget<SearchResultSection>(section).results;
    final filter = container.read(searchProviderFiltersProvider);
    final firstCard = find.byKey(ValueKey(source.page.first.url));
    expect(preview, findsOneWidget);
    expect(firstCard, findsOneWidget);
    expect(focus.hasFocus, isTrue);
    expect(editor.text, _draft);
    expect(tester.widget<TextField>(field).textDirection, TextDirection.rtl);
    expect(source.previews, [_draft]);
    expect(results, orderedEquals(source.page));
    expect(container.read(searchQueryProvider), _commit);

    final geometry = <Map<String, Object?>>[];
    Future<void> sample(double bottom, {required bool raster}) async {
      expect(tester.state(route), same(state));
      final currentField = tester.widget<TextField>(field);
      expect(currentField.focusNode, same(focus));
      expect(currentField.controller, same(editor));
      expect(focus.hasFocus, isTrue);
      expect(editor.value, editing);
      expect(currentField.textDirection, TextDirection.rtl);
      expect(tester.widget<SearchResultSection>(section).results, same(results));
      expect(container.read(searchQueryProvider), _commit);
      expect(container.read(searchProviderFiltersProvider), filter);
      expect(source.committed, [(_commit, 0)]);
      expect(source.previews, [_draft]);
      expect(preview, findsOneWidget);
      final media = tester
          .element(route)
          .getInheritedWidgetOfExactType<MediaQuery>()!
          .data;
      expect(media.size, size);
      expect(media.padding.top, 24);
      expect(media.viewInsets.bottom, bottom);
      final panelBounds = tester.getRect(preview);
      final viewportBounds = tester.getRect(viewport);
      expect(panelBounds.bottom, lessThanOrEqualTo(size.height - bottom + 1));
      geometry.add({
        'keyboard': bottom,
        'field': _rect(tester.getRect(field)),
        'panel': _rect(panelBounds),
        'viewport': _rect(viewportBounds),
        'first': _rect(tester.getRect(firstCard)),
        'draft': editor.text,
        'selection': [editor.selection.start, editor.selection.end],
        'resultCount': results.length,
        'focus': focus.hasFocus,
        'committed': [for (final (query, offset) in source.committed) [query, offset]],
        'previews': source.previews.toList(),
        if (raster) 'frame': await _pixels(tester),
      });
    }

    await sample(0, raster: true);
    final originalBuildHook = debugOnRebuildDirtyWidget;
    var roots = 0;
    var sections = 0;
    var cards = 0;
    var suggestions = 0;
    debugOnRebuildDirtyWidget = (element, built) {
      originalBuildHook?.call(element, built);
      final widget = element.widget;
      if (widget is SearchScreen) roots++;
      if (widget is SearchResultSection) sections++;
      if (widget is MultimediaCard) cards++;
      if (widget is PhoneSuggestionBox) suggestions++;
    };
    final insets = <double>[
      for (var index = 1; index <= 15; index++) index * 20.0,
      for (var index = 14; index >= 0; index--) index * 20.0,
    ];
    try {
      for (var index = 0; index < insets.length; index++) {
        final bottom = insets[index];
        tester.view.viewInsets = FakeViewPadding(bottom: bottom);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump();
        await sample(bottom, raster: index % 5 == 4 || index == 29);
      }
    } finally {
      debugOnRebuildDirtyWidget = originalBuildHook;
    }
    expect(
      geometry[15]['viewport'],
      isNot(geometry.first['viewport']),
      reason: 'the real Search body must resize with the keyboard',
    );
    expect(geometry.last['viewport'], geometry.first['viewport']);
    expect(insets, hasLength(30));
    debugPrintSynchronously(
      'C49_IME_WORK ${insets.length} $roots $sections $cards $suggestions',
    );
    debugPrintSynchronously('C49_IME_TRACE ${jsonEncode(geometry)}');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV fallback follows local size, padding and directional mode', (
    tester,
  ) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldCapabilities = PlatformCapabilities.debugOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    PlatformCapabilities.debugOverride = const PlatformCapabilities.forEnvironment(
      isWeb: false,
      operatingSystem: 'android',
    );
    addTearDown(() {
      debugDefaultTargetPlatformOverride = oldPlatform;
      PlatformCapabilities.debugOverride = oldCapabilities;
    });

    final android = Platform.isAndroid || _simulatedAndroid;
    final media = ValueNotifier(
      const MediaQueryData(
        size: Size(412, 844),
        padding: EdgeInsets.only(top: 24),
      ),
    );
    addTearDown(media.dispose);
    final read = <bool>[];
    final trace = <bool>[];
    final fixedLeaf = Builder(
      builder: (context) {
        read.add(context.isTv);
        return const SizedBox.shrink();
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<MediaQueryData>(
          valueListenable: media,
          child: fixedLeaf,
          builder: (_, data, child) => MediaQuery(data: data, child: child!),
        ),
      ),
    );
    expect(read.last, isFalse);
    trace.add(read.last);

    Future<void> update(MediaQueryData next, bool expected) async {
      media.value = next;
      await tester.pump();
      expect(read.last, expected);
      trace.add(read.last);
    }

    await update(
      media.value.copyWith(viewInsets: const EdgeInsets.only(bottom: 280)),
      false,
    );
    await update(media.value.copyWith(size: const Size(844, 412)), false);
    await update(media.value.copyWith(padding: EdgeInsets.zero), android);
    await update(
      media.value.copyWith(viewInsets: const EdgeInsets.only(bottom: 20)),
      android,
    );
    await update(
      media.value.copyWith(padding: const EdgeInsets.only(top: 24)),
      false,
    );
    await update(
      media.value.copyWith(navigationMode: NavigationMode.directional),
      true,
    );
    await update(
      media.value.copyWith(navigationMode: NavigationMode.traditional),
      false,
    );
    await update(
      media.value.copyWith(size: const Size(412, 844), padding: EdgeInsets.zero),
      false,
    );

    PlatformCapabilities.debugOverride = const PlatformCapabilities.forEnvironment(
      isWeb: false,
      operatingSystem: 'tizen',
    );
    // A new consumer in a nested portrait MediaQuery must still get the
    // unconditional Tizen precedence, even without any Android conditions.
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: media.value,
          child: Builder(
            builder: (context) {
              read.add(context.isTv);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    expect(read.last, isTrue);
    trace.add(read.last);

    debugPrintSynchronously('C49_TV_FLAGS ${jsonEncode(trace)}');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
