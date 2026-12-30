import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('PLAYER_CONTROLS_ROW_BASELINE');
const _frame = ValueKey('player-controls-row-work-frame');
const _lock = 'زر القفل';
const _seek = 'الإرجاع والتقديم';
const _neighbor = 'الحلقة السابقة والتالية';
const _lockKey = 'player_show_lock';
const _seekKey = 'player_show_seek_buttons';
const _neighborKey = 'player_show_episode_nav';
const _saving = 'جارٍ الحفظ…';
const _failed = 'تعذّر الحفظ. حاول مرة أخرى.';
const _close = 'إغلاق';
const _opener = 'فتح إعدادات التحكم';
const _cover = 'صفحة أخرى';
final _dialog = find.byType(AlertDialog);
Finder _tile(String label) => find.descendant(
  of: _dialog,
  matching: find.widgetWithText(SwitchListTile, label),
);
Finder _status(String label, String status) => find.descendant(
  of: _tile(label), matching: find.text(status),
);
Finder get _closeButton => find.descendant(
  of: _dialog, matching: find.widgetWithText(TextButton, _close),
);

/// Only the final storage layer is held. The production settings notifier,
/// repository, route, switches, focus and save callbacks are all exercised.
class _Store extends MemoryStorageService {
  final writes = <(String, dynamic)>[];
  final gates = <String, Completer<void>>{};

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    writes.add((key, value));
    await gates[key]?.future;
    settings[key] = value;
  }

  void hold(String key) {
    expect(gates.containsKey(key), isFalse);
    gates[key] = Completer<void>();
  }

  void release(String key, {bool fail = false}) {
    final gate = gates.remove(key)!;
    if (fail) {
      gate.completeError(StateError('fixture write refused'));
    } else {
      gate.complete();
    }
  }
}

class _Mount {
  final store = _Store();
  final navigator = GlobalKey<NavigatorState>();
  late final ProviderContainer container;

  Future<void> open(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(900, 1200);
    t.view.devicePixelRatio = 1;
    container = ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(store),
    ]);
    addTearDown(() {
      for (final gate in store.gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      container.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.runAsync(() => container.read(playerSettingsProvider.future));
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        navigatorKey: navigator,
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(navigationMode: NavigationMode.traditional),
            child: child!,
          ),
        ),
        home: Consumer(builder: (context, ref, _) => Scaffold(
          body: Center(child: TextButton(
            onPressed: () => showPlayerControlsDialog(context, ref),
            child: const Text(_opener),
          )),
        )),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text(_opener));
    await t.pumpAndSettle();
    expect(_dialog, findsOneWidget);
    expect(find.descendant(of: _dialog, matching: find.byType(SwitchListTile)), findsNWidgets(9));
    expect(Directionality.of(t.element(_dialog)), TextDirection.rtl);
    expect(store.writes, isEmpty);
  }

  SwitchListTile tile(WidgetTester t, String label) => t.widget<SwitchListTile>(_tile(label));

  bool canClose(WidgetTester t) => t.widget<TextButton>(_closeButton).onPressed != null;

  Future<void> tap(WidgetTester t, String label) async {
    expect(_tile(label).hitTestable(), findsOneWidget);
    await t.tap(find.text(label).hitTestable());
    await t.pumpAndSettle();
  }
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

class _Trace {
  _Trace(WidgetTester t)
    : alert = t.element(_dialog),
      tiles = find.descendant(of: _dialog, matching: find.byType(SwitchListTile)).evaluate().toList();

  final Element alert;
  final List<Element> tiles;
  final samples = <(int, List<int>)>[];

