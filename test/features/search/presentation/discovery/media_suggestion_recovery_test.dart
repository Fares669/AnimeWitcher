import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/data/recent_searches.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// Match SearchScreen's existing Material import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

// Only the typed anime title path, with a fake local catalogue and no
// navigation to a result or live service.
const _word = 'سحابة', _another = 'نجمة';
const _failed = 'تعذر تحميل الاقتراحات', _again = 'إعادة المحاولة';
const _empty = 'لم يتم العثور على نتائج', _loading = 'جارٍ البحث…';
const _desktopEmpty = 'لم يتم العثور على اقتراحات';
const _wide = Size(980, 740);
const _wait = Duration(seconds: 31);
const _debounce = Duration(milliseconds: 360);
Finder get _field => find.byType(TextField);
Finder get _retry =>
    find.byKey(const ValueKey('search-media-suggestions-retry'));
Finder get _all => find.byKey(const ValueKey('phone-suggestion-see-all'));
Finder get _panel => find.byKey(const ValueKey('phone-suggestion-box'));
Finder get _desktopPanel => find.byKey(const ValueKey('search-results-panel'));
Finder get _desktopAll =>
    find.byKey(const ValueKey('search-empty-preview-see-all'));

SemanticsFinder _catalogueAction(String title) =>
    find.semantics.byPredicate((node) {
      final data = node.getSemanticsData();
      return data.label.contains(title) && data.hasAction(SemanticsAction.tap);
    });

class _Draft {
  _Draft(this.text, this.token);
  final String text;
  final CancelToken? token;
  final gate = Completer<List<MultimediaItem>>();
  void success([String? title]) => gate.complete([
    if (title != null)
      MultimediaItem(
        title: title,
        url: '/synthetic/$title',
        provider: 'local',
        posterUrl: '',
      ),
  ]);
  void fail() => gate.completeError(StateError('synthetic provider detail'));
}

class _Local extends WitanimeProvider {
  _Local()
    : super((uri, {cancelToken}) async => throw StateError('Network disabled'));
  final drafts = <_Draft>[];
  final committed = <String>[];
  bool refuseStart = false;
  MultimediaItem? catalogueItem;

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) {
    if (refuseStart) throw StateError('synthetic provider detail');
    final req = _Draft(query, cancelToken);
    drafts.add(req);
    return req.gate.future;
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    committed.add(query);
    return ProviderMediaPage(
      items: [?catalogueItem],
      nextOffset: 0,
      hasMore: false,
    );
  }
}

class _Manager extends ExtensionManager {
  _Manager(this.source);
  final _Local source;
  @override
  List<AnimeWitcherProvider> build() => [source];
}

Future<void> _tick(WidgetTester t, [Duration elapsed = Duration.zero]) async {
  await t.pump(elapsed);
  await t.pump();
}

Future<void> _touch(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await _tick(t);
  await t.tap(f.hitTestable());
  await _tick(t);
}

Future<void> _arrow(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await _tick(t, const Duration(milliseconds: 200));
}

class _Page {
  final source = _Local();
  late final ProviderContainer c;
  final nav = GlobalKey<NavigatorState>();
  List<_Draft> get drafts => source.drafts;
  List<String> get history => c.read(recentSearchesProvider);
  SearchSuggestionState get state => c.read(searchSuggestionControllerProvider);

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double keyboard = 0,
    double scale = 1,
    Locale locale = const Locale('ar'),
  }) async {
    final old = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    t.view.viewInsets = FakeViewPadding(bottom: keyboard);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      artworkFallbackEnabled.value = old;
      t.view.reset();
    });
    await useDiscoveryFonts(t);
    c = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(() => _Manager(source)),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          navigatorKey: nav,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.createLightTheme(null),
          builder: (context, body) => RepaintBoundary(
            key: phoneRegion,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: body!,
            ),
          ),
          home: const SearchScreen(),
        ),
      ),
    );
    await _tick(t, const Duration(milliseconds: 400));
    expect(source.committed, ['']);
  }

  Future<void> type(WidgetTester t, [String text = _word]) async {
    await t.enterText(_field, text);
    await _tick(t, _debounce);
    expect(drafts.last.text, text);
  }

  Future<void> error(WidgetTester t) async {
    await type(t);
    drafts.last.fail();
    await _tick(t);
  }

  Future<void> retry(WidgetTester t) async {
    await _touch(t, _retry);
    await _tick(t, _debounce);
  }
}

