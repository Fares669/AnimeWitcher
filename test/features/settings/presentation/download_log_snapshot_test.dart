import 'dart:async';

import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/download_log_app_flush.dart';
import 'package:animewitcher/features/settings/presentation/widgets/download_log_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:file_picker/file_picker.dart';
// Follow the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/inert_download_logs.dart';
import '../../../support/memory_storage_service.dart';

const _capture = ValueKey('local-logs');
const _path = '/fixture/log';
const _file = 'download_v2.jsonl';
const _choose = 'سجل التنزيلات (Log)';
const _copied = 'تم نسخ المسار.';
const _exported = 'تم تصدير السجل.';
const _listError = 'تعذّر قراءة مجلد log';
const _pathError = 'تعذّر عرض مسار السجل.';
const _exportError = 'تعذّر تصدير السجل. حدّث القائمة وحاول مجددًا.';
const _toggleError = 'تعذّر حفظ إعداد التتبّع. حاول مجددًا.';
const _cover = 'واجهة أخرى';

final _dialog = find.byType(DownloadLogDialog);
final _fileRow = find.widgetWithText(ListTile, _file);
final _switch = find.descendant(
  of: _dialog,
  matching: find.byType(SwitchListTile),
);
final _copy = find.widgetWithText(TextButton, 'نسخ المسار');
final _refresh = find.widgetWithText(TextButton, 'تحديث');
final _close = find.widgetWithText(TextButton, 'إغلاق');

class _Logs extends GeneralSettingsNotifier {
  final app = FixtureLogFile(_file, [91, 93, 10]);
  late final folder = FixtureLogDirectory()..files.add(app);
  final picker = FixtureExportPicker();
  final clipboard = <String>[];
  final writes = <bool>[];
  final visible = ValueNotifier(true);
  Completer<void>? beforeRead;
  bool failSetting = false;
  bool failCopy = false;
  int flushes = 0;

  @override
  GeneralSettings build() => const GeneralSettings();

  @override
  Future<void> setDownloadDiagnosticLog(bool value) async {
    writes.add(value);
    if (failSetting) throw StateError('fixture storage error');
    state = state.copyWith(downloadDiagnosticLog: value);
  }

  Future<void> flush() async {
    flushes++;
    await beforeRead?.future;
  }
}

Future<void> _show(WidgetTester t, Finder f) async {
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.tap(f.hitTestable());
  await t.pumpAndSettle();
}

Future<_Logs> _open(
  WidgetTester t, {
  Size size = const Size(410, 820),
  double scale = 1,
  bool light = false,
  bool failList = false,
  bool failPath = false,
  int extraFiles = 0,
}) async {
  final n = _Logs();
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  addTearDown(n.visible.dispose);
  n.folder.failList = failList;
  if (failPath) n.folder.failNextOpen = true;
  for (var i = 0; i < extraFiles; i++) {
    n.folder.files.add(FixtureLogFile('z${i + 1}.jsonl', [10]));
  }
  final picker = FilePickerPlatform.instance;
  FilePickerPlatform.instance = n.picker;
  addTearDown(() => FilePickerPlatform.instance = picker);
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      if (n.failCopy) throw PlatformException(code: 'synthetic-copy-error');
      n.clipboard.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  final log = FileDownloadDiagnosticsV2(
    directoryProvider: n.folder.open,
    enabled: () => false,
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        generalSettingsProvider.overrideWith(() => n),
        downloadDiagnosticsFileV2Provider.overrideWithValue(log),
        downloadLogAppFlushProvider.overrideWithValue(n.flush),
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
              builder: (_, visible, body) =>
                  TickerMode(enabled: visible, child: body!),
            ),
          ),
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: SingleChildScrollView(
              child: SettingsScreen.buildSection(
                context,
                ref,
                SettingsSection.downloads,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  final tile = find.text(_choose);
  await _show(t, tile);
  await _tap(t, tile);
  expect(_dialog, findsOneWidget);
  return n;
}

Future<NavigatorState> _push(WidgetTester t) async {
  final nav = Navigator.of(t.element(_dialog));
  unawaited(
    nav.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text(_cover))),
    ),
  );
  await t.pumpAndSettle();
  expect(find.text(_cover), findsOneWidget);
  return nav;
}

