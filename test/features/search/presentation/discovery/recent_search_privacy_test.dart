import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/data/recent_searches.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// Match the Material facade used by the Search route.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

const _old = 'مدينة القمر';
const _fresh = 'البرج';
const _clear = 'مسح الكل';
const _title = 'عمليات البحث الأخيرة';
const _failed = 'تعذّر حفظ التغيير في سجل البحث';
const _changed = 'تغيّر سجل البحث. راجعه قبل المسح.';
const _retry = 'إعادة المحاولة';

final class _OfflineCatalog extends WitanimeProvider {
  _OfflineCatalog()
    : super((uri, {cancelToken}) async {
        throw StateError('External calls are disabled in this fixture');
      });

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async => ProviderMediaPage(
    items: [
      MultimediaItem(
        title: 'عنوان تجريبي',
        url: '/local/demo',
        posterUrl: '',
        provider: 'local',
      ),
    ],
    nextOffset: 1,
    hasMore: false,
  );

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
}

final class _Extensions extends ExtensionManager {
  _Extensions(this.catalog);
  final _OfflineCatalog catalog;
  @override
  List<AnimeWitcherProvider> build() => [catalog];
}

final class _Disk extends MemoryStorageService {
  _Disk([List<String> prepared = const [_old]]) {
    settings[RecentSearches.storageKey] = jsonEncode(prepared);
  }
  List<String> get saved =>
      parseRecentSearches(getString(RecentSearches.storageKey));
  int failedWrites = 0;
  bool asyncFailure = false;
  Completer<void>? hold;
  final attempts = <List<String>>[];
  int active = 0;
  int peak = 0;
  @override
  Future<void> setString(String key, String? value) {
    if (key != RecentSearches.storageKey) return super.setString(key, value);
    attempts.add(parseRecentSearches(value));
    final gate = hold;
    hold = null;
    final fail = failedWrites > 0;
    if (fail) {
      failedWrites--;
      if (!asyncFailure) throw StateError('synthetic storage failure');
    }
    return _finish(key, value, gate, fail);
  }

  Future<void> _finish(
    String key,
    String? value,
    Completer<void>? gate,
    bool fail,
  ) async {
    active++;
    if (active > peak) peak = active;
    try {
      if (gate != null) await gate.future;
      if (fail) throw StateError('synthetic deferred storage failure');
      await super.setString(key, value);
    } finally {
      active--;
    }
  }
}

final class _History {
  _History([List<String> prepared = const [_old]]) : disk = _Disk(prepared);
  final _Disk disk;
  late final ProviderContainer app;
  RecentSearches get history => app.read(recentSearchesProvider.notifier);
  List<String> get current => app.read(recentSearchesProvider);
  bool disposed = false;

  void open() {
    final catalog = _OfflineCatalog();
    app = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(catalog),
        extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
        storageServiceProvider.overrideWithValue(disk),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(dispose);
  }

  void dispose() {
    if (!disposed) app.dispose();
    disposed = true;
  }

  Future<void> show(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    final old = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(() {
      artworkFallbackEnabled.value = old;
      debugDefaultTargetPlatformOverride = null;
      t.view.reset();
    });
    await useDiscoveryFonts(t);
    open();
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: app,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: RepaintBoundary(
              key: phoneRegion,
              child: M3ToastOverlay(child: child!),
            ),
          ),
          home: const SearchScreen(),
        ),
      ),
    );
    await t.pumpAndSettle();
  }
}

Future<void> _dialog(WidgetTester t) async {
  await t.tap(find.widgetWithText(TextButton, _clear).hitTestable());
  await t.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

Future<void> _confirm(WidgetTester t) async {
  final button = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.text(_clear),
  );
  await t.tap(button.hitTestable());
  await t.pumpAndSettle();
}

