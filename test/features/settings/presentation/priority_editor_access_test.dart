import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Follow the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _quality = 'أولوية الجودة';
const _servers = 'أولوية السيرفرات';
const _taskbar = 'تخصيص شريط المهام';
const _failure = 'تعذّر الحفظ. جرّب مرة ثانية.';
const _capture = ValueKey('priority-menu');
final _dialog = find.byType(AlertDialog);
final _list = find.byType(ReorderableListView);
final _cancel = find.widgetWithText(TextButton, 'إلغاء');
final _save = find.widgetWithText(FilledButton, 'حفظ');
Finder _handle(String label) => find.byTooltip('ترتيب $label');
Finder _label(String text) =>
    find.descendant(of: _dialog, matching: find.text(text));

class _LocalCatalog extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

class _Orders extends GeneralSettingsNotifier {
  final writes = <List<String>>[];
  final visible = ValueNotifier(true);
  Completer<void>? gate;
  bool fail = false;
  @override
  GeneralSettings build() => const GeneralSettings(
    autoSelectStreamSource: true,
    hiddenTaskbarItems: {'search', 'manga', 'library', 'downloads'},
  );
  Future<void> _saveOrder(List<String> items) async {
    writes.add(List.of(items));
    await gate?.future;
    if (fail) throw StateError('offline-fixture');
  }

  @override
  Future<void> setStreamQualityPriority(List<String> order) =>
      _saveOrder(order);
  @override
  Future<void> setStreamServerPriority(List<String> order) => _saveOrder(order);
  @override
  Future<void> setTaskbarPreferences(List<String> order, Set<String> hidden) =>
      _saveOrder(order);
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.tap(target.hitTestable());
  await t.pumpAndSettle();
}

Future<void> _show(WidgetTester t, Finder target, {double align = .5}) async {
  await Scrollable.ensureVisible(t.element(target), alignment: align);
  await t.pumpAndSettle();
}