Future<void> _expose(WidgetTester t, NavigatorState nav) async {
  nav.pop();
  await t.pumpAndSettle();
  expect(_dialog, findsOneWidget);
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  group('Log snapshot', () {
    testWidgets(
      'Refresh withdraws the previous copy target while the replacement path resolves',
      (t) async {
        final n = await _open(t);
        final gate = n.folder.openGate = Completer<void>();
        await t.tap(_refresh);
        await t.pump();
        final oldCopy = _copy.hitTestable().evaluate().length;
        final oldPath = find.text(_path).evaluate().length;
        gate.complete();
        await t.pumpAndSettle();
        expect((oldCopy, oldPath), (0, 0));
        await _tap(t, _copy);
        expect(n.clipboard, [_path]);
      },
    );
    testWidgets(
      'A rotated file has no tappable row while its successor is being enumerated',
      (t) async {
        final n = await _open(t);
        n.folder.files
          ..clear()
          ..add(FixtureLogFile('app.jsonl', [10]));
        final gate = n.beforeRead = Completer<void>();
        await t.tap(_refresh);
        await t.pump();
        final targets = _fileRow.hitTestable().evaluate().length;
        final loading = find.byType(LinearProgressIndicator).evaluate().length;
        gate.complete();
        await t.pumpAndSettle();
        expect((targets, loading), (0, 1));
        expect(_fileRow, findsNothing);
        expect(find.text('app.jsonl').hitTestable(), findsOneWidget);
        expect(n.app.readCalls, 0);
      },
    );
    testWidgets(
      'Refreshing after copying does not claim that the new path was already copied',
      (t) async {
        final n = await _open(t);
        await _tap(t, _copy);
        expect(find.text(_copied), findsOneWidget);
        n.folder.location = '/fixture/fresh';
        await _tap(t, _refresh);
        expect(find.text('/fixture/fresh'), findsOneWidget);
        expect(find.text(_copied), findsNothing);
        expect(n.clipboard, [_path]);
      },
    );
    testWidgets(
      'A stale copy callback cannot copy the previous folder after a successful refresh',
      (t) async {
        final n = await _open(t);
        final old = t.widget<TextButton>(_copy).onPressed!;
        n.folder.location = '/fixture/fresh';
        await _tap(t, _refresh);
        old();
        await t.pumpAndSettle();
        expect(n.clipboard, isEmpty);
        await _tap(t, _copy);
        expect(n.clipboard, ['/fixture/fresh']);
      },
    );
    testWidgets(
      'An old export callback cannot read a rotated file after refresh',
      (t) async {
        final n = await _open(t);
        final old = t.widget<ListTile>(_fileRow).onTap!;
        n.folder.files.clear();
        await _tap(t, _refresh);
        expect(find.text('لا توجد سجلات بعد.'), findsOneWidget);
        n.picker.completion.complete(null);
        old();
        await t.pumpAndSettle();
        expect(n.app.readCalls, 0);
        expect(n.picker.requests, isEmpty);
      },
    );
    testWidgets(
      'A folder-path failure offers recovery even if subsequent listing succeeds',
      (t) async {
        final n = await _open(t, failPath: true);
        expect(_fileRow, findsOneWidget);
        expect(find.text(_pathError), findsOneWidget);
        expect(_copy, findsNothing);
        expect(find.textContaining('fixture-open-error'), findsNothing);
        await _tap(t, _refresh);
        expect(find.text(_pathError), findsNothing);
        await _tap(t, _copy);
        expect(n.clipboard, [_path]);
      },
    );
    testWidgets(
      'Directory-list errors are announced without sacrificing a valid path',
      (t) async {
        final n = await _open(t, failList: true);
        final alert = find.text(_listError);
        expect(t.getSemantics(alert).flagsCollection.isLiveRegion, isTrue);
        await _tap(t, _copy);
        expect(n.clipboard, [_path]);
        n.folder.failList = false;
        await _tap(t, _refresh);
        expect(alert, findsNothing);
        expect(_fileRow.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'A retry replaces the previous list error with progress, not an obsolete failure',
      (t) async {
        final n = await _open(t, failList: true);
        final gate = n.beforeRead = Completer<void>();
        n.folder.failList = false;
        await t.tap(_refresh);
        await t.pump();
        final stale = find.text(_listError).evaluate().length;
        final loading = find.byType(LinearProgressIndicator).evaluate().length;
        gate.complete();
        await t.pumpAndSettle();
        expect((stale, loading), (0, 1));
        expect(_fileRow, findsOneWidget);
      },
    );
    testWidgets(
      'Two rapid refresh taps are coalesced until the existing listing has settled',
      (t) async {
        final n = await _open(t);
        final initial = n.folder.count;
        final gate = n.beforeRead = Completer<void>();
        await t.tap(_refresh);
        await t.pump();
        final second = t.widget<TextButton>(_refresh).onPressed;
        second?.call();
        await t.pump();
        gate.complete();
        await t.pumpAndSettle();
        expect(n.folder.count, (initial.$1 + 2, initial.$2 + 1));
        await _tap(t, _refresh);
        expect(n.folder.count, (initial.$1 + 4, initial.$2 + 2));
      },
    );
    testWidgets(
      'A disabled tracing checkbox is never enabled merely by exporting a file',
      (t) async {
        final n = await _open(t);
        n.picker.completion.complete(Uri.file('/fixture/export/file'));
        await _tap(t, _fileRow);
        expect(t.widget<SwitchListTile>(_switch).value, isFalse);
        expect(n.writes, isEmpty);
        expect(n.picker.requests.single.$2, [91, 93, 10]);
      },
    );
  });
  group('Log action', () {
    testWidgets(
      'Close from the previous dialog frame must not pop a newer page',
      (t) async {
        await _open(t);
        final close = t.widget<TextButton>(_close).onPressed!;
        final nav = await _push(t);
        close();
        await t.pumpAndSettle();
        expect(find.text(_cover), findsOneWidget);
        await _expose(t, nav);
        await _tap(t, _close);
        expect(_dialog, findsNothing);
      },
    );
    testWidgets(
      'A covered export command cannot open a picker from behind the next screen',
      (t) async {
        final n = await _open(t);
        final export = t.widget<ListTile>(_fileRow).onTap!;
        n.picker.completion.complete(null);
        final nav = await _push(t);
        export();
        await t.pumpAndSettle();
        expect(n.picker.requests, isEmpty);
        expect(n.app.readCalls, 0);
        await _expose(t, nav);
        await _tap(t, _fileRow);
        expect(n.picker.requests, hasLength(1));
      },
    );
    testWidgets(
      'A covered clipboard command cannot overwrite a later selection',
      (t) async {
        final n = await _open(t);
        final copy = t.widget<TextButton>(_copy).onPressed!;
        final nav = await _push(t);
        copy();
        await t.pumpAndSettle();
        expect(n.clipboard, isEmpty);
        await _expose(t, nav);
        await _tap(t, _copy);
        expect(n.clipboard, [_path]);
      },
    );
    testWidgets(
      'A hidden tracing switch does not save a preference from a stale tap',
      (t) async {
        final n = await _open(t);
        final toggle = t.widget<SwitchListTile>(_switch).onChanged!;
        n.visible.value = false;
        await t.pump();
        toggle(true);
        n.visible.value = true;
        await t.pumpAndSettle();
        expect(n.writes, isEmpty);
        await _tap(t, _switch);
        expect(n.writes, [true]);
      },
    );
    testWidgets(
      'A refresh captured before navigation cannot schedule another scan while hidden',
      (t) async {
        final n = await _open(t);
        final before = n.folder.count;
        final refresh = t.widget<TextButton>(_refresh).onPressed!;
        final nav = await _push(t);
        refresh();
        await t.pumpAndSettle();
        expect(n.folder.count, before);
        await _expose(t, nav);
        await _tap(t, _refresh);
        expect(n.folder.count, (before.$1 + 2, before.$2 + 1));
      },
    );
    testWidgets(
      'Leaving during the app flush cancels the not-yet-started file read',
      (t) async {
        final n = await _open(t);
        n.picker.completion.complete(null);
        final gate = n.beforeRead = Completer<void>();
        await t.tap(_fileRow);
        await t.pump();
        expect(n.app.readCalls, 0);
        final nav = await _push(t);
        gate.complete();
        await t.pumpAndSettle();
        expect(n.app.readCalls, 0);
        expect(n.picker.requests, isEmpty);
        await _expose(t, nav);
        expect(_close.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'Closing the owning route during a read prevents a late platform picker',
      (t) async {
        final n = await _open(t);
        n.picker.completion.complete(null);
        final gate = n.app.readGate = Completer<void>();
        final context = t.element(_dialog);
        final route = ModalRoute.of(context)!;
        final navigator = Navigator.of(context);
        await t.tap(_fileRow);
        await t.pump();
        expect(n.app.readCalls, 1);
        navigator.removeRoute(route);
        await t.pumpAndSettle();
        gate.complete();
        await t.pumpAndSettle();
        expect(_dialog, findsNothing);
        expect(n.picker.requests, isEmpty);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets('A retained close callback cannot interrupt a later export', (
      t,
    ) async {
      final n = await _open(t);
      final oldClose = t.widget<TextButton>(_close).onPressed!;
      await t.tap(_fileRow);
      await t.pump();
      oldClose();
      await t.pump();
      n.picker.completion.complete(null);
      await t.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      expect(n.picker.requests, hasLength(1));
      await _tap(t, _close);
      expect(_dialog, findsNothing);
    });
    testWidgets(
      'A completed picker result reaches its own dialog after temporary coverage',
      (t) async {
        final n = await _open(t);
        await t.tap(_fileRow);
        await t.pump();
        expect(n.picker.requests, hasLength(1));
        final nav = await _push(t);
        n.picker.completion.complete(Uri.file('/fixture/export/result'));
        await t.pumpAndSettle();
        expect(find.text(_cover), findsOneWidget);
        await _expose(t, nav);
        expect(find.text(_exported), findsOneWidget);
        expect(n.app.readCalls, 1);
      },
    );
  });
  group('Log presentation', () {
    testWidgets(
      'A screen reader hears Export rather than only an opaque filename',
      (t) async {
        await _open(t);
        final info = t.getSemantics(find.text(_file));
        expect(info.label, contains('تصدير'));
        expect(info.label, contains(_file));
        expect(info.flagsCollection.isButton, isTrue);
      },
    );
    testWidgets(
      'A failed export reports the failed operation and can be retried',
      (t) async {
        final n = await _open(t);
        n.app.failRead = true;
        await _tap(t, _fileRow);
        expect(find.text(_exportError), findsOneWidget);
        expect(n.picker.requests, isEmpty);
        expect(find.textContaining('fixture-read-error'), findsNothing);
        n.app.failRead = false;
        n.picker.completion.complete(Uri.file('/fixture/export/file'));
        await _show(t, _fileRow);
        await _tap(t, _fileRow);
        expect(find.text(_exported), findsOneWidget);
        expect(find.text(_exportError), findsNothing);
      },
    );
    testWidgets(
      'A failed tracing write never implies an export or a folder failure',
      (t) async {
        final n = await _open(t);
        n.failSetting = true;
        await _tap(t, _switch);
        expect(find.text(_toggleError), findsOneWidget);
        expect(t.widget<SwitchListTile>(_switch).value, isFalse);
        n.failSetting = false;
        await _show(t, _switch);
        await _tap(t, _switch);
        expect(t.widget<SwitchListTile>(_switch).value, isTrue);
        expect(n.writes, [true, true]);
      },
    );
    testWidgets(
      'After exporting the last visible row the result itself is visible on a narrow phone',
      (t) async {
        final n = await _open(
          t,
          size: const Size(320, 620),
          scale: 1.6,
          extraFiles: 5,
        );
        await _show(t, _fileRow);
        n.picker.completion.complete(Uri.file('/fixture/export/item'));
        await _tap(t, _fileRow);
        await captureArabicSurface(t, _capture, 'log-export-result');
        expect(find.text(_exported).hitTestable(), findsOneWidget);
        expect(_close.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'The viewer can actually read a failed copy reason when the path is scrolled down',
      (t) async {
        final n = await _open(t, size: const Size(320, 560), scale: 1.8);
        await _show(t, _copy);
        n.failCopy = true;
        await _tap(t, _copy);
        expect(
          find.textContaining('تعذّر نسخ المسار').hitTestable(),
          findsOneWidget,
        );
        expect(_refresh.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'A landscape log dialog still allows tracing and exporting at 200 percent text',
      (t) async {
        final n = await _open(
          t,
          size: const Size(670, 290),
          scale: 2,
          light: true,
        );
        await captureArabicSurface(t, _capture, 'log-landscape');
        expect(t.takeException(), isNull);
        await _show(t, _switch);
        await _tap(t, _switch);
        expect(n.writes, [true]);
        await _show(t, _fileRow);
        n.picker.completion.complete(null);
        await _tap(t, _fileRow);
        expect(n.picker.requests.single.$1, _file);
        expect(_close.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'A fresh retry clears a local clipboard error without copying on its own',
      (t) async {
        final n = await _open(t);
        n.failCopy = true;
        await _tap(t, _copy);
        expect(find.textContaining('تعذّر نسخ المسار'), findsOneWidget);
        await _tap(t, _refresh);
        expect(find.textContaining('تعذّر نسخ المسار'), findsNothing);
        expect(n.clipboard, isEmpty);
      },
    );
    testWidgets(
      'Canceling export never shows the previous copy success as a save result',
      (t) async {
        final n = await _open(t);
        await _tap(t, _copy);
        expect(find.text(_copied), findsOneWidget);
        n.picker.completion.complete(null);
        await _show(t, _fileRow);
        await _tap(t, _fileRow);
        expect(find.text(_exported), findsNothing);
        expect(find.text(_copied), findsNothing);
        expect(n.clipboard, [_path]);
      },
    );
  });
}
