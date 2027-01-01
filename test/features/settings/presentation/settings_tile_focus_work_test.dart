import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('SETTINGS_TILE_FOCUS_STOCK');
const _probe = bool.fromEnvironment('SETTINGS_TILE_FOCUS_PROBE');
const _frame = ValueKey('settings-focus-frame');
const _nested = ValueKey('settings-focus-nested-control');
const _below = ValueKey('settings-focus-below-control');
const _dialogClose = ValueKey('settings-focus-close-dialog');
const _buildMarker = 'C56_SETTINGS_TILE_BUILD';
const _edgeMarker = 'C56_SETTINGS_TILE_EDGE';

// A real virtual getter, deliberately not a plain SettingsTile. A focus
// change still needs to sample it, even without a new parent configuration.
class _VirtualTile extends SettingsTile {
  _VirtualTile({required super.key, required this.readTitle, required super.onTap})
    : super(icon: Icons.tune_rounded, title: 'Virtual');
  final String Function() readTitle;
  @override
  String get title => readTitle();
}

typedef _Appearance = ({bool light, bool reduce, double scale, bool renamed});

class _Fixture {
  _Fixture(this.tv, this.reduced) {
    appearance = ValueNotifier((
      light: !tv,
      reduce: reduced,
      scale: 1,
      renamed: false,
    ));
  }

  final bool tv;
  final bool reduced;
  late final ValueNotifier<_Appearance> appearance;
  final toggleValue = ValueNotifier(false);
  final scroll = ScrollController();
  final nestedFocus = FocusNode(debugLabel: 'Nested setting control');
  final belowFocus = FocusNode(debugLabel: 'Below setting control');
  final commands = <String>[];
  final frames = <String>[];
  final geometry = <String>[];
  final writes = <(bool, Completer<void>)>[];
  String virtualTitle = 'Virtual first';

  String get platform => tv ? 'android' : 'linux';
  String tr(String en, String ar) => tv ? ar : en;
  String get normalTitle => tr('Seek duration', 'مدة التقديم');
  String get renamedTitle => tr('Updated duration', 'مدة التقديم المحدّثة');
  String get spoken => tr('10 seconds', '10 ثوانٍ');
  String get printed => tr('10 s', '10 ث');
  String get hint => tr('Open duration options', 'فتح خيارات المدة');
  Finder row(int i) => find.byKey(ValueKey('settings-row-$i'));
  Finder tile(int i) => find.descendant(
    of: row(i), matching: find.byType(ListTile),
  );
  Finder outline(int i) => find.descendant(
    of: row(i),
    matching: find.byWidgetPredicate((widget) {
      if (widget is! AnimatedContainer) return false;
      final decoration = widget.decoration;
      final border = decoration is BoxDecoration ? decoration.border : null;
      return border is Border && border.top.width == 2;
    }),
  );

  Widget _settingsRow(int i, Widget child) =>
      KeyedSubtree(key: ValueKey('settings-row-$i'), child: child);

