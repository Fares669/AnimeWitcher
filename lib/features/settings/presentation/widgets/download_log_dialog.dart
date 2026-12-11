import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/services/download_v2/download_v2_diagnostics.dart';
import '../../../../core/services/download_v2/download_v2_provider.dart';
import 'download_log_app_flush.dart';
import '../general_settings_provider.dart';

class DownloadLogDialog extends ConsumerStatefulWidget {
  const DownloadLogDialog({super.key});
  @override
  ConsumerState<DownloadLogDialog> createState() => _DownloadLogDialogState();
}

class _DownloadLogDialogState extends ConsumerState<DownloadLogDialog> {
  bool _busy = false;
  String? _error;
  String? _notice;
  ({FileDownloadDiagnosticsV2 log, bool enabled})? _snapshotInputs;
  late Future<Directory> _directory;
  late Future<List<File>> _files;

  String text(String ar, String en) => ar;

  Future<void> run(
    Future<void> Function() action, {
    bool refreshAfter = true,
    String? errorMessage,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) {
        _error =
            errorMessage ??
            text(
              'تعذّر الوصول لملفات السجل أو حفظ الإعداد.',
              'Could not access log files or save the setting.',
            );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (refreshAfter) _snapshotInputs = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(
      generalSettingsProvider.select(
        (settings) => settings.downloadDiagnosticLog,
      ),
    );
    final log = ref.watch(downloadDiagnosticsFileV2Provider);
    final flushApp = ref.read(downloadLogAppFlushProvider);
    final inputs = (log: log, enabled: enabled);
    // Keep the same snapshot through UI rebuilds and while an export or
    // setting change is in flight. Refresh once after the action finishes.
    if (_snapshotInputs != inputs && !_busy) {
      _snapshotInputs = inputs;
      _directory = log.directory();
      _files = Future.wait([log.flush(), flushApp()])
          .then((_) => log.listFiles());
    }
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(
          text('سجل التطبيق والتنزيلات (Log)', 'Application and download logs'),
        ),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    text('تفعيل تتبع التنزيلات', 'Enable download tracing'),
                  ),
                  value: enabled,
                  onChanged: _busy
                      ? null
                      : (value) => run(
                          () => ref
                              .read(generalSettingsProvider.notifier)
                              .setDownloadDiagnosticLog(value),
                        ),
                ),
                Text(
                  text(
                    'سجل التطبيق app.jsonl يعمل تلقائيًا لتسجيل الأخطاء وبطء الطلبات والإطارات والتنقل والمزامنة. زر التتبع يتحكم بسجل التنزيلات فقط. كل الملفات في مجلد log بصيغة JSONL دون روابط أو كلمات مرور أو رموز دخول، مع حذف السجلات القديمة تلقائيًا عند تجاوز الحجم.',
                    'App logging runs automatically; this switch controls download tracing only. JSONL files share the log folder, exclude URLs and credentials, and rotate automatically.',
                  ),
                ),
                if (_error != null || log.lastError != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error ??
                            text(
                              'تعذّرت كتابة السجل. تحقق من مساحة التخزين.',
                              'Log write failed. Check available storage.',
                            ),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                if (_notice case final notice?)
                  Semantics(liveRegion: true, child: Text(notice)),
                FutureBuilder(
                  future: _directory,
                  builder: (context, snapshot) {
                    final path = snapshot.data?.path;
                    return path == null
                        ? const SizedBox.shrink()
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SelectableText(
                                path,
                                textDirection: TextDirection.ltr,
                              ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => run(
                                        () async {
                                          await Clipboard.setData(
                                            ClipboardData(text: path),
                                          );
                                          _notice = 'تم نسخ المسار.';
                                        },
                                        refreshAfter: false,
                                        errorMessage: 'تعذّر نسخ المسار. يمكنك تحديده يدويًا.',
                                      ),
                                child: Text(text('نسخ المسار', 'Copy path')),
                              ),
                            ],
                          );
                  },
                ),
                FutureBuilder(
                  future: _files,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Text(
                        text('تعذّر قراءة مجلد log', 'Cannot read log folder'),
                      );
                    }
                    final files = snapshot.data;
                    if (files == null) return const LinearProgressIndicator();
                    if (files.isEmpty) {
                      return Text(text('لا توجد سجلات بعد.', 'No logs yet.'));
                    }
                    return Column(
                      children: files
                          .map(
                            (file) => ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(file.uri.pathSegments.last),
                              trailing: const Icon(Icons.save_alt),
                              onTap: _busy
                                  ? null
                                  : () => run(() async {
                                      await log.flush();
                                      await flushApp();
                                      final bytes = await file.readAsBytes();
                                      final destination =
                                          await FilePicker.saveFile(
                                            fileName:
                                                file.uri.pathSegments.last,
                                            bytes: bytes,
                                          );
                                      if (destination != null) {
                                        _notice = 'تم تصدير السجل.';
                                      }
                                    }),
                            ),
                          )
                          .toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() => _snapshotInputs = null),
            child: Text(text('تحديث', 'Refresh')),
          ),
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(text('إغلاق', 'Close')),
          ),
        ],
      ),
    );
  }
}
