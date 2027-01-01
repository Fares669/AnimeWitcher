import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_search.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_browse.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('EPISODE_SEARCH_DIRECTION_BASELINE');
const _frame = ValueKey('episode-search-direction-frame');
const _matches = ValueKey('episode-search-direction-matches');
const _chapterField = ValueKey('fixture-chapter-search');

class _Fixture {
  _Fixture({required this.chapters, required this.arabic});
  final bool chapters;
  final bool arabic;
  final first = ValueNotifier<String>('');
  final second = ValueNotifier<String>('أ');
  late final source = ValueNotifier<ValueNotifier<String>>(first);
  late final locale = ValueNotifier<Locale>(Locale(arabic ? 'ar' : 'en'));
  final before = FocusNode(debugLabel: 'Before search');
  final after = FocusNode(debugLabel: 'After search');
  final firstChanges = <String>[];
  final secondChanges = <String>[];
  final hashes = <String>[];
  int outsideActivations = 0;
  int outsideEscapes = 0;

  final rows = <MangaChapter>[
    const MangaChapter(id: '81', mangaId: 'fixture', url: 'https://example.test/81', name: 'رحلة النجوم', number: 81),
    const MangaChapter(id: '810', mangaId: 'fixture', url: 'https://example.test/810', name: 'Star trail', number: 810),
    MangaChapter(id: '12', mangaId: 'fixture', url: 'https://example.test/12', name: 'ع${List.filled(20, 'ر').join()} رحلة', number: 12),
    const MangaChapter(id: '84', mangaId: 'fixture', url: 'https://example.test/84', name: 'عمر', number: 84),
    const MangaChapter(id: '55', mangaId: 'fixture', url: 'https://example.test/55', name: 'Japanese title', number: 55),
  ];

  Finder get field => find.byType(TextField);
  Finder get editable => find.byType(EditableText);
  bool get isArabic => locale.value.languageCode == 'ar';
  String get launcherLabel => chapters
      ? (isArabic ? 'ابحث عن فصل' : 'Find a chapter')
      : (isArabic ? 'ابحث عن حلقة' : 'Find an episode');
  String get clearLabel => chapters
      ? (isArabic ? 'مسح بحث الفصول' : 'Clear chapter search')
      : (isArabic ? 'مسح' : 'Clear');

  TextField config(WidgetTester t) => t.widget<TextField>(field);

  String matchText(String query) {
    final bool Function(MangaChapter) accepts;
    if (chapters) {
      accepts = MangaChapterSearch(query).matches;
    } else {
      final search = EpisodeSearchQuery(query);
      accepts = (row) => search.matches(row.number!.toInt(), row.name);
    }
    return rows.where(accepts).map((row) => row.id).join(' / ');
  }

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = arabic ? const Size(390, 650) : const Size(800, 480);
    void firstUpdate() => firstChanges.add(first.value);
    void secondUpdate() => secondChanges.add(second.value);
    first.addListener(firstUpdate);
    second.addListener(secondUpdate);
    addTearDown(() {
      first.removeListener(firstUpdate);
      second.removeListener(secondUpdate);
      source.dispose();
      locale.dispose();
      first.dispose();
      second.dispose();
      before.dispose();
      after.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });

