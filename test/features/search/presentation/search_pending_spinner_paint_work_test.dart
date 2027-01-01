import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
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

const _stock = bool.fromEnvironment('SEARCH_PENDING_SPINNER_PAINT_BASELINE');
const _frame = ValueKey('search-pending-spinner-paint-frame');
const _panel = ValueKey<String>('search-results-panel');
const _retry = ValueKey<String>('search-media-suggestions-retry');
const _top = ValueKey<String>('search-instant-top');
const _committed = 'Existing catalogue';
const _draft = 'رحلة النجوم';

MultimediaItem _item(int index, String title) => MultimediaItem(
  url: 'https://example.invalid/watch/$index',
  title: title,
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: 'local',
);

class _Request {
  _Request(this.query);
  final String query;
  final gate = Completer<List<MultimediaItem>>();
}

class _Catalogue extends WitanimeProvider {
  _Catalogue() : super((uri, {cancelToken}) async => throw StateError('Network disabled'));
  final drafts = <_Request>[];
  final committed = <(String, int)>[];
  final rows = [for (var i = 0; i < 12; i++) _item(i, 'Catalogue title $i')];
  final suggestion = _item(90, 'رحلة النجوم الجديدة');

  @override
  Future<List<MultimediaItem>> search(String query, {CancelToken? cancelToken}) {
    final request = _Request(query);
    drafts.add(request);
    return request.gate.future;
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query, ProviderSearchFilters filters, {
    int offset = 0, int limit = 30, CancelToken? cancelToken,
  }) async {
    committed.add((query, offset));
    return ProviderMediaPage(items: rows, nextOffset: rows.length, hasMore: false);
  }
}

class _Manager extends ExtensionManager {
  _Manager(this.source);
  final _Catalogue source;
  @override
  List<AnimeWitcherProvider> build() => [source];
}

typedef _PaintWork = ({int spinner, int body, int panel, int header, int catalogue, int ancestors});

class _Fixture {
  _Fixture(this.tv);
  final bool tv;
  final source = _Catalogue();
  final frames = <String>[];
  final samples = <String, _PaintWork>{};
  late final ProviderContainer container;
  late final Element originalCatalogue;