  Future<void> mount(WidgetTester t) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride =
        tv ? TargetPlatform.android : TargetPlatform.linux;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(1000, 440);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      appearance.dispose();
      toggleValue.dispose();
      scroll.dispose();
      nestedFocus.dispose();
      belowFocus.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
      FocusManager.instance.highlightStrategy = oldHighlight;
    });
    await t.pumpWidget(
      ValueListenableBuilder<_Appearance>(
        valueListenable: appearance,
        builder: (context, config, _) => MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: Locale(tv ? 'ar' : 'en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: (config.light
              ? AppTheme.createLightTheme(null)
              : AppTheme.createDarkTheme(null)).copyWith(
            platform: tv ? TargetPlatform.android : TargetPlatform.linux,
          ),
          builder: (context, child) => RepaintBoundary(
            key: _frame,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                navigationMode: tv ? NavigationMode.directional : NavigationMode.traditional,
                disableAnimations: config.reduce,
                textScaler: TextScaler.linear(config.scale),
              ),
              child: child!,
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: SizedBox(
                  width: 620,
                  child: FocusTraversalGroup(
                    child: SingleChildScrollView(
                      controller: scroll,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _settingsRow(0, SettingsTile(
                            icon: Icons.av_timer_rounded,
                            title: config.renamed ? renamedTitle : normalTitle,
                            subtitle: spoken,
                            displaySubtitle: printed,
                            subtitleDirection: TextDirection.ltr,
                            actionHint: hint,
                            onTap: () {
                              commands.add(config.renamed ? 'renamed' : 'dialog');
                              unawaited(showDialog<void>(
                                context: context,
                                builder: (dialog) => AlertDialog(
                                  title: Text(tr('Duration options', 'خيارات المدة')),
                                  actions: [
                                    TextButton(
                                      key: _dialogClose,
                                      onPressed: () => Navigator.of(dialog).pop(),
                                      child: Text(tr('Close', 'إغلاق')),
                                    ),
                                  ],
                                ),
                              ));
                            },
                          )),
                          _settingsRow(1, SettingsTile(
                            icon: Icons.tune_rounded,
                            title: tr('Player controls', 'أزرار المشغل'),
                            subtitle: tr('Adjust the visible playback controls.', 'تعديل أزرار التحكم الظاهرة في المشغل.'),
                            subtitleIsDescription: true,
                            grouped: true,
                            isBeta: true,
                            onTap: () => commands.add('player'),
                          )),
                          _settingsRow(2, ValueListenableBuilder<bool>(
                            valueListenable: toggleValue,
                            builder: (_, value, _) => SettingsToggleTile(
                              icon: Icons.high_quality_rounded,
                              title: tr('Hardware decoding', 'فك ترميز العتاد'),
                              subtitle: tr('Use the device decoder', 'استخدام معالج الفيديو'),
                              value: value,
                              onChanged: (next) {
                                final pending = Completer<void>();
                                writes.add((next, pending));
                                return pending.future;
                              },
                            ),
                          )),
                          _settingsRow(3, SettingsTile(
                            icon: Icons.aspect_ratio_rounded,
                            title: tr('Resize mode', 'طريقة عرض الفيديو'),
                            subtitle: tr('Fit', 'ملاءمة'),
                            onTap: () => commands.add('resize'),
                          )),
                          _settingsRow(4, SettingsTile(
                            icon: Icons.timer_outlined,
                            title: tr('Buffer depth', 'حجم المخزن المؤقت'),
                            subtitle: tr('30 seconds', '30 ثانية'),
                            onTap: () => commands.add('buffer'),
                          )),
                          _settingsRow(5, SettingsTile(
                            icon: Icons.settings,
                            title: tr('More settings', 'إعدادات أخرى'),
                            onTap: () => commands.add('parent'),
                            trailing: IconButton(
                              key: _nested,
                              focusNode: nestedFocus,
                              icon: const Icon(Icons.edit_rounded),
                              tooltip: tr('Edit', 'تعديل'),
                              onPressed: () => commands.add('nested'),
                            ),
                            below: TextButton(
                              key: _below,
                              focusNode: belowFocus,
                              onPressed: () => commands.add('below'),
                              child: Text(tr('Reset choices', 'إعادة ضبط الخيارات')),
                            ),
                          )),
                          _settingsRow(6, _VirtualTile(
                            key: const ValueKey('settings-virtual'),
                            readTitle: () => virtualTitle,
                            onTap: () => commands.add('virtual'),
                          )),
                          const SizedBox(height: 120),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    for (var i = 0; i < 7; i++) {
      expect(tile(i), findsOneWidget);
      expect(outline(i), findsOneWidget);
    }
    expect(Directionality.of(t.element(row(0))), tv ? TextDirection.rtl : TextDirection.ltr);
    expect(find.text(tr('BETA', 'تجريبي')), findsOneWidget);
    expect(find.text(printed), findsOneWidget);
    expect(t.widget<Text>(find.text(printed)).semanticsLabel, spoken);
    expect(find.descendant(
      of: row(0),
      matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.hint == hint),
    ), findsOneWidget);
  }

  bool _inside(FocusNode node, Element row) {
    var found = false;
    node.context?.visitAncestorElements((element) {
      found |= identical(element, row);
      return !found;
    });
    return found;
  }

  FocusNode rowTarget(WidgetTester t, int i) {
    final target = t.element(row(i));
    return FocusScope.of(target).descendants.singleWhere(
      (node) => !node.skipTraversal && node.canRequestFocus && _inside(node, target),
    );
  }

  bool focused(WidgetTester t, int i) {
    final node = FocusManager.instance.primaryFocus;
    return node != null && _inside(node, t.element(row(i)));
  }

  Future<void> focus(WidgetTester t, FocusNode target) async {
    target.requestFocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
    await t.pumpAndSettle();
    expect(target.hasPrimaryFocus, isTrue);
  }

  Future<void> move(WidgetTester t, bool forward) async {
    if (tv) {
      await t.sendKeyEvent(
        forward ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp,
        platform: platform,
      );
      return;
    }
    if (forward) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab, platform: platform);
      return;
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft, platform: platform);
    try {
      await t.sendKeyEvent(LogicalKeyboardKey.tab, platform: platform);
    } finally {
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: platform);
    }
  }

  Future<void> enter(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.enter, platform: platform);
  }

  double stroke(WidgetTester t, int i) {
    // Read the actual interpolated container, not just the target decoration.
    final painted = t.widget<Container>(
      find.descendant(of: outline(i), matching: find.byType(Container)).first,
    );
    return ((painted.decoration! as BoxDecoration).border! as Border)
        .top.color.a;
  }

  void sample(WidgetTester t, String stage) {
    geometry.add('$stage:${scroll.offset.toStringAsFixed(6)}:'
        '${scroll.position.maxScrollExtent.toStringAsFixed(6)}:'
        '${[for (var i = 0; i < 7; i++) (
          i, focused(t, i), t.getRect(tile(i)), stroke(t, i),
          tile(i).hitTestable().evaluate().isNotEmpty,
        )]}');
  }

  Future<void> capture(WidgetTester t, String stage) async {
    sample(t, stage);
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }

  Future<void> trace(WidgetTester t) async {
    await focus(t, rowTarget(t, 0));
    await capture(t, 'start');
    expect(stroke(t, 0), 1);
    int roots = 0, edges = 0, tiles = 0, outlines = 0;
    final oldPrint = debugPrint;
    var current = 0;
    try {
      debugPrint = (message, {wrapWidth}) {
        if (message == _buildMarker) {
          roots++;
        } else if (message == _edgeMarker) {
          edges++;
        } else {
          oldPrint(message, wrapWidth: wrapWidth);
        }
      };
      for (var step = 0; step < 32; step++) {
        final priorTiles = [for (var i = 0; i < 5; i++) t.widget<ListTile>(tile(i))];
        final priorOutlines = [for (var i = 0; i < 5; i++) t.widget<AnimatedContainer>(outline(i))];
        final forward = step % 8 < 4;
        final next = current + (forward ? 1 : -1);
        await move(t, forward);
        await t.pump();
        expect(focused(t, next), isTrue, reason: 'Physical focus step $step');
        expect(focused(t, current), isFalse);
        sample(t, '$step-first');
        if (step % 8 == 0 || step % 8 == 4) await capture(t, '$step-first-frame');
        await t.pump(const Duration(milliseconds: 75));
        sample(t, '$step-mid');
        if (step % 8 == 0 || step % 8 == 4) await capture(t, '$step-mid-frame');
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(focused(t, next), isTrue);
        expect(stroke(t, next), 1);
        expect(stroke(t, current), 0);
        expect(tile(next).hitTestable(), findsOneWidget);
        sample(t, '$step-settled');
        if (step % 8 == 0 || step % 8 == 4) await capture(t, '$step-settled-frame');
        for (var i = 0; i < 5; i++) {
          if (!identical(priorTiles[i], t.widget<ListTile>(tile(i)))) tiles++;
          if (!identical(priorOutlines[i], t.widget<AnimatedContainer>(outline(i)))) outlines++;
        }
        current = next;
        expect(t.takeException(), isNull);
      }
    } finally {
      debugPrint = oldPrint;
    }
    expect(current, 0);
    expect(tiles, _stock ? 64 : 0);
    expect(outlines, 64);
    if (_probe) {
      expect(edges, 64);
      expect(roots, _stock ? 64 : 0);
    }
    expect(commands, isEmpty);
    expect(writes, isEmpty);
    print('C56_SETTINGS_FOCUS_WORK tv=$tv reduced=$reduced roots=$roots edges=$edges tiles=$tiles outlines=$outlines');
    // Return immediately from the next row while its animation is in
    // flight; the existing focus animation and centering must retarget.
    await move(t, true);
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    expect(focused(t, 1), isTrue);
    await capture(t, 'reversal-before');
    await move(t, false);
    await t.pump();
    expect(focused(t, 0), isTrue);
    await capture(t, 'reversal-first');
    await t.pump(const Duration(milliseconds: 70));
    await capture(t, 'reversal-mid');
    await t.pumpAndSettle();
    expect(focused(t, 0), isTrue);
    expect(stroke(t, 0), 1);
    expect(stroke(t, 1), 0);
    await capture(t, 'reversal-settle');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final tv in [false, true]) {
    for (final reduced in [false, true]) {
      testWidgets('Settings actual tile focus work tv=$tv reduced=$reduced', (t) async {
        final f = _Fixture(tv, reduced);
        await f.mount(t);
        await f.trace(t);
        // The focused real ListTile still opens its dialog and returns.
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.commands, ['dialog']);
        expect(find.byKey(_dialogClose).hitTestable(), findsOneWidget);
        await t.tap(find.byKey(_dialogClose));
        await t.pumpAndSettle();
        await f.focus(t, f.rowTarget(t, 0));
        await f.capture(t, 'dialog-return');

        // Real SettingsToggleTile owns an optimistic pending write with
        // only its ListTile as a keyboard target, not a second Switch target.
        await f.focus(t, f.rowTarget(t, 2));
        final selectedSwitch = find.descendant(of: f.row(2), matching: find.byType(Switch));
        expect(t.widget<Switch>(selectedSwitch).value, isFalse);
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.writes.map((w) => w.$1), [true]);
        expect(t.widget<Switch>(selectedSwitch).value, isTrue);
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.writes, hasLength(1));
        await f.capture(t, 'toggle-held');
        f.toggleValue.value = true;
        f.writes.first.$2.complete();
        await t.pumpAndSettle();
        expect(t.widget<Switch>(selectedSwitch).value, isTrue);
        await f.capture(t, 'toggle-accepted');
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.writes.map((w) => w.$1), [true, false]);
        expect(t.widget<Switch>(selectedSwitch).value, isFalse);
        f.writes.last.$2.completeError(StateError('fixture failure'));
        await t.pumpAndSettle();
        expect(t.widget<Switch>(selectedSwitch).value, isTrue);
        expect(find.text(f.tr('Could not save. Try again.', 'تعذّر الحفظ. حاول مرة أخرى.')), findsOneWidget);
        await f.capture(t, 'toggle-rollback');

        // Nested control activates independently, and a below control
        // remains outside the passive row focus region.
        await f.focus(t, f.nestedFocus);
        expect(f.focused(t, 5), isTrue);
        expect(f.stroke(t, 5), 1);
        expect(find.byKey(_nested).hitTestable(), findsOneWidget);
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.commands, ['dialog', 'nested']);
        await f.capture(t, 'nested');
        await f.focus(t, f.belowFocus);
        expect(f.stroke(t, 5), 0);
        expect(find.byKey(_below).hitTestable(), findsOneWidget);
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.commands, ['dialog', 'nested', 'below']);
        await f.capture(t, 'below');

        f.virtualTitle = 'Virtual updated';
        expect(find.text('Virtual first'), findsOneWidget);
        await f.focus(t, f.rowTarget(t, 6));
        expect(find.text('Virtual first'), findsNothing);
        expect(find.text('Virtual updated'), findsOneWidget);
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.commands.last, 'virtual');
        await f.capture(t, 'virtual');

        // Parent, theme, sizing and reduced-motion changes must recreate
        // the current content/config and keep the real focus/action owner.
        await f.focus(t, f.rowTarget(t, 0));
        final prior = t.widget<ListTile>(f.tile(0));
        f.appearance.value = (
          light: tv, reduce: !reduced, scale: 2, renamed: true,
        );
        t.view.physicalSize = const Size(1000, 610);
        await t.pumpAndSettle();
        expect(f.focused(t, 0), isTrue);
        expect(t.widget<ListTile>(f.tile(0)), isNot(same(prior)));
        expect(find.text(f.renamedTitle), findsOneWidget);
        expect(find.text(f.normalTitle), findsNothing);
        expect(t.widget<ListTile>(f.tile(0)).subtitle, isNotNull);
        expect(t.widget<Text>(find.text(f.printed)).semanticsLabel, f.spoken);
        expect(t.widget<AnimatedContainer>(f.outline(0)).duration,
            !reduced ? Duration.zero : const Duration(milliseconds: 150));
        expect(f.stroke(t, 0), 1);
        await f.capture(t, 'updated');
        await f.enter(t);
        await t.pumpAndSettle();
        expect(f.commands.last, 'renamed');
        await t.tap(find.byKey(_dialogClose));
        await t.pumpAndSettle();
        await f.focus(t, f.rowTarget(t, 0));
        await f.capture(t, 'updated-return');
        expect(f.commands, ['dialog', 'nested', 'below', 'virtual', 'renamed']);
        expect(t.takeException(), isNull);
        final wire = [
          f.frames,
          f.geometry,
          f.commands,
          f.writes.map((w) => w.$1).toList(),
        ];
        print('C56_SETTINGS_FOCUS_WIRE tv=$tv reduced=$reduced frames=${f.frames.length} geometry=${f.geometry.length} ${sha256.convert(utf8.encode(jsonEncode(wire)))}');
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
      });
    }
  }
}