    final home = Scaffold(
      body: Center(
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
              outsideEscapes++;
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: ValueListenableBuilder<ValueNotifier<String>>(
            valueListenable: source,
            builder: (_, query, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(focusNode: before, onPressed: () => outsideActivations++, child: const Text('Previous')),
                if (chapters)
                  EpisodeSearchButton.chapters(query: query, fieldKey: _chapterField)
                else
                  EpisodeSearchButton(query: query),
                TextButton(focusNode: after, onPressed: () => outsideActivations++, child: const Text('Next')),
                const SizedBox(height: 14),
                // Use the actual episode/chapter matchers with the same
                // notifier as the real list. The observer is deliberately
                // separate from the search control's owning subtree.
                SizedBox(
                  height: 48,
                  child: Center(child: ValueListenableBuilder<String>(
                    valueListenable: query,
                    builder: (_, value, _) => Text(matchText(value), key: _matches),
                  )),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpWidget(ValueListenableBuilder<Locale>(
      valueListenable: locale,
      builder: (_, language, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: language,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: (arabic ? AppTheme.createDarkTheme(null) : AppTheme.createLightTheme(null))
            .copyWith(platform: TargetPlatform.linux),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(arabic ? 2 : 1),
              disableAnimations: true,
              navigationMode: NavigationMode.traditional,
            ),
            child: child!,
          ),
        ),
        home: home,
      ),
    ));
    before.requestFocus();
    await t.pumpAndSettle();
    expect(find.byTooltip(launcherLabel).hitTestable(), findsOneWidget);
    expect(field, findsNothing);
    await capture(t);
    // Open with the real keyboard launcher, not a private state mutation.
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(field.hitTestable(), findsOneWidget);
    expect(config(t).focusNode!.hasPrimaryFocus, isTrue);
    expect(config(t).decoration!.hintText, launcherLabel);
    if (chapters) expect(find.byKey(_chapterField), findsOneWidget);
    await t.showKeyboard(field);
    await t.pumpAndSettle();
    await capture(t);
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    hashes.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }

  void assertQuery(WidgetTester t, String value) {
    expect(source.value.value, value);
    expect(config(t).controller!.text, value);
    expect(t.widget<Text>(find.byKey(_matches)).data, matchText(value));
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

  for (final chapters in [false, true]) {
    for (final arabic in [false, true]) {
      testWidgets('episode or chapter native editor direction work (chapters=$chapters arabic=$arabic)', (t) async {
        final f = _Fixture(chapters: chapters, arabic: arabic);
        await f.mount(t);
        final fieldElement = t.element(f.field);
        final editableState = t.state(f.editable);
        final controller = f.config(t).controller!;
        final focus = f.config(t).focusNode!;
        final outerRect = t.getRect(f.field);
        final scroll = f.config(t).scrollController;
        expect(f.config(t).keyboardType, TextInputType.text);
        expect(f.config(t).textInputAction, TextInputAction.search);
        expect(f.config(t).inputFormatters?.whereType<LengthLimitingTextInputFormatter>().map((format) => format.maxLength).toList(), chapters ? null : [24]);

        void retained() {
          expect(t.element(f.field), same(fieldElement));
          expect(t.state(f.editable), same(editableState));
          expect(f.config(t).controller, same(controller));
          expect(f.config(t).focusNode, same(focus));
          expect(f.config(t).scrollController, same(scroll));
        }

        // Count actual immutable TextField configuration replacements. The
        // native editing state is free to render text, caret and composition.
        Future<int> input(String text, {int? selection, bool composing = false,
          bool fixedBounds = true}) async {
          final old = f.config(t);
          final value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: selection ?? text.length),
            composing: composing ? TextRange(start: 0, end: text.length) : TextRange.empty,
          );
          t.testTextInput.updateEditingValue(value);
          await t.pump(const Duration(milliseconds: 16));
          expect(controller.value, value);
          f.assertQuery(t, text);
          expect(focus.hasPrimaryFocus, isTrue);
          retained();
          if (fixedBounds) expect(t.getRect(f.field), outerRect);
          return identical(old, f.config(t)) ? 0 : 1;
        }

        final initial = await input('ع');
        expect(initial, _stock || !arabic ? 1 : 0);
        expect(f.config(t).textDirection, TextDirection.rtl);
        expect(t.widget<Text>(find.byKey(_matches)).data, '12 / 84');
        await f.capture(t);
        f.firstChanges.clear();

        var typing = 0;
        for (var i = 1; i <= 20; i++) {
          typing += await input('ع${List.filled(i, 'ر').join()}');
          expect(f.config(t).textDirection, TextDirection.rtl);
          expect(t.widget<Text>(find.byKey(_matches)).data, '12');
          if (i % 5 == 0) await f.capture(t);
        }
        expect(f.firstChanges, [for (var i = 1; i <= 20; i++) 'ع${List.filled(i, 'ر').join()}']);
        expect(typing, _stock ? 20 : 0);

        var ime = 0;
        final draft = controller.text;
        for (var i = 1; i <= 8; i++) {
          ime += await input(draft, selection: i * 2, composing: true);
          if (i % 4 == 0) await f.capture(t);
        }
        expect(f.firstChanges, hasLength(20));
        expect(ime, 0);

        var external = 0;
        final externalEdits = ['عمر', 'ع', 'عر', 'عرر', 'عمر', 'عررر', 'ع', 'عر'];
        for (final (index, text) in externalEdits.indexed) {
          final old = f.config(t);
          f.first.value = text;
          await t.pump(const Duration(milliseconds: 16));
          f.assertQuery(t, text);
          expect(controller.selection, TextSelection.collapsed(offset: text.length));
          expect(controller.value.composing, TextRange.empty);
          expect(f.config(t).textDirection, TextDirection.rtl);
          expect(focus.hasPrimaryFocus, isTrue);
          retained();
          expect(t.getRect(f.field), outerRect);
          external += identical(old, f.config(t)) ? 0 : 1;
          if (index % 4 == 3) await f.capture(t);
        }
        expect(f.firstChanges.skip(20), externalEdits);
        expect(external, _stock ? 8 : 0);

        // Real script changes and neutral numbers use the locale fallback;
        // the chapter/episode query still filters the matching numeric prefix.
        expect(await input('Japanese title'), 1);
        expect(f.config(t).textDirection, TextDirection.ltr);
        expect(t.widget<Text>(find.byKey(_matches)).data, '55');
        await f.capture(t);
        expect(await input('٨١'), _stock || arabic ? 1 : 0);
        expect(f.config(t).textDirection, arabic ? TextDirection.rtl : TextDirection.ltr);
        expect(t.widget<Text>(find.byKey(_matches)).data, '81 / 810');
        await f.capture(t);
        expect(await input('12ع English'), _stock || !arabic ? 1 : 0);
        expect(f.config(t).textDirection, TextDirection.rtl);
        await f.capture(t);
        expect(await input('12A عربي'), 1);
        expect(f.config(t).textDirection, TextDirection.ltr);
        await f.capture(t);
        expect(await input('٨١'), _stock || arabic ? 1 : 0);
        expect(f.config(t).textDirection, arabic ? TextDirection.rtl : TextDirection.ltr);
        await f.capture(t);

        // Change the real inherited locale with a still-neutral query. The
        // native editor and source survive, but fallback direction/labels
        // must be republished. Locale-driven positional RTL changes are valid.
        final oldLocaleConfig = f.config(t);
        f.locale.value = Locale(arabic ? 'en' : 'ar');
        await t.pumpAndSettle();
        expect(f.config(t), isNot(same(oldLocaleConfig)));
        expect(f.config(t).textDirection, arabic ? TextDirection.ltr : TextDirection.rtl);
        expect(f.config(t).decoration!.hintText, f.launcherLabel);
        retained();
        f.assertQuery(t, '٨١');
        expect(focus.hasPrimaryFocus, isTrue);
        await f.capture(t);

        // Swap the live notifier, not the editor. An old query can no longer
        // drive either the controller or its presentation direction.
        f.source.value = f.second;
        await t.pumpAndSettle();
        retained();
        f.assertQuery(t, 'أ');
        expect(controller.selection, const TextSelection.collapsed(offset: 1));
        expect(f.config(t).textDirection, TextDirection.rtl);
        expect(focus.hasPrimaryFocus, isTrue);
        await f.capture(t);
        final replacementConfig = f.config(t);
        f.first.value = 'Old query no longer owns the editor';
        await t.pump();
        expect(f.config(t), same(replacementConfig));
        f.assertQuery(t, 'أ');
        expect(f.secondChanges, isEmpty);
        expect(await input('أصدقاء', fixedBounds: false), _stock ? 1 : 0);
        expect(f.secondChanges, ['أصدقاء']);
        await f.capture(t);

        // The native keyboard submit leaves nonempty search active and
        // unfocuses; Tab moves from the actual field to Clear. Escape belongs
        // to the search capsule and restores its launcher, not the outside.
        await t.testTextInput.receiveAction(TextInputAction.search);
        await t.pumpAndSettle();
        expect(focus.hasFocus, isFalse);
        f.assertQuery(t, 'أصدقاء');
        await f.capture(t);
        await t.tap(f.field);
        await t.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        retained();
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
        expect(focus.hasFocus, isFalse);
        expect(f.after.hasFocus, isFalse);
        expect(find.byTooltip(f.clearLabel).hitTestable(), findsOneWidget);
        await f.capture(t);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(f.outsideEscapes, 0);
        expect(f.outsideActivations, 0);
        expect(f.second.value, isEmpty);
        expect(f.field, findsNothing);
        expect(find.byTooltip(f.launcherLabel).hitTestable(), findsOneWidget);
        await f.capture(t);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(f.field.hitTestable(), findsOneWidget);
        expect(f.config(t).focusNode!.hasPrimaryFocus, isTrue);
        await t.enterText(f.field, '٨١');
        await t.pumpAndSettle();
        f.assertQuery(t, '٨١');
        expect(t.widget<Text>(find.byKey(_matches)).data, '81 / 810');
        await f.capture(t);
        await t.tap(find.byTooltip(f.clearLabel));
        await t.pumpAndSettle();
        expect(f.second.value, isEmpty);
        expect(f.field, findsNothing);
        expect(t.widget<Text>(find.byKey(_matches)).data, '81 / 810 / 12 / 84 / 55');
        expect(f.outsideEscapes, 0);
        expect(f.outsideActivations, 0);
        expect(t.takeException(), isNull);
        await f.capture(t);
        print('EPISODE_SEARCH_DIRECTION_WORK chapters=$chapters arabic=$arabic typing=$typing ime=$ime external=$external frames=${f.hashes.join(',')}');
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
