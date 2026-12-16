import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

// No player, image loader or external provider is contacted. Settings render
// their normal sections and talk to real notifiers through a memory store.
const _decode = 'فك ترميز العتاد';
const _segments = 'تخطي المقدمة والنهاية';
const _opening = 'تخطي المقدمة تلقائيًا';
const _ending = 'تخطي النهاية تلقائيًا';
const _next = 'تحضير الحلقة التالية';
const _posters = 'بوسترات بجودة عالية';
const _stills = 'صور الحلقات';
const _fallback = 'البحث عن البوسترات من مصدر آخر';
const _source = 'الاختيار التلقائي للسيرفر';
const _error = 'تعذّر الحفظ. حاول مرة أخرى.';
const _saving = 'جارٍ الحفظ…';
const _frame = ValueKey('toggle-fixture');
const _decodingKey = 'player_hw_dec';
const _openingKey = 'player_auto_skip_intro';
const _endingKey = 'player_auto_skip_credits';
const _segmentsKey = 'player_skip_segments';
const _nextKey = 'player_prefetch_next_episode';
const _sourceKey = 'stream_source_auto_select';
const _posterKey = 'high';
const _stillKey = 'stills';
const _fallbackKey = 'fallback';

class _LocalPrefs extends MemoryStorageService {
  final writes = <(String, bool)>[];
  final gates = <String, Completer<void>>{};

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    writes.add((key, value as bool));
    await gates[key]?.future;
    settings[key] = value;
  }

  @override
  bool isHighQualityPostersEnabled() => settings[_posterKey] != false;
  @override
  bool isEpisodeImagesFromAniZipEnabled() => settings[_stillKey] != false;
  @override
  bool isArtworkFallbackEnabled() => settings[_fallbackKey] == true;
  @override
  Future<void> setHighQualityPostersEnabled(bool value) =>
      setPlayerSetting(_posterKey, value);
  @override
  Future<void> setEpisodeImagesFromAniZipEnabled(bool value) =>
      setPlayerSetting(_stillKey, value);
  @override
  Future<void> setArtworkFallbackEnabled(bool value) {
    // This fixture can only turn fallback off, never run a network probe.
    if (value) throw StateError('Only disabling is available offline');
    return setPlayerSetting(_fallbackKey, value);
  }

  void hold(String key) => gates[key] = Completer<void>();
  void release(String key, {bool fail = false}) {
    final gate = gates.remove(key)!;
    if (fail) {
      gate.completeError(StateError('fixture-store-unavailable'));
    } else {
      gate.complete();
    }
  }
}

Finder _row(String name) => find.widgetWithText(SettingsTile, name);
Finder _flip(String name) =>
    find.descendant(of: _row(name), matching: find.byType(Switch));
Switch _switch(WidgetTester t, String name) => t.widget<Switch>(_flip(name));

