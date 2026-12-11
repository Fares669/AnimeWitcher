import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

// Keep the production settings section, dialog, notifier and repository;
// substitute only the final storage layer. No player or external app is opened.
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

  void hold(String id) {
    gates[id] = Completer<void>();
  }

  void release(String id, {bool fail = false}) {
    final gate = gates.remove(id)!;
    if (fail) {
      gate.completeError(StateError('private-fixture-value'));
    } else {
      gate.complete();
    }
  }
}

const _image = ValueKey('settings-choice-frame');
const _player = 'المشغل الافتراضي';
const _filler = 'تخطي حلقات الفلر';
const _controls = 'عناصر تحكم المشغل';
const _resize = 'وضع تغيير الحجم الافتراضي';
const _skip = 'تخطيها';
const _skipTitle = 'تنبيهي مع زر تخطي';
const _internal = 'مشغل داخلي (media_kit)';
const _lock = 'زر القفل';
const _seek = 'الإرجاع والتقديم';
const _problem = 'تعذّر الحفظ. حاول مرة أخرى.';
const _filterKey = 'player_filler_behaviour';
const _playerKey = 'player_preferred';
const _lockKey = 'player_show_lock';
const _seekKey = 'player_show_seek_buttons';
const _resizeKey = 'player_default_resize';
final _dialog = find.byType(AlertDialog);
Finder _inside(Finder f) => find.descendant(of: _dialog, matching: f);
Finder _label(String text) => _inside(find.text(text));

