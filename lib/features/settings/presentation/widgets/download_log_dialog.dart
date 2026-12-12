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
  final _feedback = GlobalKey();
  ({FileDownloadDiagnosticsV2 log, bool enabled})? _snapshotInputs;
  late Future<Directory> _directory;
  late Future<List<File>> _files;

  String text(String ar, String en) => ar;

  bool get _isCurrent =>
      mounted &&
      TickerMode.valuesOf(context).enabled &&
      ModalRoute.isCurrentOf(context) == true;

  // A directory and its listing are replaced together. Disallow actions from
  // stale rows, including in the frame before a requested refresh rebuilds.
  bool _owns(Future<List<File>> listing) =>
      _isCurrent && _snapshotInputs != null && identical(_files, listing);

  Future<void> run(
    Future<List<File>> listing,
    Future<void> Function() action, {
    bool refreshAfter = true,
    required String errorMessage,
  }) async {
    if (_busy || !_owns(listing)) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) _error = errorMessage;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (refreshAfter) _snapshotInputs = null;
        });
        if (_notice != null || _error != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_isCurrent || _busy) return;
            final message = _feedback.currentContext;
            if (message != null) {
              Scrollable.ensureVisible(message, alignment: .5);
            }
          });
        }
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
    final listing = _files;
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
                          listing,
                          () => ref
                              .read(generalSettingsProvider.notifier)
                              .setDownloadDiagnosticLog(value),
                          errorMessage: 'تعذّر حفظ إعداد التتبّع. حاول مجددًا.',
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
                      key: _error == null ? null : _feedback,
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
                  Semantics(
                    key: _feedback,
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        notice,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                FutureBuilder(
                  future: _directory,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const SizedBox.shrink();
                    }
                    if (snapshot.hasError) {
                      return Semantics(
                        liveRegion: true,
                        child: const Text('تعذّر عرض مسار السجل.'),
                      );
                    }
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
                                        listing,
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
                  future: listing,
                  builder: (context, snapshot) {
                    // A waiting FutureBuilder can still hold the last result or
                    // error, but neither belongs to this refresh.
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const LinearProgressIndicator();
                    }
                    if (snapshot.hasError) {
                      return Semantics(
                        liveRegion: true,
                        child: Text(
                          text(
                            'تعذّر قراءة مجلد log',
                            'Cannot read log folder',
                          ),
                        ),
                      );
                    }
                    final files = snapshot.requireData;
                    if (files.isEmpty) {
                      return Text(text('لا توجد سجلات بعد.', 'No logs yet.'));
                    }
                    return Column(
                      children: [
                        for (final file in files)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              file.uri.pathSegments.last,
                              semanticsLabel:
                                  'تصدير ${file.uri.pathSegments.last}',
                            ),
                            trailing: const Icon(Icons.save_alt),
                            onTap: _busy
                                ? null
                                : () => run(
                                    listing,
                                    () async {
                                      await log.flush();
                                      if (!_owns(listing)) return;
                                      await flushApp();
                                      if (!_owns(listing)) return;
                                      final bytes = await file.readAsBytes();
                                      if (!_owns(listing)) return;
                                      final destination =
                                          await FilePicker.saveFile(
                                            fileName:
                                                file.uri.pathSegments.last,
                                            bytes: bytes,
                                          );
                                      if (destination != null) {
                                        _notice = 'تم تصدير السجل.';
                                      }
                                    },
                                    errorMessage: 'تعذّر تصدير السجل. حدّث القائمة وحاول مجددًا.',
                                  ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          FutureBuilder(
            future: listing,
            builder: (context, snapshot) => TextButton(
              onPressed:
                  _busy || snapshot.connectionState != ConnectionState.done
                  ? null
                  : () {
                      if (_busy || !_owns(listing)) return;
                      setState(() {
                        _snapshotInputs = null;
                        _notice = null;
                        _error = null;
                      });
                    },
              child: Text(text('تحديث', 'Refresh')),
            ),
          ),
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    if (!_busy && _isCurrent) Navigator.pop(context);
                  },
            child: Text(text('إغلاق', 'Close')),
          ),
        ],
      ),
    );
  }
}
