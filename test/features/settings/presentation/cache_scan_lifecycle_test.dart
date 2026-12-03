import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _SignedOutAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _ScanStorage extends MemoryStorageService {
  final scans = <Completer<int>>[];
  final clear = Completer<void>();
  int clearCalls = 0;

  @override
  Future<int> computeImageVideoCacheBytes() {
    final request = Completer<int>();
    scans.add(request);
    return request.future;
  }

  @override
  Future<void> clearImageVideoCache() {
    clearCalls++;
    return clear.future;
  }
}

Future<void> _mountMore(WidgetTester tester, _ScanStorage storage) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(
          _SignedOutAccount.new,
        ),
        storageServiceProvider.overrideWithValue(storage),
        appVersionProvider.overrideWith((_) async => 'fixture version'),
      ],
      child: const MaterialApp(
        locale: Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MoreScreen(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _open(WidgetTester tester, String label) async {
  final button = find.text(label).first;
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _beginClear(WidgetTester tester, _ScanStorage storage) async {
  await tester.tap(find.text(_clearCache));
  await tester.pumpAndSettle();
  final confirm = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.text('مسح الذاكرة المؤقتة'),
  );
  expect(confirm, findsOneWidget);
  await tester.tap(confirm);
  await tester.pumpAndSettle();
  expect(storage.clearCalls, 1);
}

const _appData = 'بيانات التطبيق';
const _images = 'الصور';
const _about = 'حول';
const _calculating = 'جارٍ الحساب…';
const _clearCache = 'مسح ذاكرة الصور والفيديو المؤقتة';

Finder _size(String size) => find.textContaining(' • $size');

void main() {
  testWidgets('Arabic App Data pane shares only pending cache-size scans', (
    tester,
  ) async {
    final storage = _ScanStorage();
    await _mountMore(tester, storage);
    final sidebar = find.byType(MoreSidebarShell);
    expect(Directionality.of(tester.element(sidebar)), TextDirection.rtl);
    expect(storage.scans, isEmpty);
    final paneNames = [_images, _about, _images, _about];
    await _open(tester, _appData);
    expect(find.text(_calculating), findsOneWidget);
    expect(storage.scans, hasLength(1));
    for (final pane in paneNames) {
      await _open(tester, pane);
      expect(find.text(_clearCache), findsNothing);
      await _open(tester, _appData);
      expect(find.text(_calculating), findsOneWidget);
    }
    final pendingNavigations = storage.scans.length;
    const stock = bool.fromEnvironment('SETTINGS_CACHE_STOCK');
    expect(pendingNavigations, stock ? 5 : 1);

    final active = storage.scans.last;
    active.complete(4096);
    for (final scan in storage.scans.where((scan) => scan != active)) {
      scan.complete(512);
    }
    await tester.pumpAndSettle();
    expect(_size('4.0 KB'), findsOneWidget);
    expect(_size('512 B'), findsNothing);

    await _open(tester, _images);
    await _open(tester, _appData);
    expect(find.text(_calculating), findsOneWidget);
    final freshAfterSettled = storage.scans.length - pendingNavigations;
    expect(freshAfterSettled, 1);

    // Clearing must not leave an in-flight pre-clear snapshot available to
    // the next pane visit, even when the old pane is already gone.
    final stale = storage.scans.last;
    await _beginClear(tester, storage);
    await _open(tester, _about);
    storage.clear.complete();
    await tester.pumpAndSettle();
    expect(storage.scans.length, pendingNavigations + 1);

    await _open(tester, _appData);
    expect(find.text(_calculating), findsOneWidget);
    final freshAfterClear =
        storage.scans.length - pendingNavigations - freshAfterSettled;
    expect(freshAfterClear, 1);
    storage.scans.last.complete(0);
    stale.complete(8192);
    await tester.pumpAndSettle();
    expect(_size('0 B'), findsOneWidget);
    expect(_size('8.0 KB'), findsNothing);
    expect(tester.takeException(), isNull);

    print(
      'SETTINGS_CACHE_SCANS pending_hops=$pendingNavigations '
      'fresh_settled=$freshAfterSettled fresh_clear=$freshAfterClear '
      'clear_calls=${storage.clearCalls}',
    );
  });

  testWidgets(
    'reopening Arabic App Data during clear cannot reuse the older scan',
    (tester) async {
      final storage = _ScanStorage();
      await _mountMore(tester, storage);
      await _open(tester, _appData);
      final beforeClear = storage.scans.single;

      await _beginClear(tester, storage);
      await _open(tester, _about);
      await _open(tester, _appData);
      expect(find.text(_calculating), findsOneWidget);
      const stock = bool.fromEnvironment('SETTINGS_CACHE_STOCK');
      final inProgressClearScans = storage.scans.length;
      expect(inProgressClearScans, stock ? 2 : 1);
      // The old pane's completed scan cannot supply the reopened pane.
      beforeClear.complete(8192);
      await tester.pumpAndSettle();
      expect(_size('8.0 KB'), findsNothing);
      expect(find.text(_calculating), findsOneWidget);

      storage.clear.complete();
      await tester.pumpAndSettle();
      // A reopened candidate starts its own scan only after clear settles.
      // Stock already started that distinct, now unblocked fixture read.
      expect(storage.scans, hasLength(2));
      storage.scans.last.complete(0);
      await tester.pumpAndSettle();
      expect(_size('0 B'), findsOneWidget);
      expect(_size('8.0 KB'), findsNothing);
      expect(tester.takeException(), isNull);
      print(
        'SETTINGS_CACHE_CLEAR_BARRIER in_progress=$inProgressClearScans '
        'total=${storage.scans.length} clear_calls=${storage.clearCalls}',
      );
    },
  );

  test('a failed cache clear releases the barrier for a new scan', () async {
    final storage = _ScanStorage();
    final repository = SettingsRepository(storage);
    final stale = repository.computeImageVideoCacheBytes();
    final failingClear = repository.clearImageVideoCache();
    final errorSeen = expectLater(failingClear, throwsStateError);
    final next = repository.computeImageVideoCacheBytes();
    const stock = bool.fromEnvironment('SETTINGS_CACHE_STOCK');
    expect(storage.scans, hasLength(stock ? 2 : 1));

    storage.clear.completeError(StateError('fixture clear failed'));
    await errorSeen;
    await Future<void>.delayed(Duration.zero);
    expect(storage.clearCalls, 1);
    expect(storage.scans, hasLength(2));

    storage.scans.first.complete(4096);
    expect(await stale, 4096);
    final sameNewGeneration = stock
        ? next
        : repository.computeImageVideoCacheBytes();
    expect(storage.scans, hasLength(2));
    storage.scans.last.complete(1024);
    expect(await next, 1024);
    expect(await sameNewGeneration, 1024);
  });

  testWidgets(
    'a failed cache-size scan is not retained after leaving App Data',
    (tester) async {
      final storage = _ScanStorage();
      await _mountMore(tester, storage);
      await _open(tester, _appData);
      expect(storage.scans, hasLength(1));
      storage.scans.single.completeError(
        StateError('fixture unreadable cache'),
      );
      await tester.pumpAndSettle();
      expect(find.text(_calculating), findsNothing);
      expect(find.text(_clearCache), findsOneWidget);

      await _open(tester, _about);
      await _open(tester, _appData);
      expect(storage.scans, hasLength(2));
      expect(find.text(_calculating), findsOneWidget);
      storage.scans.last.complete(1024);
      await tester.pumpAndSettle();
      expect(_size('1.0 KB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