  Finder get field => find.byType(TextField);
  Finder get panel => find.byKey(_panel);
  Finder get spinner => find.descendant(of: panel, matching: find.byType(CircularProgressIndicator));
  Finder get pendingBody => find.descendant(of: panel, matching: find.byWidgetPredicate((w) => w is SizedBox && w.height == 120));
  Finder get firstCard => find.byWidgetPredicate((w) => w is MultimediaCard && w.title == source.rows.first.title);
  SemanticsFinder get cardSemantics => find.semantics.byPredicate((node) {
    final data = node.getSemanticsData();
    return data.label.contains(source.rows.first.title) && data.hasAction(ui.SemanticsAction.tap);
  });
  SearchSuggestionState get state => container.read(searchSuggestionControllerProvider);
  FocusNode editorFocus(WidgetTester t) => t.widget<TextField>(field).focusNode!;
  FocusNode catalogueFocus(WidgetTester t) => t.widget<MultimediaCard>(firstCard).focusNode!;

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final fallback = artworkFallbackEnabled.value;
    final unreachable = malArtworkUnreachable.value;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    malArtworkUnreachable.value = false;
    FocusManager.instance.highlightStrategy = tv ? FocusHighlightStrategy.alwaysTraditional : FocusHighlightStrategy.alwaysTouch;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = tv ? const Size(1024, 600) : const Size(980, 740);
    container = ProviderContainer(overrides: [
      activeProviderProvider.overrideWithValue(source),
      extensionManagerProvider.overrideWith(() => _Manager(source)),
      storageServiceProvider.overrideWithValue(MemoryStorageService()),
      deviceProfileProvider.overrideWith((_) async => DeviceProfile(isTv: tv, isTablet: !tv)),
    ]);
    addTearDown(() {
      container.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      artworkFallbackEnabled.value = fallback;
      malArtworkUnreachable.value = unreachable;
      FocusManager.instance.highlightStrategy = highlight;
    });
    container.read(searchDomainProvider.notifier).set(SearchDomain.anime);
    container.read(searchQueryProvider.notifier).set(_committed);
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(tv ? 'en' : 'ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: (tv ? AppTheme.createDarkTheme(null) : AppTheme.createLightTheme(null)).copyWith(platform: TargetPlatform.android),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              navigationMode: tv ? NavigationMode.directional : NavigationMode.traditional,
              textScaler: TextScaler.linear(tv ? 1 : 1.5),
            ),
            child: child!,
          ),
        ),
        home: const SearchScreen(),
      ),
    ));
    await t.pumpAndSettle();
    expect(source.committed, [(_committed, 0)]);
    expect(source.drafts, isEmpty);
    expect(panel, findsNothing);
    expect(firstCard.hitTestable(), findsOneWidget);
    expect(cardSemantics, findsOne);
    expect(catalogueFocus(t).canRequestFocus, isTrue);
    originalCatalogue = t.element(firstCard);
    expect(t.widget<TextField>(field).controller!.text, _committed);
    await capture(t);
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }

  void masked(WidgetTester t) {
    expect(t.element(firstCard), same(originalCatalogue));
    expect(firstCard.hitTestable(), findsNothing);
    expect(cardSemantics, findsNothing);
    expect(catalogueFocus(t).canRequestFocus, isFalse);
    expect(source.committed, [(_committed, 0)]);
  }

  Future<void> trace(WidgetTester t, String phase, int requestCount) async {
    expect(state.query, _draft);
    expect(state.isLoading, isTrue);
    expect(state.hasResults, isFalse);
    expect(source.drafts, hasLength(requestCount));
    expect(panel, findsOneWidget);
    expect(spinner, findsOneWidget);
    masked(t);
    // Settle the real overlay entrance and editor focus transition. The
    // request is still held: there is no result or retry widget to paint.
    editorFocus(t).unfocus();
    await t.pump(const Duration(milliseconds: 360));
    await t.pump(const Duration(milliseconds: 16));
    expect(editorFocus(t).hasFocus, isFalse);
    expect(spinner, findsOneWidget);
    expect(pendingBody, findsOneWidget);
    final spinnerPaint = t.renderObject<RenderCustomPaint>(find.descendant(
      of: spinner, matching: find.byType(CustomPaint),
    ));
    final bodyPaint = t.renderObject(pendingBody);
    final panelPaint = t.renderObject(panel);
    final headerPaint = t.renderObject(field);
    final cataloguePaint = t.renderObject(firstCard);
    final ancestors = <RenderObject>{};
    for (RenderObject? node = bodyPaint; node != null; node = node.parent) {
      ancestors.add(node);
      if (identical(node, panelPaint)) break;
    }
    expect(ancestors, contains(panelPaint));
    final panelRect = t.getRect(panel);
    final bodyRect = t.getRect(pendingBody);
    final spinnerRect = t.getRect(spinner);
    expect(bodyRect.height, 120);
    expect(spinnerRect.size, const Size(28, 28));
    expect(spinnerRect.center.dx, closeTo(bodyRect.center.dx, .01));
    expect(spinnerRect.center.dy, closeTo(bodyRect.center.dy, .01));
    final startFrames = frames.length;
    await capture(t);

    var spinnerCount = 0;
    var bodyCount = 0;
    var panelCount = 0;
    var headerCount = 0;
    var catalogueCount = 0;
    var ancestorsCount = 0;
    final oldPaint = debugOnProfilePaint;
    try {
      debugOnProfilePaint = (node) {
        oldPaint?.call(node);
        if (identical(node, spinnerPaint)) spinnerCount++;
        if (identical(node, bodyPaint)) bodyCount++;
        if (identical(node, panelPaint)) panelCount++;
        if (identical(node, headerPaint)) headerCount++;
        if (identical(node, cataloguePaint)) catalogueCount++;
        if (ancestors.contains(node)) ancestorsCount++;
      };
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.renderObject(pendingBody), same(bodyPaint));
        expect(t.renderObject(panel), same(panelPaint));
        expect(t.getRect(panel), panelRect);
        expect(t.getRect(pendingBody), bodyRect);
        expect(t.getRect(spinner), spinnerRect);
        expect(state.isLoading, isTrue);
        expect(source.drafts, hasLength(requestCount));
        if (i % 5 == 4) await capture(t);
      }
    } finally {
      debugOnProfilePaint = oldPaint;
    }
    final work = (spinner: spinnerCount, body: bodyCount, panel: panelCount,
      header: headerCount, catalogue: catalogueCount, ancestors: ancestorsCount);
    samples[phase] = work;
    expect(spinnerCount, 30, reason: 'the real indeterminate painter must keep animating');
    // The 120-point hold surface must no longer repaint just to submit the
    // next 28-point ring. Measure the real render-object traversal, not a
    // calculated GPU-utilization percentage.
    expect(bodyCount, _stock ? 30 : 0);
    expect(ancestorsCount, _stock ? 120 : 0);
    expect(panelCount, _stock ? 30 : 0);
    // The already-isolated editor still finishes its own focus-loss
    // transition after unfocus is delivered on the first pump. This costs
    // ten header paint visits in both stock and candidate; spinner isolation
    // must neither add nor remove them (or touch the covered catalogue).
    expect(headerCount, 10);
    expect(catalogueCount, 0);
    expect(frames.skip(startFrames).toSet().length, greaterThan(1));
    masked(t);
    expect(t.takeException(), isNull);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    testWidgets('Wide Search pending spinner paint isolation (directional TV=$tv)', (t) async {
      final semantics = t.ensureSemantics();
      try {
        final f = _Fixture(tv);
        await f.mount(t);
        await t.enterText(f.field, _draft);
        await t.pump(const Duration(milliseconds: 360));
        await t.pump();
        expect(f.source.drafts.map((r) => r.query), [_draft]);
        expect(f.editorFocus(t).hasPrimaryFocus, isTrue);
        await f.trace(t, 'initial-hold', 1);

        // Only the real failed draft is retryable. A keyboard activation
        // of the admitted retry action uses the same query and keeps the
        // underlying committed catalogue masked and unmodified.
        f.source.drafts.single.gate.completeError(StateError('Fixture offline'));
        await t.pumpAndSettle();
        expect(f.spinner, findsNothing);
        expect(find.byKey(_retry).hitTestable(), findsOneWidget);
        expect(f.state.mediaFailed, isTrue);
        f.masked(t);
        f.editorFocus(t).requestFocus();
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        expect(t.widget<ButtonStyleButton>(find.byKey(_retry)).focusNode!.hasPrimaryFocus, isTrue);
        await f.capture(t);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pump(const Duration(milliseconds: 360));
        await t.pump();
        expect(f.source.drafts.map((r) => r.query), [_draft, _draft]);
        await f.trace(t, 'retry-hold', 2);

        f.source.drafts.last.gate.complete([f.source.suggestion]);
        await t.pumpAndSettle();
        expect(f.spinner, findsNothing);
        expect(find.byType(SearchInstantResults), findsOneWidget);
        expect(find.byKey(_top).hitTestable(), findsOneWidget);
        expect(find.text(f.source.suggestion.title), findsWidgets);
        f.masked(t);
        f.editorFocus(t).requestFocus();
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        final topInk = find.descendant(of: find.byKey(_top), matching: find.byType(InkWell)).first;
        expect(t.widget<InkWell>(topInk).focusNode!.hasPrimaryFocus, isTrue);
        await f.capture(t);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(f.panel, findsNothing);
        expect(f.editorFocus(t).hasPrimaryFocus, isTrue);
        expect(t.widget<TextField>(f.field).controller!.text, _committed);
        expect(f.state.query, isEmpty);
        expect(f.firstCard.hitTestable(), findsOneWidget);
        expect(t.element(f.firstCard), same(f.originalCatalogue));
        expect(f.cardSemantics, findsOne);
        expect(f.catalogueFocus(t).canRequestFocus, isTrue);
        expect(f.source.committed, [(_committed, 0)]);
        expect(f.source.drafts.map((r) => r.query), [_draft, _draft]);
        expect(t.takeException(), isNull);
        await f.capture(t);
        print('SEARCH_PENDING_SPINNER_PAINT_WORK tv=$tv samples=${f.samples} drafts=${f.source.drafts.map((r) => r.query).toList()} committed=${f.source.committed} frames=${f.frames.join(',')}');
        await t.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    });
  }
}