Future<_Store> _open(
  WidgetTester t,
  String name, {
  Size size = const Size(390, 844),
  double scale = 1,
  String? external,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final store = _Store();
  if (external != null) store.settings[_playerKey] = external;
  await t.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(store)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: defaultTargetPlatform),
        builder: (context, child) => RepaintBoundary(
          key: _image,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(
                context,
                ref,
                SettingsSection.player,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  final row = find.widgetWithText(SettingsTile, name).first;
  await t.ensureVisible(row);
  await t.pumpAndSettle();
  await t.tap(row.hitTestable());
  await t.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  expect(store.writes, isEmpty);
  return store;
}

Future<void> _choose(WidgetTester t, String name) async {
  final text = _label(name);
  await t.ensureVisible(text);
  await t.pump();
  await t.tap(text.hitTestable());
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);
  void phone(String name, WidgetTesterCallback body) {
    testWidgets(
      name,
      body,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  phone(
    'Filler on a compact phone can scroll to skip at enlarged Arabic type',
    (t) async {
      final store = await _open(
        t,
        _filler,
        size: const Size(320, 530),
        scale: 1.75,
      );
      await captureArabicSurface(t, _image, 'settings-filler-rtl');
      await _choose(t, _skip);
      await t.pumpAndSettle();
      expect(store.writes, [(_filterKey, 'skip')]);
      expect(_dialog, findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  phone(
    'Selected filler behavior has its own Arabic label and checked semantics',
    (t) async {
      await _open(t, _filler);
      final s = t.getSemantics(_label(_skipTitle)).getSemanticsData();
      expect(s.label, contains(_skipTitle));
      expect(s.flagsCollection.isChecked, ui.CheckedState.isTrue);
      expect(s.hasAction(ui.SemanticsAction.tap), isTrue);
    },
  );
  phone('Playback app label announces the correct radio state', (t) async {
    await _open(t, _player, external: 'vlc');
    final vlc = t.getSemantics(_label('VLC')).getSemanticsData();
    expect(vlc.label, contains('VLC'));
    expect(vlc.flagsCollection.isChecked, ui.CheckedState.isTrue);
    expect(
      t
          .getSemantics(_label(_internal))
          .getSemanticsData()
          .flagsCollection
          .isChecked,
      ui.CheckedState.isFalse,
    );
  });
  phone('A default app can be cleared back to the built-in player', (t) async {
    final store = await _open(t, _player, external: 'vlc');
    await _choose(t, _internal);
    await t.pumpAndSettle();
    expect(store.writes, [(_playerKey, null)]);
    expect(_dialog, findsNothing);
    expect(find.text(_internal), findsOneWidget);
  });
  phone('Selecting the current internal app need not rewrite preferences', (
    t,
  ) async {
    final store = await _open(t, _player);
    await _choose(t, _internal);
    await t.pumpAndSettle();
    expect(store.writes, isEmpty);
    expect(_dialog, findsNothing);
  });
  phone(
    'Rejected external player write keeps the internal selection and allows retry',
    (t) async {
      final store = await _open(t, _player);
      store.hold(_playerKey);
      await _choose(t, 'VLC');
      store.release(_playerKey, fail: true);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(_label(_problem), findsOneWidget);
      expect(find.textContaining('private-fixture'), findsNothing);
      expect(
        t
            .getSemantics(_label(_internal))
            .getSemanticsData()
            .flagsCollection
            .isChecked,
        ui.CheckedState.isTrue,
      );
      await _choose(t, 'VLC');
      await t.pumpAndSettle();
      expect(store.writes, [(_playerKey, 'vlc'), (_playerKey, 'vlc')]);
      expect(_dialog, findsNothing);
      expect(find.text('VLC'), findsOneWidget);
    },
  );
  phone(
    'Back during aspect-ratio persistence does not dismiss the settings page',
    (t) async {
      final store = await _open(t, _resize);
      store.hold(_resizeKey);
      await _choose(t, 'تمطيط');
      await t.binding.handlePopRoute();
      await t.pump();
      final pending = _dialog.evaluate().isNotEmpty;
      store.release(_resizeKey);
      await t.pumpAndSettle();
      expect(pending, isTrue);
      expect(store.writes, [(_resizeKey, 'Stretch')]);
      expect(_dialog, findsNothing);
      expect(find.text('تمطيط'), findsOneWidget);
    },
  );
  phone(
    'A pending filler change is announced without moving to the wrong choice',
    (t) async {
      final store = await _open(t, _filler);
      store.hold(_filterKey);
      await _choose(t, _skip);
      final pending = _label('جارٍ الحفظ…').evaluate().length;
      await captureArabicSurface(t, _image, 'settings-filler-pending');
      store.release(_filterKey);
      await t.pumpAndSettle();
      expect(pending, 1);
      expect(store.writes, [(_filterKey, 'skip')]);
      expect(find.text('يتم تخطيها'), findsOneWidget);
    },
  );
  phone(
    'A dismissed player-choice row cannot reopen persistence on a stale activation',
    (t) async {
      final store = await _open(t, _player);
      final command = t
          .widget<ListTile>(_inside(find.widgetWithText(ListTile, 'VLC')))
          .onTap!;
      await _choose(t, 'إلغاء');
      await t.pumpAndSettle();
      command();
      await t.pumpAndSettle();
      expect(store.writes, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
  phone('Unavailable saved app can be corrected without writing on open', (
    t,
  ) async {
    final store = await _open(t, _player, external: 'legacy-player-id');
    expect(store.writes, isEmpty);
    expect(_label('MX Player'), findsNothing);
    await _choose(t, 'VLC');
    await t.pumpAndSettle();
    expect(store.writes, [(_playerKey, 'vlc')]);
    expect(find.text('VLC'), findsOneWidget);
  });
  phone('The internal player keeps a useful label width on a narrow phone', (
    t,
  ) async {
    await _open(t, _player, size: const Size(320, 650), scale: 1.45);
    await captureArabicSurface(t, _image, 'settings-player-rtl');
    final label = t.renderObject<RenderParagraph>(_label(_internal));
    expect(label.size.width, greaterThanOrEqualTo(120));
    expect(label.didExceedMaxLines, isFalse);
  });
  phone('Multiple taps on one pending player control cannot race two writes', (
    t,
  ) async {
    final store = await _open(t, _controls);
    store.hold(_lockKey);
    await _choose(t, _lock);
    await _choose(t, _lock);
    store.release(_lockKey);
    await t.pumpAndSettle();
    expect(store.writes, [(_lockKey, false)]);
    expect(
      t
          .widget<SwitchListTile>(
            _inside(find.widgetWithText(SwitchListTile, _lock)),
          )
          .value,
      isFalse,
    );
  });
  phone(
    'A refused player control rolls back just that switch and can be retried',
    (t) async {
      final store = await _open(t, _controls);
      store.hold(_lockKey);
      await _choose(t, _lock);
      await _choose(t, _seek);
      store.release(_lockKey, fail: true);
      await t.pumpAndSettle();
      await captureArabicSurface(t, _image, 'settings-control-failure');
      expect(t.takeException(), isNull);
      expect(
        t
            .widget<SwitchListTile>(
              _inside(find.widgetWithText(SwitchListTile, _lock)),
            )
            .value,
        isTrue,
      );
      expect(
        t
            .widget<SwitchListTile>(
              _inside(find.widgetWithText(SwitchListTile, _seek)),
            )
            .value,
        isFalse,
      );
      expect(_label(_problem), findsOneWidget);
      await _choose(t, _lock);
      await t.pumpAndSettle();
      expect(_label(_problem), findsNothing);
      expect(store.writes, [
        (_lockKey, false),
        (_seekKey, false),
        (_lockKey, false),
      ]);
    },
  );
  phone(
    'An unrelated player-control toggle can save while the first is pending',
    (t) async {
      final store = await _open(t, _controls);
      store.hold(_lockKey);
      await _choose(t, _lock);
      await _choose(t, _seek);
      expect(store.settings[_seekKey], false);
      store.release(_lockKey);
      await t.pumpAndSettle();
      expect(store.settings[_lockKey], false);
      expect(store.settings[_seekKey], false);
      expect(store.writes, [(_lockKey, false), (_seekKey, false)]);
    },
  );
  phone('A queued switch command after the dialog closed is ignored', (
    t,
  ) async {
    final store = await _open(t, _controls);
    final command = t
        .widget<SwitchListTile>(
          _inside(find.widgetWithText(SwitchListTile, _lock)),
        )
        .onChanged!;
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    command(false);
    await t.pumpAndSettle();
    expect(store.writes, isEmpty);
    expect(t.takeException(), isNull);
  });
  phone('Reach a lower iOS player control with 200 percent type in landscape', (
    t,
  ) async {
    final store = await _open(
      t,
      _controls,
      size: const Size(670, 280),
      scale: 2,
    );
    await _choose(t, 'زر تكبير الفيديو');
    await t.pumpAndSettle();
    expect(store.writes, [('player_show_anime4k_button', false)]);
    expect(_label('زر ملء الشاشة'), findsNothing);
    expect(_label('زر صورة داخل صورة'), findsNothing);
    expect(_label('زر التدوير'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
