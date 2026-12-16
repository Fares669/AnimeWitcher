import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  var bytes = 4096;
  var clears = 0;
  var scans = 0;
  Completer<void>? gate;

  @override
  Future<int> computeImageVideoCacheBytes() async {
    scans++;
    return bytes;
  }

  @override
  Future<void> clearImageVideoCache() async {
    clears++;
    final waiting = gate;
    if (waiting != null) await waiting.future;
    bytes = 0;
  }
}

class _Toasts extends NotificationService {
  final successes = <String>[];
  final errors = <String>[];

  @override
  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => successes.add(message);

  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => errors.add(message);
}

final _clear = find.descendant(
  of: find.byType(AlertDialog),
  matching: find.text(_tile),
);
const _tile = 'مسح الملفات المؤقتة';
Finder _size(String value) => find.text(value);

Future<(_Storage, _Toasts)> _open(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = _Storage();
  final toasts = _Toasts();
  addTearDown(toasts.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        notificationServiceProvider.overrideWithValue(toasts),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.appData,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(_tile));
  await tester.pumpAndSettle();
  return (storage, toasts);
}

void main() {
  testWidgets(
    '1110 two taps on cache clear do not enqueue a second filesystem operation',
    (t) async {
      final (storage, _) = await _open(t);
      final held = storage.gate = Completer<void>();
      final position = t.getCenter(_clear);
      await t.tapAt(position);
      await t.tapAt(position);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(storage.clears, 1);
      held.complete();
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    '1111 pending cache clear has visible progress without blocking navigation',
    (t) async {
      final (storage, _) = await _open(t);
      final held = storage.gate = Completer<void>();
      await t.tap(_clear);
      await t.pumpAndSettle();
      expect(find.text('جارٍ مسح الملفات المؤقتة…'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      final tile = t.widget<ListTile>(
        find.ancestor(of: find.text(_tile), matching: find.byType(ListTile)),
      );
      expect(tile.onTap, isNull);
      held.complete();
      await t.pumpAndSettle();
      expect(find.text('جارٍ مسح الملفات المؤقتة…'), findsNothing);
    },
  );

  testWidgets(
    '1112 cache failure gives an inline retry without disclosing a storage path',
    (t) async {
      final (storage, toasts) = await _open(t);
      final held = storage.gate = Completer<void>();
      await t.tap(_clear);
      await t.pump();
      held.completeError(
        const FileSystemException('fixture denied', '/fixture/private-path'),
      );
      await t.pumpAndSettle();
      expect(
        find.text('تعذّر مسح الملفات المؤقتة. حاول مرة أخرى.'),
        findsOneWidget,
      );
      expect(
        toasts.errors.any((text) => text.contains('/fixture/private-path')),
        isFalse,
      );
      expect(find.text(_tile).hitTestable(), findsOneWidget);
      storage.gate = null;
      await t.tap(find.text(_tile));
      await t.pumpAndSettle();
      await t.tap(_clear);
      await t.pumpAndSettle();
      expect(storage.clears, 2);
      expect(_size('0 B').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('1113 canceling cache confirmation never touches cached media', (
    t,
  ) async {
    final (storage, toasts) = await _open(t);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
    expect(storage.clears, 0);
    expect(storage.scans, 1);
    expect(toasts.successes, isEmpty);
    expect(_size('4.0 KB').hitTestable(), findsOneWidget);
    expect(t.widget<Text>(_size('4.0 KB')).textDirection, TextDirection.ltr);
  });

  testWidgets(
    '1114 large Arabic cache confirmation keeps both actions usable in short landscape',
    (t) async {
      await _open(t, size: const Size(580, 300), scale: 2);
      expect(t.takeException(), isNull);
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
      expect(_clear.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '1115 successful cache clear updates its visible size and reports success once',
    (t) async {
      final (storage, toasts) = await _open(t);
      expect(storage.scans, 1);
      await t.tap(_clear);
      await t.pumpAndSettle();
      expect(_size('0 B').hitTestable(), findsOneWidget);
      expect(storage.scans, 2);
      expect(toasts.successes, ['تم مسح الذاكرة المؤقتة']);
    },
  );
}
