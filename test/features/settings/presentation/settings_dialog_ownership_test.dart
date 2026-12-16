import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _frame = ValueKey('settings-ownership');
const _start = 'الشاشة الرئيسية الافتراضية';
const _quality = 'أولوية الجودة';
const _bar = 'تخصيص شريط المهام';
const _notifications = 'إشعارات التنزيل';
const _cover = 'صفحة أخرى';

class _Catalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

// Stop at the notifier: no session, provider API, Hive, or OS notifications.
class _Prefs extends GeneralSettingsNotifier {
  final submitted = <Object>[];
  Completer<void>? gate;

  @override
  GeneralSettings build() => const GeneralSettings(
    autoSelectStreamSource: true,
    hiddenTaskbarItems: {'downloads', 'library', 'manga'},
  );

  void publishTabs(Set<String> hidden, String route) {
    state = state.copyWith(
      hiddenTaskbarItems: hidden,
      defaultHomeScreen: route,
    );
  }

  @override
  Future<void> setTaskbarPreferences(
    List<String> order,
    Set<String> hidden,
  ) async {
    submitted.add(hidden);
    await gate?.future;
    state = state.copyWith(taskbarOrder: order, hiddenTaskbarItems: hidden);
  }

  @override
  Future<void> setDefaultHomeScreen(String path) async {
    submitted.add(path);
    await gate?.future;
    state = state.copyWith(defaultHomeScreen: path);
  }

  @override
  Future<void> setStreamQualityPriority(List<String> order) async {
    submitted.add(order);
    await gate?.future;
    state = state.copyWith(streamQualityPriority: order);
  }

  @override
  Future<void> setDownloadNotificationPrefs(
    DownloadNotificationPrefs prefs,
  ) async {
    submitted.add(prefs);
    await gate?.future;
    state = state.copyWith(downloadNotifications: prefs);
  }
}

Future<void> _tap(WidgetTester t, Finder item) async {
  await t.ensureVisible(item);
  await t.pumpAndSettle();
  await t.tap(item.hitTestable());
  await t.pumpAndSettle();
}

Future<_Prefs> _open(WidgetTester t, String entry) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final prefs = _Prefs();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(_Catalogs.new),
        generalSettingsProvider.overrideWith(() => prefs),
      ],
      child: MaterialApp(
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) =>
            RepaintBoundary(key: _frame, child: child!),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(
                context,
                ref,
                entry == _notifications
                    ? SettingsSection.downloads
                    : entry == _quality
                    ? SettingsSection.sources
                    : SettingsSection.home,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await _tap(t, find.text(entry));
  expect(find.byType(AlertDialog), findsOneWidget);
  return prefs;
}

Future<NavigatorState> _push(WidgetTester t) async {
  final nav = Navigator.of(t.element(find.byType(AlertDialog)));
  unawaited(
    nav.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text(_cover))),
      ),
    ),
  );
  await t.pumpAndSettle();
  return nav;
}

Future<void> _swap(WidgetTester t) async {
  await _tap(t, find.byTooltip('ترتيب 2160p'));
  await _tap(t, find.text('نقل لأسفل'));
  expect(
    t.getTopLeft(find.text('1080p')).dy,
    lessThan(t.getTopLeft(find.text('2160p')).dy),
  );
}