Future<_Orders> _open(
  WidgetTester t, {
  String title = _quality,
  Size size = const Size(390, 844),
  double scale = 1,
  bool light = false,
}) async {
  final n = _Orders();
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  addTearDown(n.visible.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(_LocalCatalog.new),
        generalSettingsProvider.overrideWith(() => n),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme:
            (light
                    ? AppTheme.createLightTheme(null)
                    : AppTheme.createDarkTheme(null))
                .copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => RepaintBoundary(
          key: _capture,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: ValueListenableBuilder<bool>(
              valueListenable: n.visible,
              child: child!,
              builder: (_, visible, content) =>
                  TickerMode(enabled: visible, child: content!),
            ),
          ),
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(
                context,
                ref,
                title == _taskbar
                    ? SettingsSection.home
                    : SettingsSection.sources,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  final tile = find.text(title);
  await _show(t, tile);
  await _tap(t, tile);
  expect(_dialog, findsOneWidget);
  return n;
}

Future<void> _move(WidgetTester t, String name, {bool up = false}) async {
  await _tap(t, _handle(name));
  await _tap(t, find.text(up ? 'نقل لأعلى' : 'نقل لأسفل'));
}

void _buttonInside(WidgetTester t, String label) {
  final control = _handle(label);
  final viewport = t.getRect(_list);
  expect(control.hitTestable(), findsOneWidget);
  expect(t.getTopLeft(control).dy, greaterThanOrEqualTo(viewport.top - .5));
  expect(t.getBottomLeft(control).dy, lessThanOrEqualTo(viewport.bottom + .5));
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  group('Priority editor', () {
    testWidgets(
      'The selected quality remains reachable when moved below the viewport by its handle',
      (t) async {
        final n = await _open(t, size: const Size(350, 490), scale: 1.5);
        await _show(t, _handle('720p'), align: 1);
        await _move(t, '720p');
        await captureArabicSurface(t, _capture, 'quality-move-down');
        _buttonInside(t, '720p');
        await _move(t, '720p');
        await _tap(t, _save);
        expect(n.writes.single, [
          '2160p',
          '1080p',
          '480p',
          '360p',
          '720p',
          'متعدد',
        ]);
      },
    );
    testWidgets(
      'A top-edge server can keep moving up without locating its handle again',
      (t) async {
        final n = await _open(
          t,
          title: _servers,
          size: const Size(320, 475),
          scale: 1.6,
        );
        await _show(t, _handle('ST'), align: 0);
        await _move(t, 'ST', up: true);
        _buttonInside(t, 'ST');
        await _move(t, 'ST', up: true);
        await _tap(t, _save);
        expect(n.writes.single.first, 'ST');
      },
    );
    testWidgets(
      'The current quality handle conveys its real rank before and after moving',
      (t) async {
        await _open(t);
        final item = _handle('2160p');
        final first = t.getSemantics(item);
        expect(first.value, '1 من 6');
        expect(first.flagsCollection.isButton, isTrue);
        await _move(t, '2160p');
        expect(t.getSemantics(item).value, '2 من 6');
        expect(t.getSemantics(_handle('1080p')).value, '1 من 6');
      },
    );
    testWidgets(
      'The last visible destination keeps Switch state separate from its priority position',
      (t) async {
        await _open(t, title: _taskbar);
        final home = find.byKey(const ValueKey('home'));
        final toggle = find.descendant(of: home, matching: find.byType(Switch));
        final grip = find.descendant(of: home, matching: _handle('الرئيسية'));
        expect(t.widget<Switch>(toggle).onChanged, isNull);
        expect(t.getSemantics(grip).value, '1 من 5');
        expect(t.getSemantics(grip).flagsCollection.isButton, isTrue);
        expect(t.getSemantics(toggle).flagsCollection.isButton, isFalse);
      },
    );
    testWidgets(
      'The priority label reads 2160p in sequence inside the Arabic list',
      (t) async {
        await _open(t);
        final line = t.renderObject<RenderParagraph>(_label('2160p'));
        final start = line
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 1),
            )
            .single;
        final end = line
            .getBoxesForSelection(
              const TextSelection(baseOffset: 4, extentOffset: 5),
            )
            .single;
        expect(start.left, lessThan(end.left));
        expect(Directionality.of(t.element(_list)), TextDirection.rtl);
      },
    );
    testWidgets(
      'The quality dialog offers a readable retry without hiding the list on a short phone',
      (t) async {
        final n = await _open(
          t,
          size: const Size(670, 290),
          scale: 2,
          light: true,
        );
        n.fail = true;
        t.widget<ReorderableListView>(_list).onReorderItem!(0, 1);
        await t.pumpAndSettle();
        await _tap(t, _save);
        await captureArabicSurface(t, _capture, 'quality-short-retry');
        expect(t.takeException(), isNull);
        expect(t.getSize(_list).height, greaterThanOrEqualTo(64));
        expect(find.text(_failure).hitTestable(), findsOneWidget);
        expect(_cancel.hitTestable(), findsOneWidget);
        n.fail = false;
        await _tap(t, _save);
        expect(n.writes, hasLength(2));
        expect(n.writes.first, n.writes.last);
        expect(_dialog, findsNothing);
      },
    );
    testWidgets(
      'The server draft can still be revised after an error at 250 percent in landscape',
      (t) async {
        final n = await _open(
          t,
          title: _servers,
          size: const Size(720, 320),
          scale: 2.5,
        );
        n.fail = true;
        t.widget<ReorderableListView>(_list).onReorderItem!(0, 1);
        await t.pumpAndSettle();
        await _tap(t, _save);
        expect(t.takeException(), isNull);
        expect(t.getSize(_list).height, greaterThanOrEqualTo(64));
        await _show(t, _handle('MF'));
        await _move(t, 'MF');
        expect(find.text(_failure), findsNothing);
        expect(t.widget<FilledButton>(_save).onPressed, isNull);
        await _tap(t, _cancel);
        expect(n.writes, hasLength(1));
      },
    );
    testWidgets(
      'The taskbar title and large switch remain available alongside actions in portrait',
      (t) async {
        await _open(t, title: _taskbar, size: const Size(320, 640), scale: 2.3);
        final home = find.byKey(const ValueKey('home'));
        final move = find.descendant(
          of: home,
          matching: find.byType(PopupMenuButton<int>),
        );
        await _show(t, move);
        await captureArabicSurface(t, _capture, 'taskbar-narrow');
        expect(t.takeException(), isNull);
        expect(move.hitTestable(), findsOneWidget);
        expect(_cancel.hitTestable(), findsOneWidget);
        expect(t.getSize(_list).height, greaterThanOrEqualTo(80));
      },
    );
    testWidgets(
      'Reordering exposes the new position to a user, without an early write',
      (t) async {
        final n = await _open(t);
        await _move(t, '1080p', up: true);
        expect(n.writes, isEmpty);
        expect(
          t.getTopLeft(_label('1080p')).dy,
          lessThan(t.getTopLeft(_label('2160p')).dy),
        );
        await _tap(t, _cancel);
        expect(n.writes, isEmpty);
      },
    );
    testWidgets('An offstage save event does not persist a priority draft', (
      t,
    ) async {
      final n = await _open(t);
      await _move(t, '2160p');
      final callback = t.widget<FilledButton>(_save).onPressed!;
      n.visible.value = false;
      await t.pump();
      callback();
      await t.pump();
      expect(n.writes, isEmpty);
      n.visible.value = true;
      await t.pumpAndSettle();
      await _tap(t, _save);
      expect(n.writes.single.first, '1080p');
    });
    testWidgets(
      'An offstage list ignores a drag completion but accepts a fresh visible move',
      (t) async {
        final n = await _open(t, title: _servers);
        final move = t.widget<ReorderableListView>(_list).onReorderItem!;
        n.visible.value = false;
        await t.pump();
        move(0, 1);
        n.visible.value = true;
        await t.pumpAndSettle();
        expect(t.widget<FilledButton>(_save).onPressed, isNull);
        await _move(t, 'PD');
        await _tap(t, _save);
        expect(n.writes.single.first, 'MF');
      },
    );
    testWidgets(
      'A hidden taskbar draft is not discarded by a stale Cancel event',
      (t) async {
        final n = await _open(t, title: _taskbar);
        final search = find.descendant(
          of: find.byKey(const ValueKey('search')),
          matching: find.byType(Switch),
        );
        await _tap(t, search);
        final cancel = t.widget<TextButton>(_cancel).onPressed!;
        n.visible.value = false;
        await t.pump();
        cancel();
        n.visible.value = true;
        await t.pumpAndSettle();
        expect(_dialog, findsOneWidget);
        expect(t.widget<Switch>(search).value, isTrue);
        expect(n.writes, isEmpty);
      },
    );
    testWidgets(
      'Pending priority save is announced once while the list is locked',
      (t) async {
        final n = await _open(t);
        await _move(t, '2160p');
        final gate = n.gate = Completer<void>();
        await t.tap(_save);
        await t.pump();
        final pending = find.text('جارٍ الحفظ…');
        final announced = t.getSemantics(pending).flagsCollection.isLiveRegion;
        final moves = t
            .widgetList<PopupMenuButton<int>>(find.byType(PopupMenuButton<int>))
            .toList();
        gate.complete();
        await t.pumpAndSettle();
        expect(
          moves,
          everyElement(
            isA<PopupMenuButton<int>>().having(
              (it) => it.enabled,
              'enabled',
              false,
            ),
          ),
        );
        expect(announced, isTrue);
        expect(n.writes, hasLength(1));
      },
    );
    testWidgets(
      'A full list of saved priorities still has exactly one visible title for every entry',
      (t) async {
        await _open(t, size: const Size(1024, 820));
        for (final label in [
          '2160p',
          '1080p',
          '720p',
          '480p',
          '360p',
          'متعدد',
        ]) {
          expect(_label(label), findsOneWidget);
          _buttonInside(t, label);
        }
        expect(_save.hitTestable(), findsOneWidget);
        expect(_cancel.hitTestable(), findsOneWidget);
      },
    );
  });
}