Future<void> _forget(WidgetTester t, String query) async {
  final chip = find.byKey(ValueKey('search-recent-$query'));
  final close = find.descendant(
    of: chip,
    matching: find.byIcon(Icons.close_rounded),
  );
  await t.tap(close.hitTestable());
  await t.pumpAndSettle();
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  testWidgets(
    'History safety: A live query added behind an open confirmation is not silently erased',
    (t) async {
      final h = _History();
      await h.show(t);
      await _dialog(t);
      h.history.record(_fresh);
      await t.pump();
      await _confirm(t);
      expect(h.current, [_fresh, _old]);
      expect(h.disk.saved, h.current);
      expect(find.text(_changed), findsOneWidget);
      await _dialog(t);
      await _confirm(t);
      expect(h.disk.saved, isEmpty);
    },
  );
  testWidgets(
    'History safety: Removing then restoring the same words invalidates an earlier destructive action',
    (t) async {
      final h = _History();
      await h.show(t);
      await _dialog(t);
      // Match a chip tap: publish the removal without waiting for storage.
      final void Function(String) onRemove = h.history.remove;
      onRemove(_old);
      h.history.record(_old);
      await t.pump();
      await _confirm(t);
      expect(h.current, [_old]);
      expect(h.disk.saved, [_old]);
    },
  );
  testWidgets(
    'History safety: Repeating an unchanged newest query does not block the current confirmation',
    (t) async {
      final h = _History();
      await h.show(t);
      await _dialog(t);
      h.history.record('  $_old  ');
      await _confirm(t);
      expect(h.current, isEmpty);
      expect(h.disk.attempts, [<String>[]]);
    },
  );
  testWidgets(
    'History safety: Failed durable clear is disclosed without exposing the erased words',
    (t) async {
      final h = _History();
      await h.show(t);
      h.disk.failedWrites = 1;
      await _dialog(t);
      await _confirm(t);
      expect(h.current, isEmpty);
      expect(h.disk.saved, [_old]);
      expect(find.text(_failed), findsOneWidget);
      expect(find.text(_old), findsNothing);
      expect(find.text(_retry).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'History safety: Retry after a failed clear persists the empty history without a second confirmation',
    (t) async {
      final h = _History();
      await h.show(t);
      h.disk.failedWrites = 1;
      await _dialog(t);
      await _confirm(t);
      await t.tap(find.text(_retry).hitTestable());
      await t.pumpAndSettle();
      expect(h.disk.saved, isEmpty);
      expect(h.disk.attempts, [<String>[], <String>[]]);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
  testWidgets(
    'History safety: A single-chip deletion can be retried without erasing the sibling',
    (t) async {
      final h = _History(const [_old, _fresh]);
      await h.show(t);
      h.disk.failedWrites = 1;
      await _forget(t, _old);
      expect(h.current, [_fresh]);
      await t.tap(find.text(_retry).hitTestable());
      await t.pumpAndSettle();
      expect(h.disk.saved, [_fresh]);
      expect(find.text(_fresh), findsOneWidget);
    },
  );
  testWidgets(
    'History safety: An old failure action cannot rewrite a newer search snapshot',
    (t) async {
      final h = _History();
      await h.show(t);
      h.disk.failedWrites = 1;
      await _forget(t, _old);
      expect(find.text(_failed), findsOneWidget);
      final staleRetry = t
          .widget<TextButton>(
            find.widgetWithText(TextButton, _retry).hitTestable(),
          )
          .onPressed!;
      h.history.record(_fresh);
      await t.pump();
      // Simulate an already dispatched action from the old visible pill.
      staleRetry();
      await t.pumpAndSettle();
      expect(h.disk.attempts, [
        <String>[],
        [_fresh],
      ]);
      expect(h.disk.saved, [_fresh]);
    },
  );
  testWidgets(
    'History safety: Deferred delete errors remain recoverable rather than escaping to Flutter',
    (t) async {
      final h = _History();
      await h.show(t);
      h.disk.failedWrites = 1;
      h.disk.asyncFailure = true;
      final gate = h.disk.hold = Completer<void>();
      await _forget(t, _old);
      expect(h.current, isEmpty);
      expect(find.text(_failed), findsNothing);
      gate.complete();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text(_failed), findsOneWidget);
    },
  );
  testWidgets(
    'History safety: Outstanding save cannot restore cleared search words on next launch',
    (t) async {
      final h = _History();
      await h.show(t);
      final gate = h.disk.hold = Completer<void>();
      h.history.record(_fresh);
      await t.pumpAndSettle();
      await _dialog(t);
      await _confirm(t);
      expect(h.current, isEmpty);
      gate.complete();
      await t.pumpAndSettle();
      expect(h.disk.saved, isEmpty);
    },
  );
  testWidgets(
    'History safety: Switching away after remove still flushes the latest pending local deletion',
    (t) async {
      final h = _History();
      await h.show(t);
      final gate = h.disk.hold = Completer<void>();
      h.history.record(_fresh);
      await t.pumpAndSettle();
      await _forget(t, _old);
      expect(h.current, [_fresh]);
      await t.pumpWidget(const SizedBox());
      h.dispose();
      gate.complete();
      await t.pump();
      expect(h.disk.saved, [_fresh]);
    },
  );
  testWidgets(
    'History safety: A disappearing screen does not report an async disk error to its replacement',
    (t) async {
      final h = _History();
      await h.show(t);
      final gate = h.disk.hold = Completer<void>();
      h.disk.failedWrites = 1;
      h.disk.asyncFailure = true;
      await _forget(t, _old);
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('بديل'))));
      gate.complete();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('بديل'), findsOneWidget);
      expect(find.text(_failed), findsNothing);
    },
  );
  test('History safety: A blocked store receives only the first and newest complete snapshots in a burst', () async {
    final h = _History()..open();
    final gate = h.disk.hold = Completer<void>();
    for (var i = 0; i < 70; i++) {
      h.history.record('عنوان $i');
    }
    final visible = [...h.current];
    final peak = h.disk.peak;
    gate.complete();
    await _flush();
    expect(visible, [for (var i = 69; i >= 58; i--) 'عنوان $i']);
    expect(peak, 1);
    expect(h.disk.attempts, hasLength(2));
    expect(h.disk.saved, visible);
  });
  test('History safety: An immediate listener clear takes priority over the notifying save', () async {
    final h = _History()..open();
    h.app.listen(recentSearchesProvider, (_, next) {
      if (next.contains(_fresh)) h.history.clear();
    });
    h.history.record(_fresh);
    await _flush();
    expect(h.current, isEmpty);
    expect(h.disk.saved, isEmpty);
  });
  test('History safety: A stale failing write cannot mask the subsequent successful deletion', () async {
    final h = _History()..open();
    h.disk.failedWrites = 1;
    h.disk.asyncFailure = true;
    final gate = h.disk.hold = Completer<void>();
    final errors = <Object>[];
    runZonedGuarded(() {
      h.history.record(_fresh);
      h.history.remove(_old);
      gate.complete();
    }, (error, stack) => errors.add(error));
    await _flush();
    expect(errors, isEmpty);
    expect(h.disk.saved, [_fresh]);
  });
  test('History safety: A rejected normal query save still leaves the current search usable', () async {
    final h = _History()..open();
    h.disk.failedWrites = 1;
    h.disk.asyncFailure = true;
    final errors = <Object>[];
    runZonedGuarded(
      () => h.history.record(_fresh),
      (error, stack) => errors.add(error),
    );
    await _flush();
    expect(h.current, [_fresh, _old]);
    expect(errors, isEmpty);
    h.history.record('تابع');
    await _flush();
    expect(h.disk.saved, ['تابع', _fresh, _old]);
  });
  test(
    'History safety: A disabled history limit cannot restore one legacy title',
    () {
      final serialized = jsonEncode([_old, _fresh]);
      expect(parseRecentSearches(serialized, max: 0), isEmpty);
      expect(parseRecentSearches(serialized, max: -2), isEmpty);
    },
  );
  testWidgets(
    'History safety: On narrow accessibility layouts the clear button never squeezes the heading into a skinny column',
    (t) async {
      final h = _History(const [_old, _fresh, 'رحلة إلى الغد']);
      await h.show(t, size: const Size(320, 740), scale: 2);
      final label = t.getRect(find.text(_title));
      final button = t.getRect(find.widgetWithText(TextButton, _clear));
      debugPrint('HISTORY narrow title=$label clear=$button');
      await captureDiscovery(t, 'search-recent-large');
      expect(label.width, greaterThanOrEqualTo(260));
      expect(label.bottom, lessThanOrEqualTo(button.top));
      await _dialog(t);
    },
  );
  testWidgets(
    'History safety: On a regular phone the two heading actions still share one line',
    (t) async {
      final h = _History();
      await h.show(t);
      final label = t.getRect(find.text(_title));
      final button = t.getRect(find.widgetWithText(TextButton, _clear));
      expect(label.center.dy, closeTo(button.center.dy, 1));
      expect(button.right, lessThanOrEqualTo(label.left));
    },
  );
  testWidgets(
    'History safety: Landscape confirmation keeps destructive and cancel actions reachable with large text',
    (t) async {
      final h = _History();
      await h.show(t, size: const Size(667, 320), scale: 1.9);
      await _dialog(t);
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
      await _confirm(t);
      expect(h.disk.saved, isEmpty);
    },
  );
  testWidgets(
    'History safety: A pending deletion followed by fresh searches never leaves older results after reopening',
    (t) async {
      final h = _History(const [_old, _fresh]);
      await h.show(t);
      final gate = h.disk.hold = Completer<void>();
      await _forget(t, _old);
      h.history.record('عنوان جديد');
      await t.pumpAndSettle();
      expect(h.current, ['عنوان جديد', _fresh]);
      gate.complete();
      await t.pumpAndSettle();
      expect(h.disk.saved, h.current);
      expect(find.text(_failed), findsNothing);
    },
  );
  testWidgets(
    'History safety: The recent query uses the same bundled Arabic font as the route heading',
    (t) async {
      final h = _History();
      await h.show(t);
      final text = t.widget<RichText>(
        find.descendant(of: find.text(_old), matching: find.byType(RichText)),
      );
      expect(text.text.style?.fontFamily, AppTheme.appFontFamily);
    },
  );
}
