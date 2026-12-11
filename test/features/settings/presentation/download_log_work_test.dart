import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/download_log_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LogFile implements File {
  _LogFile(this.name, this.content);

  final String name;
  final List<int> content;
  int readCalls = 0;

  @override
  String get path => '/fixture/log/$name';

  @override
  Uri get uri => Uri.file(path);

  @override
  Future<Uint8List> readAsBytes() async {
    readCalls++;
    return Uint8List.fromList(content);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LogDirectory implements Directory {
  final files = <File>[];
  int starts = 0;
  int listings = 0;
  bool failList = false;

  Future<Directory> open() async {
    starts++;
    return this;
  }

  (int, int) get count => (starts, listings);

  @override
  String get path => '/fixture/log';

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    listings++;
    return failList
        ? Stream.error(const FileSystemException('fixture list failed'))
        : Stream.fromIterable(files);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ExportPicker extends FilePickerPlatform {
  final completion = Completer<Uri?>();
  final requests = <(String, List<int>)>[];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    requests.add((fileName, bytes.toList()));
    return completion.future;
  }
}

(int, int) _delta((int, int) before, (int, int) after) =>
    (after.$1 - before.$1, after.$2 - before.$2);

void main() {
  testWidgets(
    'Arabic Settings log counts deliberate refreshes and preserves export',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final directory = _LogDirectory();
      final app = _LogFile('app.jsonl', [123, 125, 10]);
      final download = _LogFile('download_v2.jsonl', [91, 93, 10]);
      directory.files.addAll([app, download]);

      final picker = _ExportPicker();
      final originalPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = originalPicker);
      final storage = MemoryStorageService();
      final log = FileDownloadDiagnosticsV2(
        directoryProvider: directory.open,
        enabled: storage.getDownloadDiagnosticLog,
      );
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          appVersionProvider.overrideWith((_) async => 'fixture version'),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
          downloadDiagnosticsFileV2Provider.overrideWithValue(log),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final launcher = find.text('سجل التنزيلات (Log)');
      await tester.dragUntilVisible(
        launcher,
        find.byType(Scrollable).first,
        const Offset(0, -330),
      );
      await Scrollable.ensureVisible(tester.element(launcher), alignment: 0.45);
      await tester.pumpAndSettle();
      expect(directory.count, (0, 0));
      await tester.tap(launcher);
      await tester.pumpAndSettle();
      expect(find.byType(DownloadLogDialog), findsOneWidget);
      expect(find.text('/fixture/log'), findsOneWidget);
      expect(find.text('app.jsonl'), findsOneWidget);
      expect(find.text('download_v2.jsonl'), findsOneWidget);
      expect(directory.count, (2, 1));
      final initialTop = tester.getTopLeft(find.text('download_v2.jsonl'));
      expect(
        initialTop.dy,
        lessThan(tester.getTopLeft(find.text('app.jsonl')).dy),
      );

      await tester.tap(find.text('نسخ المسار'));
      await tester.pumpAndSettle();
      expect(copied, ['/fixture/log']);
      expect(directory.count, (2, 1));

      final notifier = container.read(generalSettingsProvider.notifier);
      final originalDialog = tester.widget<AlertDialog>(
        find.byType(AlertDialog),
      );
      const stock = bool.fromEnvironment('SETTINGS_LOG_STOCK');
      final beforeSettings = directory.count;
      // An intentional copy-status message can change layout once. Unrelated
      // provider updates must not move any row of the settled log dialog.
      final settledTop = tester.getTopLeft(find.text('download_v2.jsonl'));
      for (var i = 0; i < 12; i++) {
        await notifier.setDownloadConcurrency(i.isEven ? 3 : 1);
        await tester.pumpAndSettle();
      }
      final settings = _delta(beforeSettings, directory.count);
      expect(settings, stock ? (24, 12) : (0, 0));
      final postSettingsDialog = tester.widget<AlertDialog>(
        find.byType(AlertDialog),
      );
      expect(identical(originalDialog, postSettingsDialog), !stock);
      expect(tester.getTopLeft(find.text('download_v2.jsonl')), settledTop);

      final toggle = find.byType(SwitchListTile);
      expect(tester.widget<SwitchListTile>(toggle).value, false);
      final beforeToggle = directory.count;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(storage.getDownloadDiagnosticLog(), isTrue);
      expect(tester.widget<SwitchListTile>(toggle).value, true);
      final switched = _delta(beforeToggle, directory.count);
      // Allow stock to batch its transient state updates into one Flutter frame.
      if (stock) {
        expect(switched.$2, greaterThanOrEqualTo(1));
      } else {
        expect(switched, (2, 1));
      }

      final beforeRefresh = directory.count;
      final refresh = find.text('تحديث');
      directory.files.add(_LogFile('new.jsonl', [10]));
      expect(find.text('new.jsonl'), findsNothing);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('new.jsonl'), findsOneWidget);
      final refreshed = _delta(beforeRefresh, directory.count);
      expect(refreshed, (2, 1));

      final beforeExport = directory.count;
      await tester.tap(find.text('download_v2.jsonl'));
      await tester.pumpAndSettle();
      expect(picker.requests, hasLength(1));
      expect(picker.requests.single.$1, 'download_v2.jsonl');
      expect(picker.requests.single.$2, [91, 93, 10]);
      expect(download.readCalls, 1);
      expect(app.readCalls, 0);
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
      final pendingExport = _delta(beforeExport, directory.count);
      expect(pendingExport, stock ? (2, 1) : (0, 0));
      picker.completion.complete(Uri.file('/fixture/export/download.jsonl'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNotNull);
      final doneExport = _delta(beforeExport, directory.count);
      expect(doneExport, stock ? (4, 2) : (2, 1));

      directory.failList = true;
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('تعذّر قراءة مجلد log'), findsOneWidget);
      expect(find.text('/fixture/log'), findsOneWidget);
      directory.failList = false;
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('تعذّر قراءة مجلد log'), findsNothing);
      expect(find.text('new.jsonl'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
      expect(find.byType(DownloadLogDialog), findsNothing);
      final beforeReopen = directory.count;
      await tester.tap(launcher);
      await tester.pumpAndSettle();
      expect(find.text('new.jsonl'), findsOneWidget);
      expect(_delta(beforeReopen, directory.count), (2, 1));

      print(
        'SETTINGS_LOG source_updates=$settings toggle=$switched '
        'refresh=$refreshed export_pending=$pendingExport export_total=$doneExport',
      );
    },
  );
}