Finder _switch(String id) => find.descendant(
  of: find.byKey(ValueKey(id)),
  matching: find.byType(Switch),
);
Finder _option(String label) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(label));
Finder _toggle(String label) => find.widgetWithText(SwitchListTile, label);

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'A successful priority save under another page retires only its own dialog',
    (t) async {
      final prefs = await _open(t, _quality);
      await _swap(t);
      final gate = prefs.gate = Completer<void>();
      await _tap(t, find.text('حفظ'));
      final nav = await _push(t);
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(_cover), findsOneWidget);
      nav.pop();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect((prefs.submitted.single as List<String>).first, '1080p');
    },
  );

  testWidgets(
    'A priority failure behind another page preserves the edited draft and retry',
    (t) async {
      final prefs = await _open(t, _quality);
      await _swap(t);
      final gate = prefs.gate = Completer<void>();
      await _tap(t, find.text('حفظ'));
      final nav = await _push(t);
      gate.completeError(StateError('synthetic'));
      await t.pumpAndSettle();
      expect(find.text(_cover), findsOneWidget);
      nav.pop();
      await t.pumpAndSettle();
      expect(find.text('تعذّر الحفظ. جرّب مرة ثانية.'), findsOneWidget);
      prefs.gate = null;
      await _tap(t, find.text('حفظ'));
      expect(prefs.submitted, hasLength(2));
      expect(prefs.submitted.last, prefs.submitted.first);
    },
  );

  testWidgets(
    'A same-frame Cancel cannot abandon a priority submission before rebuild',
    (t) async {
      final prefs = await _open(t, _quality);
      await _swap(t);
      final gate = prefs.gate = Completer<void>();
      await t.tap(find.text('حفظ'));
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      final pending = find.text('جارٍ الحفظ…').evaluate().length;
      gate.complete();
      await t.pumpAndSettle();
      expect(pending, 1);
      expect(prefs.submitted, hasLength(1));
    },
  );

  testWidgets(
    'An already-cancelled taskbar draft cannot be saved during its exit',
    (t) async {
      final prefs = await _open(t, _bar);
      await _tap(t, _switch('search'));
      final save = t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'حفظ'))
          .onPressed!;
      await t.tap(find.text('إلغاء'));
      save();
      await t.pumpAndSettle();
      expect(prefs.submitted, isEmpty);
    },
  );

  testWidgets(
    'Two taps before taskbar rebuild still leave one visible destination',
    (t) async {
      final prefs = await _open(t, _bar);
      await t.tap(_switch('home'));
      await t.tap(_switch('search'));
      await t.pumpAndSettle();
      await captureArabicSurface(t, _frame, 'taskbar-last-visible');
      await _tap(t, find.text('حفظ'));
      expect(prefs.submitted.single, {'home', 'manga', 'library', 'downloads'});
    },
  );

  testWidgets('A covered taskbar does not accept a delayed visibility edit', (
    t,
  ) async {
    final prefs = await _open(t, _bar);
    final edit = t.widget<Switch>(_switch('home')).onChanged!;
    final nav = await _push(t);
    edit(false);
    await t.pumpAndSettle();
    nav.pop();
    await t.pumpAndSettle();
    expect(t.widget<Switch>(_switch('home')).value, isTrue);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'حفظ'))
          .onPressed,
      isNull,
    );
    expect(prefs.submitted, isEmpty);
  });

  testWidgets('A deferred priority Cancel cannot pop a covering route', (
    t,
  ) async {
    await _open(t, _quality);
    final cancel = t
        .widget<TextButton>(find.widgetWithText(TextButton, 'إلغاء'))
        .onPressed!;
    await _push(t);
    cancel();
    await t.pumpAndSettle();
    expect(find.text(_cover), findsOneWidget);
  });

  testWidgets(
    'A completed launch change under another route dismisses the picker only',
    (t) async {
      final prefs = await _open(t, _start);
      final gate = prefs.gate = Completer<void>();
      await _tap(t, _option('بحث'));
      final nav = await _push(t);
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(_cover), findsOneWidget);
      nav.pop();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(prefs.submitted.single, '/search');
    },
  );

  testWidgets(
    'A fast second Cancel cannot abandon the startup write while the first frame paints',
    (t) async {
      final prefs = await _open(t, _start);
      final gate = prefs.gate = Completer<void>();
      await t.tap(_option('بحث'));
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      final saving = find.text('جارٍ حفظ صفحة البداية…').evaluate().length;
      gate.complete();
      await t.pumpAndSettle();
      expect(saving, 1);
      expect(prefs.submitted.single, '/search');
    },
  );

  testWidgets('A stale launch selection after cancellation writes nothing', (
    t,
  ) async {
    final prefs = await _open(t, _start);
    final choose = t
        .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
        .onChanged;
    await t.tap(find.text('إلغاء'));
    choose('/search');
    await t.pumpAndSettle();
    expect(prefs.submitted, isEmpty);
  });

  testWidgets(
    'Open launch picker follows an earlier change to visible taskbar destinations',
    (t) async {
      final prefs = await _open(t, _start);
      expect(_option('بحث'), findsOneWidget);
      prefs.publishTabs({'search', 'manga'}, '/library');
      await t.pumpAndSettle();
      expect(_option('بحث'), findsNothing);
      expect(_option('المكتبة'), findsOneWidget);
      expect(
        t
            .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
            .groupValue,
        '/library',
      );
      expect(prefs.submitted, isEmpty);
    },
  );

  testWidgets(
    'A retained launch radio cannot select a destination no longer offered',
    (t) async {
      final prefs = await _open(t, _start);
      final choose = t
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .onChanged;
      prefs.publishTabs({'search', 'manga'}, '/home');
      await t.pumpAndSettle();
      choose('/search');
      await t.pumpAndSettle();
      expect(prefs.submitted, isEmpty);
      expect(find.byType(AlertDialog), findsOneWidget);
    },
  );

  testWidgets(
    'Reopening notification settings tracks a pending write from the dismissed dialog',
    (t) async {
      final prefs = await _open(t, _notifications);
      final gate = prefs.gate = Completer<void>();
      await _tap(t, _toggle('البدء'));
      await _tap(t, find.text('إغلاق'));
      await _tap(t, find.text(_notifications));
      gate.complete();
      await t.pumpAndSettle();
      expect(t.widget<SwitchListTile>(_toggle('البدء')).value, isFalse);
      expect(find.text('مفعّلة: 4 من 5'), findsOneWidget);
      prefs.gate = null;
      await _tap(t, _toggle('الانتهاء'));
      expect(
        prefs.submitted.last,
        const DownloadNotificationPrefs(running: false, complete: false),
      );
    },
  );

  testWidgets(
    'Dismissing notifications prevents late toggles from writing during the exit animation',
    (t) async {
      final prefs = await _open(t, _notifications);
      final change = t.widget<SwitchListTile>(_toggle('البدء')).onChanged!;
      await t.tap(find.text('إغلاق'));
      change(false);
      await t.pumpAndSettle();
      expect(prefs.submitted, isEmpty);
    },
  );

  testWidgets(
    'A repeated unchanged notification value does not schedule another OS update',
    (t) async {
      final prefs = await _open(t, _notifications);
      final change = t.widget<SwitchListTile>(_toggle('البدء')).onChanged!;
      change(false);
      await t.pumpAndSettle();
      change(false);
      await t.pumpAndSettle();
      expect(prefs.submitted, hasLength(1));
    },
  );

  testWidgets(
    'Closing old notification controls cannot dismiss the next page',
    (t) async {
      await _open(t, _notifications);
      final close = t
          .widget<TextButton>(find.widgetWithText(TextButton, 'إغلاق'))
          .onPressed!;
      await _push(t);
      close();
      await t.pumpAndSettle();
      expect(find.text(_cover), findsOneWidget);
    },
  );
  group('Notification handoff', () {
    Future<(_Prefs, Completer<void>)> reopen(WidgetTester t) async {
      final prefs = await _open(t, _notifications);
      final gate = prefs.gate = Completer<void>();
      await _tap(t, _toggle('البدء'));
      await _tap(t, find.text('إغلاق'));
      await _tap(t, find.text(_notifications));
      return (prefs, gate);
    }

    testWidgets(
      'A reopened sheet stays busy until the previous toggle settles',
      (t) async {
        final (prefs, gate) = await reopen(t);
        final enabled =
            t.widget<SwitchListTile>(_toggle('الانتهاء')).onChanged != null;
        final status = find.text('جارٍ تحديث الإشعارات…').evaluate().length;
        await _tap(t, _toggle('الانتهاء'));
        gate.complete();
        await t.pumpAndSettle();
        expect((enabled, status), (false, 1));
        expect(prefs.submitted, hasLength(1));
        expect(t.widget<SwitchListTile>(_toggle('الانتهاء')).value, isTrue);
      },
    );

    testWidgets(
      'A late failure is visible on the reopened editor and the same option can retry',
      (t) async {
        final (prefs, gate) = await reopen(t);
        gate.completeError(StateError('fixture refused'));
        await t.pumpAndSettle();
        expect(
          find.text('تعذّر تحديث الإشعارات. جرّب مرة ثانية.'),
          findsOneWidget,
        );
        expect(t.widget<SwitchListTile>(_toggle('البدء')).value, isTrue);
        prefs.gate = null;
        await _tap(t, _toggle('البدء'));
        expect(
          find.text('تعذّر تحديث الإشعارات. جرّب مرة ثانية.'),
          findsNothing,
        );
        expect(t.widget<SwitchListTile>(_toggle('البدء')).value, isFalse);
        expect(prefs.submitted, hasLength(2));
      },
    );

    testWidgets(
      'Closing a failed sheet clears its message before the next visit',
      (t) async {
        final prefs = await _open(t, _notifications);
        final gate = prefs.gate = Completer<void>();
        await _tap(t, _toggle('البدء'));
        gate.completeError(StateError('fixture refused'));
        await t.pumpAndSettle();
        expect(
          find.text('تعذّر تحديث الإشعارات. جرّب مرة ثانية.'),
          findsOneWidget,
        );
        await _tap(t, find.text('إغلاق'));
        await _tap(t, find.text(_notifications));
        expect(
          find.text('تعذّر تحديث الإشعارات. جرّب مرة ثانية.'),
          findsNothing,
        );
        expect(t.widget<SwitchListTile>(_toggle('البدء')).onChanged, isNotNull);
        expect(prefs.submitted, hasLength(1));
      },
    );
  });
}