VoidCallback _action(WidgetTester t) =>
    t.widget<ButtonStyleButton>(_retry).onPressed!;
void main() {
  for (final (language, phone, scale, outcome) in [
    ('en', false, 1.0, 'empty'),
    ('ar', false, 2.0, 'failed'),
    ('ar', true, 2.0, 'result'),
    ('en', true, 1.0, 'failed'),
  ]) {
    testWidgets(
      'Escape dismisses the focused $outcome preview ($language, phone=$phone)',
      (t) async {
        final p = _Page();
        final committed = language == 'ar' ? 'نتيجة ثابتة' : 'Saved search';
        final draft = language == 'ar' ? _word : 'New draft';
        final suggestion = language == 'ar' ? 'اقتراح جديد' : 'New suggestion';
        p.source.catalogueItem = MultimediaItem(
          title: committed,
          url: '/synthetic/committed-escape-fixture',
          posterUrl: '',
          provider: 'local',
        );
        await p.start(
          t,
          size: phone ? const Size(390, 844) : _wide,
          locale: Locale(language),
          scale: scale,
          keyboard: phone ? 280 : 0,
        );
        await t.enterText(_field, committed);
        await t.testTextInput.receiveAction(TextInputAction.search);
        await _tick(t, _debounce);
        final loaded = p.c.read(searchPagedResultsProvider).results;
        expect(p.source.committed, ['', committed]);

        await p.type(t, draft);
        if (outcome == 'failed') {
          p.drafts.single.fail();
        } else {
          p.drafts.single.success(outcome == 'result' ? suggestion : null);
        }
        await _tick(t);
        final panel = phone ? _panel : _desktopPanel;
        final action = switch (outcome) {
          'failed' => _retry,
          'result' => find.byKey(
            ValueKey('phone-suggestion-/synthetic/$suggestion'),
          ),
          _ => _desktopAll,
        };
        expect(panel, findsOneWidget);
        expect(action.hitTestable(), findsOneWidget);
        await _arrow(t, LogicalKeyboardKey.arrowDown);
        final targetFocus = switch (t.widget(action)) {
          ButtonStyleButton(:final focusNode) => focusNode,
          InkWell(:final focusNode) => focusNode,
          _ => null,
        };
        expect(targetFocus?.hasPrimaryFocus, isTrue);
        final editor = t.widget<TextField>(_field);
        expect(editor.focusNode?.hasPrimaryFocus, isFalse);

        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        try {
          await _arrow(t, LogicalKeyboardKey.escape);
        } finally {
          await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        expect(panel, findsOneWidget);
        expect(targetFocus?.hasPrimaryFocus, isTrue);
        await _arrow(t, LogicalKeyboardKey.escape);

        debugPrint(
          'PREVIEW_ESCAPE $language phone=$phone $outcome: '
          'visible=${panel.evaluate().isNotEmpty}, '
          'editorFocused=${editor.focusNode?.hasPrimaryFocus}, '
          'requests=${p.source.committed.length}',
        );
        expect(panel, findsNothing);
        expect(editor.focusNode?.hasPrimaryFocus, isTrue);
        expect(editor.controller?.text, committed);
        expect(
          editor.controller?.selection,
          TextSelection.collapsed(offset: committed.length),
        );
        expect(p.state.query, isEmpty);
        expect(p.history, [committed]);
        expect(p.source.committed, ['', committed]);
        expect(p.c.read(searchPagedResultsProvider).results, same(loaded));
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'Typed anime: the live preview line repaints without the search field',
    (t) async {
      final p = _Page();
      await p.start(t, keyboard: 310);
      // Finish the field's own focus and touch feedback before measuring.
      await t.tap(_field);
      await _tick(t);
      await t.pump(const Duration(milliseconds: 400));
      await p.type(t);
      await t.pump(const Duration(milliseconds: 32));
      final progress = find.descendant(
        of: _panel,
        matching: find.byType(LinearProgressIndicator),
      );
      final editor = t.renderObject(_field);
      final line = t.renderObject(progress);
      final previous = debugOnProfilePaint;
      var linePainted = false;
      var fieldPainted = false;
      try {
        debugOnProfilePaint = (node) {
          if (node == line) linePainted = true;
          if (node == editor) fieldPainted = true;
          previous?.call(node);
        };
        await t.pump(const Duration(milliseconds: 16));
      } finally {
        debugOnProfilePaint = previous;
      }
      expect(linePainted, isTrue);
      expect(fieldPainted, isFalse);
      p.drafts.single.success();
      await _tick(t);
      expect(progress, findsNothing);
      expect(find.text(_empty), findsOneWidget);
    },
  );
  for (final (language, scale) in [('en', 1.0), ('ar', 2.0)]) {
    testWidgets(
      'Wide preview isolation: $language draft excludes the dimmed catalogue',
      (t) async {
        final semantics = t.ensureSemantics();
        try {
          final title = language == 'ar'
              ? 'عنوان الكتالوج المحلي'
              : 'Local catalogue title';
          final p = _Page()
            ..source.catalogueItem = MultimediaItem(
              title: title,
              provider: 'local',
              posterUrl: '',
              url: '/synthetic/under-the-preview',
              contentType: MultimediaContentType.anime,
            );
          final card = find.byWidgetPredicate(
            (widget) => widget is MultimediaCard && widget.title == title,
          );
          final cardSemantics = _catalogueAction(title);
          await p.start(t, size: _wide, locale: Locale(language), scale: scale);
          final original = t.element(card);
          final catalogueFocus = t.widget<MultimediaCard>(card).focusNode!;
          expect(card.hitTestable(), findsOneWidget);
          expect(cardSemantics, findsOne);

          await p.type(t, language == 'ar' ? _word : 'Cloud');
          expect(
            t.widget<TextField>(_field).focusNode!.hasPrimaryFocus,
            isTrue,
          );
          expect(p.state.isLoading, isTrue);
          expect(_desktopPanel, findsOneWidget);
          expect(card.hitTestable(), findsNothing);
          expect(t.element(card), same(original));
          await captureDiscovery(t, 'wide-isolation-$language-pending');
          final gates = <(bool, int)>[
            (catalogueFocus.canRequestFocus, cardSemantics.evaluate().length),
          ];

          p.drafts.single.fail();
          await _tick(t);
          expect(_retry.hitTestable(), findsOneWidget);
          expect(_desktopAll.hitTestable(), findsOneWidget);
          final seenByTraversal = <bool>[];
          for (var index = 0; index < 9; index++) {
            await _arrow(t, LogicalKeyboardKey.tab);
            seenByTraversal.add(catalogueFocus.hasPrimaryFocus);
          }
          gates.add((
            catalogueFocus.canRequestFocus,
            cardSemantics.evaluate().length,
          ));
          debugPrint(
            'D535 $language focus/semantics=$gates '
            'catalogueTabVisits=${seenByTraversal.where((seen) => seen).length}',
          );
          final fieldFocus = t.widget<TextField>(_field).focusNode!;
          fieldFocus.requestFocus();
          await _tick(t);
          await captureDiscovery(t, 'wide-isolation-$language-failed');
          await _arrow(t, LogicalKeyboardKey.arrowDown);
          expect(
            t.widget<ButtonStyleButton>(_retry).focusNode!.hasPrimaryFocus,
            isTrue,
          );
          await _arrow(t, LogicalKeyboardKey.arrowUp);
          expect(fieldFocus.hasPrimaryFocus, isTrue);
          await _arrow(t, LogicalKeyboardKey.escape);
          expect(_desktopPanel, findsNothing);
          expect(t.element(card), same(original));
          expect(cardSemantics, findsOne);
          expect(card.hitTestable(), findsOneWidget);
          expect(p.source.committed, ['']);
          expect(p.history, isEmpty);
          expect(catalogueFocus.canRequestFocus, isTrue);
          catalogueFocus.requestFocus();
          await _tick(t);
          expect(catalogueFocus.hasPrimaryFocus, isTrue);
          expect(t.takeException(), isNull);

          expect(
            [...gates, seenByTraversal.any((seen) => seen)],
            [(false, 0), (false, 0), false],
            reason: 'D535 masked gallery still offers a hidden keyboard or screen reader action',
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  testWidgets(
    'Wide preview isolation: phone suggestion does not make the catalogue inert',
    (t) async {
      const title = 'عنوان الكتالوج المحلي';
      final p = _Page()
        ..source.catalogueItem = MultimediaItem(
          title: title,
          provider: 'local',
          posterUrl: '',
          url: '/synthetic/under-the-preview',
          contentType: MultimediaContentType.anime,
        );
      final semantics = t.ensureSemantics();
      try {
        await p.start(t);
        final card = find.byWidgetPredicate(
          (widget) => widget is MultimediaCard && widget.title == title,
        );
        final original = t.element(card);
        final cardFocus = t.widget<MultimediaCard>(card).focusNode!;
        await p.type(t);
        expect(_panel, findsOneWidget);
        expect(_desktopPanel, findsNothing);
        expect(t.element(card), same(original));
        expect(cardFocus.canRequestFocus, isTrue);
        expect(_catalogueAction(title), findsOne);
        await captureDiscovery(t, 'phone-isolation-ar');
        expect(p.source.committed, ['']);
        expect(p.history, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final (lang, scale, keyboard, failed, constrained) in [
    ('en', 2.0, 0.0, true, false),
    ('ar', 2.0, 0.0, true, false),
    ('ar', 1.0, 0.0, false, false),
    ('en', 2.0, 480.0, true, true),
  ]) {
    testWidgets(
      'Wide fallback geometry: $lang scale=$scale keyboard=$keyboard',
      (t) async {
        final p = _Page();
        final query = lang == 'ar' ? _word : 'Cloud';
        await p.start(
          t,
          size: _wide,
          keyboard: keyboard,
          scale: scale,
          locale: Locale(lang),
        );
        await p.type(t, query);
        if (failed) {
          p.drafts.single.fail();
        } else {
          p.drafts.single.success();
        }
        await _tick(t);
        final panel = t.getRect(_desktopPanel);
        final retry = failed ? t.getRect(_retry) : null;
        final all = t.getRect(_desktopAll);
        final scroll = find.descendant(
          of: _desktopPanel,
          matching: find.byType(Scrollable),
        );
        final position = t.state<ScrollableState>(scroll).position;
        final clip = t.getRect(scroll);
        await captureDiscovery(t, 'wide-fallback-$lang-$scale-$keyboard');
        debugPrint(
          'D534 $lang scale=$scale keyboard=$keyboard panel=$panel clip=$clip '
          'retry=$retry all=$all maxScroll=${position.maxScrollExtent}',
        );

        expect(position.pixels, 0);
        expect(panel.bottom, lessThanOrEqualTo(_wide.height - keyboard - 16));
        expect(panel.top, lessThan(all.top));
        if (retry != null) {
          expect(panel.top, lessThan(retry.top));
          expect(retry.height, greaterThanOrEqualTo(48));
        }
        expect(all.height, greaterThanOrEqualTo(48));
        expect(p.source.committed, ['']);
        expect(p.history, isEmpty);
        if (constrained) {
          // If the IME leaves genuinely insufficient room, keep the scroll
          // fallback and still let the viewer reach the bottom action.
          expect(position.maxScrollExtent, greaterThan(0));
          await t.ensureVisible(_desktopAll);
          await _tick(t);
          expect(position.pixels, greaterThan(0));
        } else {
          if (scale == 1.0) expect(panel.height, 160);
          expect(
            all.bottom,
            lessThanOrEqualTo(clip.bottom),
            reason: 'D534 full-results touch target clipped at rest',
          );
          if (retry != null) {
            expect(retry.bottom, lessThanOrEqualTo(clip.bottom));
          }
          expect(position.maxScrollExtent, 0);
        }
        expect(_desktopAll.hitTestable(), findsOneWidget);
        await t.tap(_desktopAll);
        await _tick(t);
        expect(p.source.committed, ['', query]);
        expect(p.history, [query]);
        expect(p.drafts, hasLength(1));
        expect(_desktopAll, findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
  for (final (language, failed, scale) in [
    ('en', false, 2.0),
    ('en', true, 2.0),
    ('ar', false, 2.0),
  ]) {
    testWidgets(
      'Wide anime fallback: $language ${failed ? 'failed' : 'empty'} preview',
      (t) async {
        final semantics = t.ensureSemantics();
        try {
          final p = _Page();
          final arabic = language == 'ar';
          final query = arabic ? _word : 'Cloud';
          await p.start(t, size: _wide, scale: scale, locale: Locale(language));
          await p.type(t, query);
          if (failed) {
            p.drafts.single.fail();
          } else {
            p.drafts.single.success();
          }
          await _tick(t);
          await captureDiscovery(
            t,
            'wide-catalog-$language-${failed ? 'failed' : 'empty'}',
          );

          final label = arabic ? 'عرض كل النتائج' : 'View all results';
          final copy = failed
              ? 'Could not load suggestions.'
              : (arabic ? _desktopEmpty : 'No suggestions found');
          final action = find.descendant(
            of: _desktopAll,
            matching: find.text(label),
          );
          expect(action, findsOneWidget);
          expect(find.text(copy), findsOneWidget);
          if (!arabic) {
            expect(find.text('عرض كل النتائج'), findsNothing);
            expect(find.text(_desktopEmpty), findsNothing);
          }
          final data = t.getSemantics(_desktopAll).getSemanticsData();
          expect(data.label, label);
          expect(data.hasAction(SemanticsAction.tap), isTrue);
          expect(
            data.textDirection,
            arabic ? TextDirection.rtl : TextDirection.ltr,
          );
          expect(_retry, failed ? findsOneWidget : findsNothing);
          expect(p.source.committed, ['']);
          expect(p.history, isEmpty);
          if (failed) {
            await _touch(t, _desktopAll);
          } else {
            await _arrow(t, LogicalKeyboardKey.arrowDown);
            expect(
              t.widget<FilledButton>(_desktopAll).focusNode?.hasFocus,
              isTrue,
            );
            await _arrow(t, LogicalKeyboardKey.enter);
          }
          expect(p.source.committed, ['', query]);
          expect(p.history, [query]);
          expect(p.drafts, hasLength(1));
          expect(_desktopAll, findsNothing);
          expect(t.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
  for (final (layout, size, scale) in [
    ('phone', const Size(390, 844), 1.0),
    ('wide at 200%', _wide, 2.0),
  ]) {
    testWidgets(
      'Typed anime: English lookup failure and Retry are localized on $layout',
      (t) async {
        final semantics = t.ensureSemantics();
        try {
          final p = _Page();
          await p.start(
            t,
            size: size,
            scale: scale,
            locale: const Locale('en'),
          );
          await p.type(t, 'Cloud');
          p.drafts.single.fail();
          await _tick(t);
          await captureDiscovery(
            t,
            'typed-suggestion-error-en-${size.width.toInt()}',
          );

          final status = find.text('Could not load suggestions.');
          expect(status, findsOneWidget);
          expect(find.text(_failed), findsNothing);
          expect(find.text(_again), findsNothing);
          final notice = t.getSemantics(status).getSemanticsData();
          expect(notice.label, 'Could not load suggestions.');
          expect(notice.textDirection, TextDirection.ltr);
          expect(notice.flagsCollection.isLiveRegion, isTrue);

          expect(
            find.descendant(of: _retry, matching: find.text('Retry')),
            findsOneWidget,
          );
          final action = t.getSemantics(_retry).getSemanticsData();
          expect(action.label, 'Retry');
          expect(action.hasAction(SemanticsAction.tap), isTrue);
          await p.retry(t);
          expect(p.drafts.map((request) => request.text), ['Cloud', 'Cloud']);
          expect(p.source.committed, ['']);
          expect(p.history, isEmpty);
          p.drafts.last.success('Cloud at Dawn');
          await _tick(t);
          expect(find.text('Cloud at Dawn'), findsOneWidget);
          expect(_retry, findsNothing);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
  testWidgets(
    'Typed anime: Failures display a recoverable state instead of reporting no titles',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      await captureDiscovery(t, 'typed-suggestion-error');
      expect(find.text(_empty), findsNothing);
      final msg = find.text(_failed);
      expect(msg, findsOneWidget);
      expect(
        find.ancestor(
          of: msg,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text(_again), findsOneWidget);
      expect(find.textContaining('synthetic provider detail'), findsNothing);
    },
  );
  testWidgets(
    'Typed anime: A failed draft leaves the existing full search and its saved history untouched',
    (t) async {
      final p = _Page();
      await p.start(t);
      await t.enterText(_field, _another);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await _tick(t);
      await p.error(t);
      expect(p.history, [_another]);
      expect(p.source.committed, ['', _another]);
      expect(p.c.read(searchQueryProvider), _another);
      expect(p.drafts.single.text, _word);
    },
  );
  testWidgets(
    'Typed anime: A nonresponding typed query cannot keep a spinner on screen forever',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      expect(find.text(_loading), findsOneWidget);
      await _tick(t, _wait);
      expect(p.state.isLoading, isFalse);
      expect(find.text(_loading), findsNothing);
      expect(_retry.hitTestable(), findsOneWidget);
      expect(p.drafts, hasLength(1));
    },
  );
  testWidgets(
    'Typed anime: Expiring a draft sends its own cancellation signal with no duplicate transport',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      final token = p.drafts.single.token!;
      await _tick(t, _wait);
      expect(token.isCancelled, isTrue);
      expect(p.source.committed, ['']);
      expect(p.drafts, hasLength(1));
    },
  );
  testWidgets(
    'Typed anime: A late success cannot unexpectedly replace an expired preview',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      await _tick(t, _wait);
      p.drafts.single.success('قديم');
      await _tick(t);
      expect(find.text('قديم'), findsNothing);
      expect(p.state.items, isEmpty);
      expect(_retry, findsOneWidget);
    },
  );
  testWidgets(
    'Retry invariant: A held reply followed by a successful retry cannot revert the new title',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      await _tick(t, _wait);
      await p.retry(t);
      p.drafts.last.success('حديث');
      await _tick(t);
      p.drafts.first.success('قديم');
      await _tick(t);
      expect(find.text('حديث'), findsOneWidget);
      expect(find.text('قديم'), findsNothing);
      expect(_retry, findsNothing);
    },
  );
  testWidgets(
    'Typed anime: Retry uses the typed term and does not commit it to history',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      await p.retry(t);
      expect(p.drafts.map((e) => e.text), [_word, _word]);
      expect(p.source.committed, ['']);
      expect(p.history, isEmpty);
      expect(p.state.isLoading, isTrue);
      p.drafts.last.success('سحابة الصيف');
      await _tick(t);
      expect(find.text('سحابة الصيف'), findsOneWidget);
      expect(t.widget<TextField>(_field).controller!.text, _word);
    },
  );
  testWidgets(
    'Retry invariant: Double activation of one retry cannot launch another generation',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      final held = _action(t);
      await t.tap(_retry);
      held();
      await _tick(t, _debounce);
      expect(p.drafts, hasLength(2));
      final current = p.drafts.last;
      held();
      await _tick(t, _debounce);
      expect(current.token!.isCancelled, isFalse);
      expect(p.drafts, hasLength(2));
      current.success();
      await _tick(t);
    },
  );
  testWidgets(
    'Retry invariant: A retired retry must not cancel a replacement query',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      final held = _action(t);
      await p.type(t, _another);
      held();
      await _tick(t, _debounce);
      expect(p.drafts.map((e) => e.text), [_word, _another]);
      expect(p.drafts.last.token!.isCancelled, isFalse);
      p.drafts.last.success('نجمة الليل');
      await _tick(t);
      expect(find.text('نجمة الليل'), findsOneWidget);
    },
  );
  testWidgets(
    'Retry invariant: A detached retry is inert after Search has left the widget tree',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      final held = _action(t);
      await t.pumpWidget(const SizedBox.shrink());
      await _tick(t);
      expect(held, returnsNormally);
      await _tick(t, _debounce);
      expect(p.drafts, hasLength(1));
    },
  );
  testWidgets(
    'Retry invariant: A covered Search cannot silently retry behind another route',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      final held = _action(t);
      unawaited(
        p.nav.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
          ),
        ),
      );
      await _tick(t, const Duration(milliseconds: 440));
      held();
      await _tick(t, _debounce);
      expect(p.drafts, hasLength(1));
      expect(find.text('صفحة أخرى'), findsOneWidget);
      p.nav.currentState!.pop();
      await _tick(t, const Duration(milliseconds: 450));
      expect(_retry, findsOneWidget);
    },
  );
  testWidgets(
    'Retry invariant: A stale same-query retry cannot bypass a newer failed attempt',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      final held = _action(t);
      await p.retry(t);
      p.drafts.last.fail();
      await _tick(t);
      held();
      await _tick(t, _debounce);
      expect(p.drafts, hasLength(2));
      expect(_retry, findsOneWidget);
      await p.retry(t);
      p.drafts.last.success('الجديد');
      await _tick(t);
      expect(p.drafts, hasLength(3));
      expect(find.text('الجديد'), findsOneWidget);
    },
  );
  testWidgets(
    'Typed anime: A complete search remains available after a typed lookup fails',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      await _touch(t, _all);
      expect(p.source.committed, ['', _word]);
      expect(p.history, [_word]);
      expect(_panel, findsNothing);
    },
  );
  testWidgets(
    'Typed anime: A stale full-results action cannot submit a different draft',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      final held = t.widget<InkWell>(_all).onTap!;
      await p.type(t, _another);
      held();
      await _tick(t);
      expect(p.history, isEmpty);
      expect(p.source.committed, ['']);
      expect(p.drafts.last.token!.isCancelled, isFalse);
      p.drafts.last.success();
      await _tick(t);
    },
  );
  testWidgets(
    'Typed anime: An empty phone preview can transfer keyboard focus to its full-results action',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      p.drafts.last.success();
      await _tick(t);
      await _arrow(t, LogicalKeyboardKey.arrowDown);
      expect(t.widget<InkWell>(_all).focusNode?.hasFocus, isTrue);
      await _arrow(t, LogicalKeyboardKey.enter);
      expect(p.source.committed, ['', _word]);
    },
  );
  testWidgets(
    'Typed anime: Keyboard navigation from a failed preview can reach Retry and return to the field',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      await _arrow(t, LogicalKeyboardKey.arrowDown);
      expect(t.widget<ButtonStyleButton>(_retry).focusNode?.hasFocus, isTrue);
      await _arrow(t, LogicalKeyboardKey.arrowUp);
      expect(t.widget<TextField>(_field).focusNode!.hasFocus, isTrue);
      expect(p.drafts, hasLength(1));
    },
  );
  testWidgets(
    'Typed anime: A synchronous provider refusal remains recoverable without a false empty result',
    (t) async {
      final p = _Page();
      await p.start(t);
      p.source.refuseStart = true;
      await t.enterText(_field, _word);
      await _tick(t, _debounce);
      expect(find.text(_failed), findsOneWidget);
      expect(t.takeException(), isNull);
      p.source.refuseStart = false;
      await p.retry(t);
      expect(p.drafts.single.text, _word);
      p.drafts.single.success();
      await _tick(t);
      expect(find.text(_empty), findsOneWidget);
    },
  );
  testWidgets(
    'Typed anime: An enlarged phone with the keyboard open can scroll to retry the same title',
    (t) async {
      final p = _Page();
      await p.start(t, size: const Size(320, 520), keyboard: 261, scale: 2.5);
      await p.error(t);
      expect(t.takeException(), isNull);
      await p.retry(t);
      expect(p.drafts, hasLength(2));
      p.drafts.last.success('شمس');
      await _tick(t);
      expect(find.text('شمس'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Typed anime: A slow but valid source remains eligible just before expiry',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      await _tick(t, const Duration(seconds: 29));
      expect(p.drafts.single.token!.isCancelled, isFalse);
      p.drafts.single.success('نتيجة صحيحة');
      await _tick(t);
      await _tick(t, const Duration(seconds: 2));
      expect(find.text('نتيجة صحيحة'), findsOneWidget);
      expect(_retry, findsNothing);
    },
  );
  testWidgets(
    'Typed anime: Submitting a pending draft cancels only the preview and never paints its late error',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await _tick(t);
      expect(p.drafts.single.token!.isCancelled, isTrue);
      p.drafts.single.fail();
      await _tick(t, _wait);
      expect(p.source.committed, ['', _word]);
      expect(_panel, findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Typed anime: Deleting down to one letter retires a pending request and its deadline',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      await t.enterText(_field, 'ج');
      await _tick(t, _wait);
      expect(p.drafts.single.token!.isCancelled, isTrue);
      expect(p.state.isLoading, isFalse);
      expect(p.state.query, 'ج');
      expect(_panel, findsNothing);
    },
  );
  testWidgets(
    'Typed anime: A valid empty answer shows normal copy and never creates a retry',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.type(t);
      p.drafts.single.success();
      await _tick(t, _wait);
      expect(find.text(_empty), findsOneWidget);
      expect(_retry, findsNothing);
      expect(p.drafts.single.token!.isCancelled, isFalse);
    },
  );
  testWidgets(
    'Typed anime: A wide preview distinguishes lookup failure and still exposes a full search',
    (t) async {
      final p = _Page();
      await p.start(t, size: _wide);
      await p.error(t);
      expect(find.text(_desktopEmpty), findsNothing);
      expect(find.text(_failed), findsOneWidget);
      expect(_desktopAll, findsOneWidget);
      await _touch(t, _desktopAll);
      expect(p.history, [_word]);
      expect(p.source.committed, ['', _word]);
    },
  );
  testWidgets(
    'Typed anime: A wide enlarged panel can issue a real retry and recover to a genuine empty state',
    (t) async {
      final p = _Page();
      await p.start(t, size: _wide, scale: 2);
      await p.error(t);
      await p.retry(t);
      expect(p.drafts, hasLength(2));
      p.drafts.last.success();
      await _tick(t);
      expect(find.text(_desktopEmpty), findsOneWidget);
      expect(_retry, findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Retry invariant: A stalled retry cannot consume the full-search action after Escape',
    (t) async {
      final p = _Page();
      await p.start(t);
      await p.error(t);
      await p.retry(t);
      await t.tap(_field);
      await _tick(t);
      await _arrow(t, LogicalKeyboardKey.escape);
      expect(p.drafts.last.token!.isCancelled, isTrue);
      expect(_panel, findsNothing);
      await _tick(t, _wait);
      expect(p.history, isEmpty);
      expect(_retry, findsNothing);
    },
  );
}
