import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/widgets/download_log_dialog.dart';
import 'package:animewitcher/features/settings/presentation/widgets/download_log_app_flush.dart';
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

Future<(_LogDirectory, _ExportPicker)> _openLogDialog(
  WidgetTester tester,
) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final directory = _LogDirectory()
    ..files.add(_LogFile('app.jsonl', [123, 125, 10]));
  final picker = _ExportPicker();
  final original = FilePickerPlatform.instance;
  FilePickerPlatform.instance = picker;
  addTearDown(() => FilePickerPlatform.instance = original);
  final storage = MemoryStorageService();
  final log = FileDownloadDiagnosticsV2(
    directoryProvider: directory.open,
    enabled: storage.getDownloadDiagnosticLog,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        downloadDiagnosticsFileV2Provider.overrideWithValue(log),
        downloadLogAppFlushProvider.overrideWithValue(() async {}),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const DownloadLogDialog(),
                ),
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('فتح'));
  await tester.pumpAndSettle();
  return (directory, picker);
}

void main() {
  testWidgets(
    '1079 log folder stays legible left-to-right within Arabic Settings',
    (t) async {
      await _openLogDialog(t);
      final path = t.widget<SelectableText>(find.byType(SelectableText));
      expect(path.textDirection, TextDirection.ltr);
    },
  );

  testWidgets(
    '1080 copying the log path confirms the copied value without refreshing disk',
    (t) async {
      final (directory, _) = await _openLogDialog(t);
      final before = directory.count;
      final sent = <Object?>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') sent.add(call.arguments);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.tap(find.text('نسخ المسار'));
      await t.pumpAndSettle();
      expect(sent.single, {'text': '/fixture/log'});
      expect(find.text('تم نسخ المسار.'), findsOneWidget);
      expect(directory.count, before);
    },
  );

  testWidgets(
    '1081 clipboard failure lets the viewer recover without an unhandled exception',
    (t) async {
      await _openLogDialog(t);
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          throw PlatformException(code: 'fixture-not-available');
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.tap(find.text('نسخ المسار'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        find.text('تعذّر نسخ المسار. يمكنك تحديده يدويًا.'),
        findsOneWidget,
      );
      expect(find.text('/fixture/log'), findsOneWidget);
      expect(find.text('تم نسخ المسار.'), findsNothing);
    },
  );

  testWidgets(
    '1082 repeated taps cannot open two simultaneous export pickers',
    (t) async {
      final (_, picker) = await _openLogDialog(t);
      final point = t.getCenter(find.text('app.jsonl'));
      await t.tapAt(point);
      await t.tapAt(point);
      await t.pumpAndSettle();
      expect(picker.requests, hasLength(1));
      expect(picker.requests.single.$1, 'app.jsonl');
      expect(picker.requests.single.$2, [123, 125, 10]);
      picker.completion.complete(null);
      await t.pumpAndSettle();
    },
  );

  testWidgets('1083 platform Back cannot strand a pending log export', (
    t,
  ) async {
    final (_, picker) = await _openLogDialog(t);
    await t.tap(find.text('app.jsonl'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(DownloadLogDialog), findsOneWidget);
    picker.completion.complete(null);
    await t.pumpAndSettle();
    await t.tap(find.text('إغلاق'));
    await t.pumpAndSettle();
    expect(find.byType(DownloadLogDialog), findsNothing);
  });

  testWidgets(
    '1084 a successful native export reports success only after a destination is chosen',
    (t) async {
      final (_, picker) = await _openLogDialog(t);
      await t.tap(find.text('app.jsonl'));
      await t.pumpAndSettle();
      expect(find.text('تم تصدير السجل.'), findsNothing);
      picker.completion.complete(Uri.file('/fixture/export/app.jsonl'));
      await t.pumpAndSettle();
      expect(find.text('تم تصدير السجل.'), findsOneWidget);
    },
  );

  testWidgets(
    '1085 a canceled export keeps logs visible and does not report a save',
    (t) async {
      final (_, picker) = await _openLogDialog(t);
      await t.tap(find.text('app.jsonl'));
      await t.pumpAndSettle();
      picker.completion.complete(null);
      await t.pumpAndSettle();
      expect(find.text('تم تصدير السجل.'), findsNothing);
      expect(find.text('app.jsonl').hitTestable(), findsOneWidget);
      expect(find.text('إغلاق').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
