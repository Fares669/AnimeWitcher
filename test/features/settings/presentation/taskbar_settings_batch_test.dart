import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart' show Box;

const _order = 'taskbar_order';
const _hidden = 'hidden_taskbar_items';
const _start = 'default_home_screen';
const _initial = ['search', 'home', 'library', 'downloads', 'manga'];
const _changed = ['downloads', 'home', 'library', 'search', 'manga'];

class _Catalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

// Model a settings box rejecting an entire write containing one bad field.
// Never open Hive on disk. A second container reads only committed entries.
class _Box extends Fake implements Box<dynamic> {
  _Box({
    List<String> ids = _initial,
    List<String> hidden = const ['manga'],
    String route = '/search',
  }) : saved = {_order: ids, _hidden: hidden, _start: route};

  _Box.restart(_Box other) : saved = Map.of(other.saved);
  final Map<String, Object?> saved;
  final List<Set<String>> writes = [];
  String? reject;
  Completer<void>? gate;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      saved[key] ?? defaultValue;
  @override
  Future<void> put(dynamic key, dynamic value) => putAll({key: value});
  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) async {
    final batch = Map<String, Object?>.from(entries);
    writes.add(batch.keys.toSet());
    final hold = gate;
    final blocked = reject;
    if (hold != null) await hold.future;
    if (blocked != null && batch.containsKey(blocked)) {
      throw StateError('rejected field');
    }
    saved.addAll(batch);
  }
}

StorageService _service(_Box box) =>
    StorageService()..debugBindSettingsBox(box);
