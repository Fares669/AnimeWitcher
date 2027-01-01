import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/search/presentation/search_query_keyboard.dart';
import 'package:animewitcher/features/search/presentation/search_text_direction.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _frame = ValueKey('c55-search-keyboard-frame');
const _field = ValueKey('c55-search-keyboard-field');
const _clear = ValueKey('c55-search-keyboard-clear');
const _result = ValueKey('c55-search-keyboard-result');

List<Object> _editing(TextEditingValue value) => [
  value.text,
  value.selection.baseOffset,
  value.selection.extentOffset,
  value.selection.affinity.name,
  value.selection.isDirectional,
  value.composing.start,
  value.composing.end,
];

class _Editor {
  _Editor(this.fallback) {
    // Same production handler and editor value as the Search route. Use
    // real focus dispatch and platform edits instead of calling it directly.
    editor.onKeyEvent = (_, event) {
      final before = _editing(draft.value);
      final keyboard = HardwareKeyboard.instance;
      final modifiers = [
        keyboard.isShiftPressed,
        keyboard.isControlPressed,
        keyboard.isAltPressed,
        keyboard.isMetaPressed,
      ];
      final outcome = handleSearchQueryKey(
        event,
        value: draft.value,
        fallbackDirection: fallback,
        clearButton: clear,
        onEscape: () {
          dismissals++;
          draft.clear();
        },
        focusResults: () {
          visits++;
          result.requestFocus();
          return true;
        },
      );
      if (event is KeyDownEvent) {
        downs++;
        lastDown = outcome;
      }
      if (event is KeyRepeatEvent) repeats++;
      trace.add([
        'handler',
        event.runtimeType.toString(),
        event.logicalKey.keyId,
        modifiers,
        before,
        outcome.name,
        _editing(draft.value),
        dismissals,
        visits,
      ]);
      return outcome;
    };
  }

  final TextDirection fallback;
  final draft = TextEditingController();
  final editor = FocusNode(debugLabel: 'fixture editor');
  final clear = FocusNode(debugLabel: 'fixture Clear');
  final result = FocusNode(debugLabel: 'fixture result');
  final trace = <Object>[];
  final frameHashes = <String>[];
  int downs = 0;
  int repeats = 0;
  int dismissals = 0;
  int visits = 0;
  int clearTaps = 0;
  KeyEventResult? lastDown;

  String get focused => editor.hasPrimaryFocus
      ? 'editor'
      : clear.hasPrimaryFocus
      ? 'clear'
      : result.hasPrimaryFocus
      ? 'result'
      : 'other';

  void dispose() {
    draft.dispose();
    editor.dispose();
    clear.dispose();
    result.dispose();
  }
}

