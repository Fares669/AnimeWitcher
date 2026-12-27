import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _first = 'fixture:first';
const _second = 'fixture:second';
const _firstTitle = 'حكاية الجبال';
const _secondTitle = 'حكاية البحر';
const _entry = 'فتح التنزيلات';
const _ios = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
final _dock = find.byKey(const ValueKey<String>('downloads-selection-bar'));
final _clear = find.byKey(const ValueKey<String>('downloads-clear-selection'));
Finder _row(String id) => find.byKey(ValueKey<String>(id));

final class _MemoryQueue extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [
    for (final (id, title) in [(_first, _firstTitle), (_second, _secondTitle)])
      DownloadItem(
        task: DownloadTaskPresentation(
          taskId: id,
          url: 'https://downloads.invalid/$id',
          filename: 'fixture.mp4',
        ),
        item: MultimediaItem(
          title: title,
          url: '$id-series',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        ),
        episode: Episode(name: 'الحلقة الأولى', url: '$id-unit', episode: 1),
        status: TaskStatus.running,
        logicalId: id,
        progress: .4,
        totalBytes: 123000000,
        timestamp: 1,
        activeConnections: 2,
      ),
  ];

  @override
  Future<void> pauseDownload(String taskId) =>
      throw StateError('The fixture never pauses a transfer.');

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a row.');

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) =>
      throw StateError('The fixture never removes rows.');
}

Future<void> _open(WidgetTester t) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(_MemoryQueue.new),
        downloadProgressProvider.overrideWith((_) => const {}),
        downloadManagerV2Provider.overrideWith(
          (_) => throw StateError('There is no transfer in the fixture.'),
        ),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const DownloadsScreen(),
                  ),
                ),
                child: const Text(_entry),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text(_entry));
  await t.pumpAndSettle();
  expect(find.byType(DownloadsScreen), findsOneWidget);
  expect(_row(_first).hitTestable(), findsOneWidget);
  expect(_row(_second).hitTestable(), findsOneWidget);
}

bool _focusWithin(WidgetTester t, Finder target) {
  if (target.evaluate().length != 1) return false;
  final element = t.element(target);
  final focusContext = FocusManager.instance.primaryFocus?.context;
  var contains = identical(focusContext, element);
  focusContext?.visitAncestorElements((ancestor) {
    if (identical(ancestor, element)) contains = true;
    return !contains;
  });
  return contains;
}

Future<void> _tabTo(WidgetTester t, Finder target) async {
  for (var i = 0; i < 25 && !_focusWithin(t, target); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  expect(_focusWithin(t, target), isTrue);
}

Future<void> _shiftF10(WidgetTester t) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  try {
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
  } finally {
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  }
  await t.pumpAndSettle();
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'Queue resizes the selection dock and spacer without replacing the list',
    (t) async {
      await _open(t);
      await t.longPress(find.text(_firstTitle).hitTestable());
      await t.pumpAndSettle();
      final queue = find.byKey(const PageStorageKey('downloads-active-scroll'));
      final list = t.widget<ListView>(queue);

      for (final (size, compact) in [
        (const Size(520, 450), false),
        (const Size(520, 449), true),
        (const Size(519, 449), false),
        (const Size(568, 420), true),
      ]) {
        t.view.physicalSize = size;
        await t.pump(const Duration(milliseconds: 16));
        expect(
          t.getSize(_dock).height,
          compact ? lessThan(100) : greaterThan(100),
        );
        expect(size.height - t.getBottomRight(queue).dy, compact ? 100 : 148);
        expect(_clear.hitTestable(), findsOneWidget);
        expect(t.widget<ListView>(queue), same(list));
      }

      await t.tap(_clear);
      await t.pumpAndSettle();
      expect(_dock, findsNothing);
      expect(t.getBottomRight(queue).dy, 420);
    },
    variant: _ios,
  );

  testWidgets(
    'Queue keyboard selection retains the row after its focused button disappears',
    (t) async {
      await _open(t);
      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadsScreen)),
      )!;
      final row = _row(_second);
      final pause = find.descendant(
        of: row,
        matching: find.byTooltip(l10n.pause),
      );
      await _tabTo(t, pause);
      expect(_dock, findsNothing);
      await _shiftF10(t);

      expect(find.text('1 محدد').hitTestable(), findsOneWidget);
      expect(pause, findsNothing);
      final keepsFocus = _focusWithin(t, row);
      debugPrint('DOWNLOAD_QUEUE_SELECTION rowFocus=$keepsFocus');
      expect(keepsFocus, isTrue);
      expect(_focusWithin(t, _row(_first)), isFalse);

      // Reusing the selection shortcut must address the same row, never Pause
      // or removal. It should leave no selection dock after one activation.
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pumpAndSettle();
      expect(_dock, findsNothing);
      expect(_focusWithin(t, row), isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Queue touch selection and dismiss still work without a transfer action',
    (t) async {
      await _open(t);
      await t.longPress(find.text(_firstTitle).hitTestable());
      await t.pumpAndSettle();
      expect(find.text('1 محدد').hitTestable(), findsOneWidget);
      expect(_clear.hitTestable(), findsOneWidget);
      await t.tap(_clear);
      await t.pumpAndSettle();
      expect(_dock, findsNothing);
      expect(_row(_first).hitTestable(), findsOneWidget);
      expect(_row(_second).hitTestable(), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );
}