Future<(_LocalPrefs, ProviderContainer)> _open(
  WidgetTester t, {
  SettingsSection section = SettingsSection.player,
  Map<String, bool> initial = const {},
  double scale = 1,
  Size size = const Size(390, 844),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final prefs = _LocalPrefs()..settings.addAll(initial);
  final quality = highQualityArtwork.value;
  final fallback = artworkFallbackEnabled.value;
  final cache = PaintingBinding.instance.imageCache;
  final bytes = cache.maximumSizeBytes;
  final count = cache.maximumSize;
  addTearDown(() {
    highQualityArtwork.value = quality;
    artworkFallbackEnabled.value = fallback;
    cache.maximumSizeBytes = bytes;
    cache.maximumSize = count;
  });
  final container = ProviderContainer(
    overrides: [storageServiceProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(context, ref, section),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return (prefs, container);
}

Future<void> _reveal(WidgetTester t, String name) async {
  await t.ensureVisible(_row(name));
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String name, {bool label = false}) async {
  await _reveal(t, name);
  await t.tap((label ? find.text(name) : _flip(name)).hitTestable());
  await t.pumpAndSettle();
}

bool _focused(String name) {
  final row = _row(name).evaluate().single;
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((el) {
    found = found || el == row;
    return !found;
  });
  return found;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);
  testWidgets(
    'Hardware decoding speaks the Arabic name with its actual state',
    (t) async {
      final (prefs, _) = await _open(t);
      await _reveal(t, _decode);
      final data = t.getSemantics(_flip(_decode)).getSemanticsData();
      expect(data.label, contains(_decode));
      expect(data.flagsCollection.isToggled, ui.Tristate.isTrue);
      expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      await _tap(t, _decode, label: true);
      expect(prefs.writes, [(_decodingKey, false)]);
      expect(
        t
            .getSemantics(_flip(_decode))
            .getSemanticsData()
            .flagsCollection
            .isToggled,
        ui.Tristate.isFalse,
      );
    },
  );
  testWidgets(
    'Keyboard navigation reaches the next player preference in one Tab',
    (t) async {
      await _open(t);
      await _reveal(t, _decode);
      final tile = find
          .descendant(of: _row(_decode), matching: find.byType(InkWell))
          .first;
      final focus = Focus.of(
        t.element(find.descendant(of: tile, matching: find.byType(Text)).first),
      );
      focus.requestFocus();
      await t.pumpAndSettle();
      expect(_focused(_decode), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(_focused('عمق التخزين المؤقت'), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(_focused(_segments), isTrue);
    },
  );
  testWidgets(
    'Row tap and Switch activation in one frame share one decoder write',
    (t) async {
      final (prefs, _) = await _open(t);
      await _reveal(t, _decode);
      prefs.hold(_decodingKey);
      await t.tap(find.text(_decode).hitTestable());
      await t.tap(_flip(_decode).hitTestable());
      await t.pump();
      prefs.release(_decodingKey);
      await t.pumpAndSettle();
      expect(prefs.writes, [(_decodingKey, false)]);
      expect(_switch(t, _decode).value, isFalse);
    },
  );
  testWidgets('Pending skip master is not mistaken for a disabled feature', (
    t,
  ) async {
    final (prefs, _) = await _open(t);
    prefs.hold(_segmentsKey);
    await _tap(t, _segments);
    await captureArabicSurface(t, _frame, 'settings-master-pending');
    final pending = find.text(_saving).evaluate().length;
    final enabled = _switch(t, _segments).onChanged != null;
    final visible = _row(_opening).evaluate().isNotEmpty;
    prefs.release(_segmentsKey);
    await t.pumpAndSettle();
    expect((pending, enabled, visible), (1, false, true));
    expect(_row(_opening), findsNothing);
    expect(_row(_ending), findsNothing);
  });
  testWidgets(
    'Rejected skip toggle leaves the two child choices intact for retry',
    (t) async {
      final (prefs, _) = await _open(t, initial: {_openingKey: true});
      prefs.hold(_segmentsKey);
      await _tap(t, _segments);
      prefs.release(_segmentsKey, fail: true);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(_switch(t, _opening).value, isTrue);
      expect(_switch(t, _ending).value, isFalse);
      expect(find.text(_error), findsOneWidget);
      expect(find.textContaining('fixture-store'), findsNothing);
      await _tap(t, _segments, label: true);
      expect(find.text(_error), findsNothing);
      expect(_row(_opening), findsNothing);
      await _tap(t, _segments);
      expect(_switch(t, _opening).value, isTrue);
      expect(_switch(t, _ending).value, isFalse);
    },
  );
  testWidgets(
    'A retained opening callback cannot modify the collapsed section',
    (t) async {
      final (prefs, _) = await _open(t);
      final stale = _switch(t, _opening).onChanged!;
      await _tap(t, _segments, label: true);
      expect(_row(_opening), findsNothing);
      stale(true);
      await t.pumpAndSettle();
      expect(prefs.writes, [(_segmentsKey, false)]);
    },
  );
  testWidgets(
    'Independent opening and credits edits finish out of order without cross-talk',
    (t) async {
      final (prefs, _) = await _open(t);
      prefs.hold(_openingKey);
      await _tap(t, _opening);
      await _tap(t, _ending);
      expect(prefs.settings[_endingKey], isTrue);
      prefs.release(_openingKey);
      await t.pumpAndSettle();
      expect(_switch(t, _opening).value, isTrue);
      expect(_switch(t, _ending).value, isTrue);
      expect(prefs.writes, [(_openingKey, true), (_endingKey, true)]);
    },
  );
  testWidgets(
    'Retained next-episode event does not rewrite a value already saved',
    (t) async {
      final (prefs, _) = await _open(t);
      final command = _switch(t, _next).onChanged!;
      await _tap(t, _next);
      command(false);
      await t.pumpAndSettle();
      expect(prefs.writes, [(_nextKey, false)]);
    },
  );
  testWidgets(
    'A covered settings route cannot receive a queued prefetch toggle',
    (t) async {
      final (prefs, _) = await _open(t);
      final command = _switch(t, _next).onChanged!;
      final nav = Navigator.of(t.element(_row(_next)));
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('واجهة أخرى')),
        ),
      );
      await t.pumpAndSettle();
      command(false);
      await t.pumpAndSettle();
      expect(prefs.writes, isEmpty);
      expect(find.text('واجهة أخرى'), findsOneWidget);
    },
  );
  testWidgets(
    'Late write failure after leaving a player pane raises no exception',
    (t) async {
      final (prefs, _) = await _open(t);
      prefs.hold(_nextKey);
      await _tap(t, _next);
      await t.pumpWidget(const SizedBox.shrink());
      prefs.release(_nextKey, fail: true);
      await t.pump();
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Rapid automatic-source key repeats never enqueue identical changes',
    (t) async {
      final (prefs, _) = await _open(t, section: SettingsSection.sources);
      prefs.hold(_sourceKey);
      final command = _switch(t, _source).onChanged!;
      command(true);
      command(true);
      command(true);
      await t.pump();
      prefs.release(_sourceKey);
      await t.pumpAndSettle();
      expect(prefs.writes, [(_sourceKey, true)]);
      expect(
        find.byKey(const ValueKey('settings-quality-priority')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-server-priority')),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'A rejected poster change restores the artwork cache profile and toggle',
    (t) async {
      final (prefs, container) = await _open(
        t,
        section: SettingsSection.images,
      );
      prefs.hold(_posterKey);
      await _tap(t, _posters);
      expect(highQualityArtwork.value, isFalse);
      prefs.release(_posterKey, fail: true);
      await t.pumpAndSettle();
      await captureArabicSurface(t, _frame, 'settings-poster-retry');
      expect(t.takeException(), isNull);
      expect(
        container.read(animeDataSourceSettingsProvider).highQualityPosters,
        isTrue,
      );
      expect(highQualityArtwork.value, isTrue);
      expect(_switch(t, _posters).value, isTrue);
      expect(find.text(_error), findsOneWidget);
      await _tap(t, _posters);
      expect(highQualityArtwork.value, isFalse);
      expect(prefs.isHighQualityPostersEnabled(), isFalse);
      expect(find.text(_error), findsNothing);
    },
  );
  testWidgets(
    'A rejected episode-image preference does not roll back a successful poster edit',
    (t) async {
      final (prefs, container) = await _open(
        t,
        section: SettingsSection.images,
      );
      prefs.hold(_stillKey);
      await _tap(t, _stills, label: true);
      await _tap(t, _posters);
      prefs.release(_stillKey, fail: true);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final state = container.read(animeDataSourceSettingsProvider);
      expect(state.episodeImagesFromAniZip, isTrue);
      expect(state.highQualityPosters, isFalse);
      expect(
        find.descendant(of: _row(_stills), matching: find.text(_error)),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'Turning alternative artwork off restores its live flag if storage rejects it',
    (t) async {
      final (prefs, container) = await _open(
        t,
        section: SettingsSection.images,
        initial: {_fallbackKey: true},
      );
      prefs.hold(_fallbackKey);
      await _tap(t, _fallback);
      expect(artworkFallbackEnabled.value, isFalse);
      prefs.release(_fallbackKey, fail: true);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(artworkFallbackEnabled.value, isTrue);
      expect(
        container.read(animeDataSourceSettingsProvider).artworkFallback,
        isTrue,
      );
      expect(find.text(_error), findsOneWidget);
    },
  );
  testWidgets(
    'Refreshing the settings repository can reread poster preference changes',
    (t) async {
      final (prefs, container) = await _open(
        t,
        section: SettingsSection.images,
      );
      prefs.settings[_posterKey] = false;
      container.invalidate(settingsRepositoryProvider);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(_switch(t, _posters).value, isFalse);
      expect(highQualityArtwork.value, isFalse);
      expect(prefs.writes, isEmpty);
    },
  );
  testWidgets(
    'An image switch stays reachable at large text on a compact phone',
    (t) async {
      final (prefs, _) = await _open(
        t,
        section: SettingsSection.images,
        size: const Size(320, 540),
        scale: 2.25,
      );
      await _tap(t, _posters);
      expect(prefs.writes, [(_posterKey, false)]);
      expect(_switch(t, _posters).value, isFalse);
      expect(t.getSize(_flip(_posters)).shortestSide, greaterThanOrEqualTo(44));
      expect(t.takeException(), isNull);
    },
  );
}