  Future<void> step(
    WidgetTester t,
    String target, {
    required bool shellEdge,
    required Future<void> Function() action,
  }) async {
    final targetElement = t.element(_tile(target));
    expect(tiles, contains(targetElement));
    var shell = 0;
    final counts = List<int>.filled(tiles.length, 0);
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      old?.call(element, builtOnce);
      if (identical(element, alert)) shell++;
      final index = tiles.indexOf(element);
      if (index >= 0) counts[index]++;
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = old;
    }
    expect(t.element(_dialog), same(alert));
    expect(find.descendant(of: _dialog, matching: find.byType(SwitchListTile)).evaluate(), unorderedEquals(tiles));
    samples.add((shell, counts));
    expect(shell, _stock || shellEdge ? 1 : 0);
    expect(counts, [for (final tile in tiles) _stock || identical(tile, targetElement) ? 1 : 0]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('player control writes rebuild their row not the other switches', (t) async {
    final h = _Mount();
    await h.open(t);
    final route = ModalRoute.of(t.element(_dialog));
    final trace = _Trace(t);
    final frames = <String>[await _pixels(t)];
    final staleClose = t.widget<TextButton>(_closeButton).onPressed!;
    expect(h.canClose(t), isTrue);

    var lockValue = true;
    var seekValue = true;
    final submitted = <(String, dynamic)>[];
    for (var round = 0; round < 3; round++) {
      h.store.hold(_lockKey);
      h.store.hold(_seekKey);
      final nextLock = !lockValue;
      final nextSeek = !seekValue;
      final staleLock = h.tile(t, _lock).onChanged!;
      final staleSeek = h.tile(t, _seek).onChanged!;

      await trace.step(t, _lock, shellEdge: true, action: () => h.tap(t, _lock));
      submitted.add((_lockKey, nextLock));
      expect(h.store.writes, submitted);
      expect(h.tile(t, _lock).value, nextLock);
      expect(h.tile(t, _lock).onChanged, isNull);
      expect(_status(_lock, _saving), findsOneWidget);
      expect(h.tile(t, _seek).onChanged, isNotNull);
      expect(h.canClose(t), isFalse);
      frames.add(await _pixels(t));

      // A retained old callback is still checked synchronously against the
      // admitted write, even before another dialog configuration is built.
      staleLock(nextLock);
      staleClose();
      await t.pumpAndSettle();
      expect(h.store.writes, submitted);
      expect(ModalRoute.of(t.element(_dialog)), same(route));

      await trace.step(t, _seek, shellEdge: false, action: () => h.tap(t, _seek));
      submitted.add((_seekKey, nextSeek));
      expect(h.store.writes, submitted);
      expect(h.tile(t, _seek).value, nextSeek);
      expect(h.tile(t, _seek).onChanged, isNull);
      expect(_status(_seek, _saving), findsOneWidget);
      expect(_status(_lock, _saving), findsOneWidget);
      expect(h.canClose(t), isFalse);
      frames.add(await _pixels(t));

      staleSeek(nextSeek);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(h.store.writes, submitted);
      expect(ModalRoute.of(t.element(_dialog)), same(route));

      // Hold an actual unrelated row's focus while the two writes settle.
      final focus = Focus.of(t.element(find.text(_neighbor)));
      expect(focus.context!.findAncestorWidgetOfExactType<SwitchListTile>(), isNotNull);
      focus.requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(focus));

      await trace.step(t, _seek, shellEdge: false, action: () async {
        h.store.release(_seekKey);
        await t.pumpAndSettle();
      });
      seekValue = nextSeek;
      expect(h.tile(t, _seek).value, seekValue);
      expect(h.tile(t, _seek).onChanged, isNotNull);
      expect(_status(_seek, _saving), findsNothing);
      expect(_status(_lock, _saving), findsOneWidget);
      expect(h.canClose(t), isFalse);
      expect(FocusManager.instance.primaryFocus, same(focus));
      frames.add(await _pixels(t));

      final refused = round == 1;
      await trace.step(t, _lock, shellEdge: true, action: () async {
        h.store.release(_lockKey, fail: refused);
        await t.pumpAndSettle();
      });
      if (!refused) lockValue = nextLock;
      expect(h.tile(t, _lock).value, lockValue);
      expect(h.tile(t, _lock).onChanged, isNotNull);
      expect(_status(_lock, _saving), findsNothing);
      expect(_status(_lock, _failed), refused ? findsOneWidget : findsNothing);
      expect(_status(_seek, _failed), findsNothing);
      expect(h.canClose(t), isTrue);
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(h.tile(t, _neighbor).value, isTrue);
      expect(h.store.writes, submitted);
      final saved = h.container.read(playerSettingsProvider).requireValue;
      expect(saved.showLock, lockValue);
      expect(saved.showSeekButtons, seekValue);
      expect(saved.showEpisodeNav, isTrue);
      frames.add(await _pixels(t));
    }
    debugPrint('PLAYER_CONTROLS_ROW_WORK shell/tiles=${trace.samples}');
    debugPrint('PLAYER_CONTROLS_ROW_FRAMES ${frames.join(",")}');
    expect(trace.samples, hasLength(12));
    expect(frames, hasLength(13));
    expect(h.store.writes.where((entry) => entry.$1 == _neighborKey), isEmpty);
    await t.tap(find.text(_close).hitTestable());
    await t.pumpAndSettle();
    expect(_dialog, findsNothing);
  });

  testWidgets('covered or retired player control callbacks cannot write or dismiss another route', (t) async {
    final h = _Mount();
    await h.open(t);
    final oldClose = t.widget<TextButton>(_closeButton).onPressed!;
    final oldNeighbor = h.tile(t, _neighbor).onChanged!;
    h.store.hold(_lockKey);
    await h.tap(t, _lock);
    expect(h.canClose(t), isFalse);
    unawaited(h.navigator.currentState!.push<void>(MaterialPageRoute(
      builder: (_) => const Scaffold(body: Center(child: Text(_cover))),
    )));
    await t.pumpAndSettle();
    expect(find.text(_cover), findsOneWidget);
    oldClose();
    oldNeighbor(false);
    h.store.release(_lockKey);
    await t.pumpAndSettle();
    expect(find.text(_cover), findsOneWidget);
    expect(h.store.writes, [(_lockKey, false)]);
    h.navigator.currentState!.pop();
    await t.pumpAndSettle();
    expect(_dialog, findsOneWidget);
    expect(h.tile(t, _lock).value, isFalse);
    expect(h.canClose(t), isTrue);

    // Force-remove the owner while a different admitted write is outstanding.
    // Its eventual completion must not notify disposed row listenables or
    // pop the originating page underneath the dialog.
    h.store.hold(_seekKey);
    await h.tap(t, _seek);
    final owner = ModalRoute.of(t.element(_dialog))!;
    h.navigator.currentState!.removeRoute(owner);
    await t.pumpAndSettle();
    h.store.release(_seekKey);
    oldNeighbor(false);
    oldClose();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(_dialog, findsNothing);
    expect(find.text(_opener), findsOneWidget);
    expect(h.store.writes, [(_lockKey, false), (_seekKey, false)]);
  });
}