ProviderContainer _container(_Box box) {
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(_service(box)),
      extensionManagerProvider.overrideWith(_Catalogs.new),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

GeneralSettings _restart(_Box box) =>
    _container(_Box.restart(box)).read(generalSettingsProvider);

Future<ProviderContainer> _open(WidgetTester t, _Box box) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final container = _container(box);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(
                context,
                ref,
                SettingsSection.general,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return container;
}

Future<void> _tap(WidgetTester t, Finder item) async {
  await t.ensureVisible(item);
  await t.pumpAndSettle();
  await t.tap(item.hitTestable());
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'A rejected hide keeps the previous starting page on reopen and the draft can retry',
    (t) async {
      final box = _Box()..reject = _hidden;
      final container = await _open(t, box);
      await _tap(t, find.text('تخصيص شريط المهام'));
      await _tap(
        t,
        find.descendant(
          of: find.byKey(const ValueKey('search')),
          matching: find.byType(Switch),
        ),
      );
      await _tap(t, find.text('حفظ'));
      expect(find.text('تعذّر الحفظ. جرّب مرة ثانية.'), findsOneWidget);
      expect(
        container.read(generalSettingsProvider).defaultHomeScreen,
        '/search',
      );
      expect(_restart(box).defaultHomeScreen, '/search');
      expect(_restart(box).hiddenTaskbarItems, {'manga'});
      box.reject = null;
      await _tap(t, find.text('حفظ'));
      expect(find.text('تعذّر الحفظ. جرّب مرة ثانية.'), findsNothing);
      final after = _restart(box);
      expect(after.hiddenTaskbarItems, {'manga', 'search'});
      expect(after.defaultHomeScreen, '/home');
    },
  );

  testWidgets(
    'Failed removal of the startup Manga tab does not hide it on restart',
    (t) async {
      final box = _Box(hidden: const [], route: '/manga')..reject = _start;
      await _open(t, box);
      await _tap(t, find.text('قسم المانجا منفصل'));
      expect(find.text('تعذّر الحفظ. حاول مرة أخرى.'), findsOneWidget);
      final reloaded = _restart(box);
      expect(reloaded.hiddenTaskbarItems, isNot(contains('manga')));
      expect(reloaded.defaultHomeScreen, '/manga');
    },
  );

  testWidgets(
    'A failed first opt-in cannot silently migrate Manga into a legacy taskbar',
    (t) async {
      final box = _Box(
        ids: const ['home', 'library', 'search', 'downloads'],
        hidden: const [],
      )..reject = _hidden;
      await _open(t, box);
      await _tap(t, find.text('قسم المانجا منفصل'));
      expect(find.text('تعذّر الحفظ. حاول مرة أخرى.'), findsOneWidget);
      expect(_restart(box).hiddenTaskbarItems, contains('manga'));
      expect(box.saved[_order], isNot(contains('manga')));
      box.reject = null;
      await _tap(t, find.text('قسم المانجا منفصل'));
      final settings = _restart(box);
      expect(settings.taskbarOrder, [
        'home',
        'library',
        'search',
        'manga',
        'downloads',
      ]);
      expect(settings.hiddenTaskbarItems, isNot(contains('manga')));
    },
  );

  test(
    'One reorder is one storage submission and one post-success notification',
    () async {
      final box = _Box()..gate = Completer<void>();
      final c = _container(box);
      final updates = <GeneralSettings>[];
      c.listen(generalSettingsProvider, (_, next) => updates.add(next));
      final write = c
          .read(generalSettingsProvider.notifier)
          .setTaskbarPreferences(_changed, {'search'});
      final count = box.writes.length;
      expect(updates, isEmpty);
      expect(c.read(generalSettingsProvider).taskbarOrder, _initial);
      box.gate!.complete();
      await write;
      expect(count, 1);
      expect(box.writes.single, {_order, _hidden, _start});
      expect(updates.single.defaultHomeScreen, '/downloads');
      expect(updates.single.hiddenTaskbarItems, {'search'});
      expect(updates.single.taskbarOrder, _changed);
      expect(_restart(box).defaultHomeScreen, '/downloads');
    },
  );

  test('Overlapping edits resolve the startup route from the committed predecessor', () async {
    final box = _Box()..gate = Completer<void>();
    final c = _container(box);
    final notifier = c.read(generalSettingsProvider.notifier);
    final first = notifier.setTaskbarPreferences(_changed, {'search'});
    final gate = box.gate!;
    box.gate = null;
    final second = notifier.setTaskbarPreferences(_initial, {'manga'});
    await Future<void>.delayed(Duration.zero);
    final before = box.writes.length;
    gate.complete();
    await Future.wait([first, second]);
    final settings = c.read(generalSettingsProvider);
    expect(before, 1);
    expect(settings.taskbarOrder, _initial);
    expect(settings.hiddenTaskbarItems, {'manga'});
    expect(settings.defaultHomeScreen, '/downloads');
    expect(_restart(box).defaultHomeScreen, settings.defaultHomeScreen);
    expect(_restart(box).taskbarOrder, settings.taskbarOrder);
  });

  test('A later edit can follow a rejected batch without inheriting its hidden tab or route', () async {
    final box = _Box()
      ..gate = Completer<void>()
      ..reject = _hidden;
    final c = _container(box);
    final notifier = c.read(generalSettingsProvider.notifier);
    final failed = expectLater(
      notifier.setTaskbarPreferences(_changed, {'search'}),
      throwsStateError,
    );
    final gate = box.gate!;
    box.gate = null;
    box.reject = null;
    final next = notifier.setTaskbarPreferences(_initial, {'library'});
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    await failed;
    await next;
    final settings = _restart(box);
    expect(settings.taskbarOrder, _initial);
    expect(settings.hiddenTaskbarItems, {'library'});
    expect(settings.defaultHomeScreen, '/search');
    expect(
      c.read(generalSettingsProvider).defaultHomeScreen,
      settings.defaultHomeScreen,
    );
  });

  test('A late result from a replaced settings repository cannot override the new session', () async {
    final old = _Box()..gate = Completer<void>();
    final c = _container(old);
    final pending = c
        .read(generalSettingsProvider.notifier)
        .setTaskbarPreferences(_changed, {'search'});
    final replacement = _Box(route: '/library', hidden: const ['downloads']);
    c.updateOverrides([
      storageServiceProvider.overrideWithValue(_service(replacement)),
      extensionManagerProvider.overrideWith(_Catalogs.new),
    ]);
    expect(c.read(generalSettingsProvider).defaultHomeScreen, '/library');
    old.gate!.complete();
    await pending;
    final live = c.read(generalSettingsProvider);
    expect(live.defaultHomeScreen, '/library');
    expect(live.hiddenTaskbarItems, {'downloads'});
    expect(replacement.writes, isEmpty);
  });

  test('Mutating caller lists while a write is pending cannot change the approved order', () async {
    final box = _Box()..gate = Completer<void>();
    final c = _container(box);
    final order = [..._changed];
    final hidden = {'library'};
    final pending = c
        .read(generalSettingsProvider.notifier)
        .setTaskbarPreferences(order, hidden);
    order.clear();
    hidden.clear();
    box.gate!.complete();
    await pending;
    final settings = _restart(box);
    expect(settings.taskbarOrder, _changed);
    expect(settings.hiddenTaskbarItems, {'library'});
    expect(box.writes.any((batch) => batch.contains(_start)), isFalse);
  });
  group('Launch coordination', () {
    Future<void> start(WidgetTester t, String label) async {
      await _tap(t, find.text('الشاشة الرئيسية الافتراضية'));
      await _tap(
        t,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(label),
        ),
      );
    }

    testWidgets(
      'A new Library start survives an earlier in-flight removal of the active Manga tab',
      (t) async {
        final gate = Completer<void>();
        final box = _Box(hidden: const [], route: '/manga')..gate = gate;
        final c = await _open(t, box);
        await _tap(t, find.text('قسم المانجا منفصل'));
        expect(box.writes.single, {_order, _hidden, _start});
        box.gate = null;
        await start(t, 'المكتبة');
        gate.complete();
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('المكتبة'), findsOneWidget);
        expect(c.read(generalSettingsProvider).defaultHomeScreen, '/library');
        expect(_restart(box).defaultHomeScreen, '/library');
        expect(_restart(box).hiddenTaskbarItems, contains('manga'));
      },
    );

    testWidgets(
      'Showing Manga cannot regress the live Downloads label to Search after a newer choice',
      (t) async {
        final gate = Completer<void>();
        final box = _Box()..gate = gate;
        final c = await _open(t, box);
        await _tap(t, find.text('قسم المانجا منفصل'));
        expect(box.writes.single, {_order, _hidden});
        box.gate = null;
        await start(t, 'التنزيلات');
        gate.complete();
        await t.pumpAndSettle();
        expect(_restart(box).defaultHomeScreen, '/downloads');
        expect(c.read(generalSettingsProvider).defaultHomeScreen, '/downloads');
        expect(find.text('التنزيلات'), findsOneWidget);
      },
    );

    testWidgets(
      'A launch choice from the old picker cannot persist a tab now hidden by the switch',
      (t) async {
        final gate = Completer<void>();
        final box = _Box(hidden: const [])..gate = gate;
        final c = await _open(t, box);
        await _tap(t, find.text('قسم المانجا منفصل'));
        box.gate = null;
        await start(t, 'المانجا');
        gate.complete();
        await t.pumpAndSettle();
        expect(box.saved[_start], '/search');
        expect(c.read(generalSettingsProvider).defaultHomeScreen, '/search');
        expect(_restart(box).defaultHomeScreen, '/search');
      },
    );

    testWidgets('A failed tab write leaves the next startup selection usable', (
      t,
    ) async {
      final gate = Completer<void>();
      final box = _Box()
        ..gate = gate
        ..reject = _hidden;
      final c = await _open(t, box);
      await _tap(t, find.text('قسم المانجا منفصل'));
      box.gate = null;
      box.reject = null;
      await start(t, 'المكتبة');
      gate.complete();
      await t.pumpAndSettle();
      expect(_restart(box).defaultHomeScreen, '/library');
      expect(_restart(box).hiddenTaskbarItems, contains('manga'));
      expect(c.read(generalSettingsProvider).defaultHomeScreen, '/library');
      expect(find.text('تعذّر الحفظ. حاول مرة أخرى.'), findsOneWidget);
    });

    test(
      'A delayed start selection cannot cross to a replacement repository',
      () async {
        final old = _Box()..gate = Completer<void>();
        final c = _container(old);
        final pending = c
            .read(generalSettingsProvider.notifier)
            .setDefaultHomeScreen('/library');
        final replacement = _Box(route: '/downloads');
        c.updateOverrides([
          storageServiceProvider.overrideWithValue(_service(replacement)),
          extensionManagerProvider.overrideWith(_Catalogs.new),
        ]);
        expect(c.read(generalSettingsProvider).defaultHomeScreen, '/downloads');
        old.gate!.complete();
        await pending;
        expect(c.read(generalSettingsProvider).defaultHomeScreen, '/downloads');
        expect(_restart(replacement).defaultHomeScreen, '/downloads');
        expect(replacement.writes, isEmpty);
      },
    );

    test(
      'A tab edit queued after a pending start excludes it using the new order',
      () async {
        final gate = Completer<void>();
        final box = _Box()..gate = gate;
        final c = _container(box);
        final notifier = c.read(generalSettingsProvider.notifier);
        final first = notifier.setDefaultHomeScreen('/library');
        box.gate = null;
        final next = notifier.setTaskbarPreferences(_changed, {'library'});
        await Future<void>.delayed(Duration.zero);
        gate.complete();
        await Future.wait([first, next]);
        expect(c.read(generalSettingsProvider).defaultHomeScreen, '/downloads');
        expect(box.saved[_start], '/downloads');
        expect(_restart(box).defaultHomeScreen, '/downloads');
      },
    );
  });
}