void _phase(String name, int downs) {
  debugPrintSynchronously('C55_SEARCH_DIRECTION_PHASE $name $downs');
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256.convert(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      ).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  for (final directional in [false, true]) {
    final fixtureName = directional ? 'directional' : 'desktop';
    testWidgets('Search physical query keys defer unused direction work ($fixtureName)', (t) async {
      final target = directional ? TargetPlatform.android : TargetPlatform.linux;
      final fallback = directional ? TextDirection.rtl : TextDirection.ltr;
      final platform = directional ? 'android' : 'linux';
      final oldPlatform = debugDefaultTargetPlatformOverride;
      final oldHighlight = FocusManager.instance.highlightStrategy;
      debugDefaultTargetPlatformOverride = target;
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      t.view.physicalSize = const Size(1024, 720);
      t.view.devicePixelRatio = 1;
      final fixture = _Editor(fallback);
      addTearDown(() {
        fixture.dispose();
        debugDefaultTargetPlatformOverride = oldPlatform;
        FocusManager.instance.highlightStrategy = oldHighlight;
        t.view.reset();
      });
      await t.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(directional ? 'ar' : 'en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: target),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              navigationMode: directional
                  ? NavigationMode.directional
                  : NavigationMode.traditional,
            ),
            child: child!,
          ),
        ),
        home: Scaffold(
          body: Directionality(
            textDirection: fallback,
            child: Center(
              child: SizedBox(
                width: 600,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: fixture.draft,
                      builder: (context, value, _) => AppSearchField(
                        controller: fixture.draft,
                        focusNode: fixture.editor,
                        fieldKey: _field,
                        textDirection: searchTextDirection(value.text, fallback: fallback),
                        hintText: directional ? 'البحث' : 'Search',
                        suffixIcon: IconButton(
                          key: _clear,
                          focusNode: fixture.clear,
                          onPressed: () {
                            fixture.clearTaps++;
                            fixture.draft.clear();
                            fixture.editor.requestFocus();
                          },
                          tooltip: directional ? 'مسح' : 'Clear',
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                    TextButton(
                      key: _result,
                      focusNode: fixture.result,
                      onPressed: () {},
                      child: Text(directional ? 'نتيجة محلية' : 'Local result'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ));

      Future<void> frames([int count = 2]) async {
        for (var i = 0; i < count; i++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        expect(t.takeException(), isNull);
      }

      void snapshot(String name) {
        fixture.trace.add([
          name,
          _editing(fixture.draft.value),
          fixture.focused,
          fixture.dismissals,
          fixture.visits,
          fixture.clearTaps,
          t.widget<AppSearchField>(find.byType(AppSearchField)).textDirection!.name,
        ]);
      }

      Future<void> capture(String name) async {
        await frames();
        snapshot(name);
        final hash = await _pixels(t);
        fixture.frameHashes.add(hash);
        fixture.trace.add([name, hash]);
      }

      final field = find.byKey(_field);
      Future<void> focusEditor() async {
        if (!fixture.editor.hasPrimaryFocus) {
          fixture.editor.requestFocus();
          await frames();
          await t.showKeyboard(field);
          await frames();
        }
        expect(fixture.editor.hasPrimaryFocus, isTrue);
      }

      var retainedPlatformAffinities = 0;
      Future<void> edit(
        String text, {
        TextSelection? selection,
        TextRange composing = TextRange.empty,
      }) async {
        await focusEditor();
        final value = TextEditingValue(
          text: text,
          selection: selection ?? TextSelection.collapsed(offset: text.length),
          composing: composing,
        );
        // This is the platform text-input channel, also used by the IME.
        // Reopen its connection if an ignored key was handled by the editor.
        await t.showKeyboard(field);
        // EditableText.updateEditingValue deliberately preserves the local
        // visual affinity when the platform resends the same text and
        // selection start/collapsed state. This matters after a desktop
        // arrow collapses a bidi selection to an upstream caret. Assert
        // the exact framework-normalized value, not a discarded affinity.
        final previous = fixture.draft.value;
        final retainsAffinity =
            value.text == previous.text &&
            value.selection.isCollapsed == previous.selection.isCollapsed &&
            value.selection.start == previous.selection.start &&
            value.selection.affinity != previous.selection.affinity;
        final expected = retainsAffinity
            ? value.copyWith(
                selection: value.selection.copyWith(
                  affinity: previous.selection.affinity,
                ),
              )
            : value;
        t.testTextInput.updateEditingValue(value);
        await frames();
        expect(fixture.draft.value, expected);
        if (retainsAffinity) retainedPlatformAffinities++;
        snapshot('platform-edit');
      }

      Future<void> stroke(
        LogicalKeyboardKey key, {
        KeyEventResult expected = KeyEventResult.ignored,
      }) async {
        expect(fixture.editor.hasPrimaryFocus, isTrue);
        final before = fixture.downs;
        snapshot('before-key');
        await t.sendKeyEvent(key, platform: platform);
        await frames();
        expect(fixture.downs, before + 1);
        expect(fixture.lastDown, expected);
        snapshot('after-key');
      }

      await frames();
      await t.tap(field);
      await frames();
      await t.showKeyboard(field);
      await frames();
      expect(fixture.editor.hasPrimaryFocus, isTrue);
      final seed = directional
          ? '٢٠٢٤ / رحلة الأنمي الطويلة Frieren'
          : '2024 / Frieren and the long رحلة';
      final end = directional ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight;
      await edit(seed);
      await capture('initial');
      expect(fixture.downs, 0);
      _phase('$fixtureName-initial', fixture.downs);

      // Ordinary physical typing and deletion with platform text edits,
      // including neutral prefixes and mixed-script titles.
      for (var i = 0; i < 20; i++) {
        await edit(seed);
        await stroke(LogicalKeyboardKey.keyA);
        await edit('$seed a');
        await stroke(LogicalKeyboardKey.backspace);
        await edit(seed);
      }
      await capture('typed');

      // Move the actual caret from interior positions. A directional
      // platform may independently traverse focus; never let a later
      // scripted key target a different control than the Search editor.
      var caretMoves = 0;
      for (var i = 0; i < 18; i++) {
        final index = 8 + i % 8;
        await edit(seed, selection: TextSelection.collapsed(offset: index));
        final before = fixture.draft.selection;
        await stroke(i.isEven ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight);
        if (fixture.draft.selection != before) caretMoves++;
        expect(fixture.dismissals, 0);
        expect(fixture.visits, 0);
      }
      if (!directional) expect(caretMoves, greaterThan(0));
      await focusEditor();
      await capture('caret');

      for (var i = 0; i < 6; i++) {
        await edit(seed, selection: TextSelection(
          baseOffset: seed.length - 3,
          extentOffset: seed.length,
        ));
        await stroke(end);
      }
      await focusEditor();
      await capture('selection');

      // Modifier keys and modified horizontal arrows do not navigate to
      // Clear even with a collapsed caret at the end.
      for (final modifier in [
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.metaLeft,
      ]) {
        await edit(seed);
        final before = fixture.downs;
        await t.sendKeyDownEvent(modifier, platform: platform);
        await frames();
        try {
          expect(fixture.downs, before + 1);
          expect(fixture.lastDown, KeyEventResult.ignored);
          final keyboard = HardwareKeyboard.instance;
          expect([
            keyboard.isShiftPressed,
            keyboard.isControlPressed,
            keyboard.isAltPressed,
            keyboard.isMetaPressed,
          ], contains(true));
          snapshot('modifier-down');
          await stroke(end);
        } finally {
          await t.sendKeyUpEvent(modifier, platform: platform);
          await frames();
          snapshot('modifier-up');
        }
      }
      await focusEditor();
      await capture('modifiers');

      // The original helper accepts only KeyDownEvent, not held-key repeats.
      await edit(seed, selection: const TextSelection.collapsed(offset: 12));
      final beforeRepeat = fixture.downs;
      await t.sendKeyDownEvent(LogicalKeyboardKey.keyB, platform: platform);
      await frames();
      try {
        expect(fixture.downs, beforeRepeat + 1);
        final repeated = fixture.repeats;
        for (var i = 0; i < 3; i++) {
          await t.sendKeyRepeatEvent(LogicalKeyboardKey.keyB, platform: platform);
          await frames();
          snapshot('repeat');
        }
        expect(fixture.downs, beforeRepeat + 1);
        expect(fixture.repeats, repeated + 3);
        expect(fixture.lastDown, KeyEventResult.ignored);
      } finally {
        await t.sendKeyUpEvent(LogicalKeyboardKey.keyB, platform: platform);
        await frames();
      }
      expect(fixture.downs, greaterThanOrEqualTo(70));
      expect((fixture.dismissals, fixture.visits, fixture.clearTaps), (0, 0, 0));
      await capture('blocked-complete');
      if (!directional) expect(retainedPlatformAffinities, greaterThan(0));
      _phase('$fixtureName-blocked', fixture.downs);

      // Every composing event sees a live valid IME range, even if the
      // platform editor itself changed the previous range.
      final beforeIme = fixture.downs;
      for (final key in [
        LogicalKeyboardKey.escape,
        end,
        LogicalKeyboardKey.arrowDown,
      ]) {
        await edit('候補', composing: const TextRange(start: 0, end: 2));
        await stroke(key);
      }
      expect(fixture.downs, beforeIme + 3);
      expect((fixture.dismissals, fixture.visits, fixture.clearTaps), (0, 0, 0));
      await capture('ime');
      _phase('$fixtureName-ime', fixture.downs);

      // Genuine end-arrow navigation still uses the first Unicode letter,
      // neutral fallback and explicit direction marks, not the app language.
      final beforeControls = fixture.downs;
      for (final (text, direction) in [
        ('٢٠٢٤ / Frieren رحلة', TextDirection.ltr),
        ('(2024) رحلة Frieren', TextDirection.rtl),
        (' (١٢٣)؟ ', fallback),
        ('\u200f 123 Frieren', TextDirection.rtl),
        ('\u200e ١٢٣ رحلة', TextDirection.ltr),
      ]) {
        await edit(text);
        expect(t.widget<AppSearchField>(find.byType(AppSearchField)).textDirection, direction);
        await stroke(
          direction == TextDirection.rtl ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight,
          expected: KeyEventResult.handled,
        );
        expect(fixture.clear.hasPrimaryFocus, isTrue);
        await capture('clear-end-${direction.name}');
      }

      // Opposite physical arrow and unavailable Clear stay with the
      // framework's editor/focus behavior; no shortcut is consumed.
      await edit('Anime');
      await stroke(LogicalKeyboardKey.arrowLeft);
      await edit('Anime');
      fixture.clear.canRequestFocus = false;
      try {
        await stroke(LogicalKeyboardKey.arrowRight);
      } finally {
        fixture.clear.canRequestFocus = true;
      }
      expect(fixture.downs, beforeControls + 7);
      await capture('eligible-controls');
      _phase('$fixtureName-eligible', fixture.downs);

      final beforeNav = fixture.downs;
      await edit(seed);
      await stroke(LogicalKeyboardKey.arrowDown, expected: KeyEventResult.handled);
      expect(fixture.result.hasPrimaryFocus, isTrue);
      expect(fixture.visits, 1);
      await capture('down-result');
      await edit(seed);
      await stroke(LogicalKeyboardKey.escape, expected: KeyEventResult.handled);
      expect(fixture.dismissals, 1);
      expect(fixture.draft.text, isEmpty);
      await capture('escape-dismiss');
      await focusEditor();
      await stroke(LogicalKeyboardKey.escape);
      expect(fixture.dismissals, 1);
      expect(fixture.visits, 1);
      expect(fixture.downs, beforeNav + 3);
      await capture('empty-escape');
      _phase('$fixtureName-navigation', fixture.downs);

      final hash = sha256.convert(utf8.encode(jsonEncode(fixture.trace)));
      debugPrintSynchronously(
        'C55_SEARCH_DIRECTION_WIRE $fixtureName ${fixture.trace.length} '
        '${fixture.frameHashes.length} $hash',
      );
      await t.pumpWidget(const SizedBox.shrink());
      await frames();
    });
  }
}
