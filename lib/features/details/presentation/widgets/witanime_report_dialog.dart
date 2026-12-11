import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/extensions/providers/witanime_support_service.dart';
import '../../../../core/services/notification_service.dart';

Future<void> showWitanimeReportDialog(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  required String targetUrl,
  Future<bool> Function(Uri)? openLink,
}) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _WitanimeReportDialog(
      title: title,
      targetUrl: targetUrl,
      openLink: openLink,
    ),
  );
}

class _WitanimeReportDialog extends ConsumerStatefulWidget {
  const _WitanimeReportDialog({
    required this.title,
    required this.targetUrl,
    this.openLink,
  });

  final String title;
  final String targetUrl;
  final Future<bool> Function(Uri)? openLink;

  @override
  ConsumerState<_WitanimeReportDialog> createState() =>
      _WitanimeReportDialogState();
}

class _WitanimeReportDialogState extends ConsumerState<_WitanimeReportDialog> {
  WitanimeReportReason _reason = WitanimeReportReason.brokenStream;
  final TextEditingController _detailsController = TextEditingController();
  final _feedback = GlobalKey();
  bool _submitting = false;
  String? _error;

  void _showFailure(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _submitting = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _error == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final target = _feedback.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(target, alignment: 1);
      }
    });
  }

  /// A link/notification can open another route before a slow request finishes.
  /// Close only the dialog that owns this submission.
  void _closeReport() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  @override
  void dispose() {
    _detailsController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final WitanimeSubmissionResult result;
    try {
      result = await ref
          .read(witanimeSupportServiceProvider)
          .submitEpisodeReport(
            targetUrl: widget.targetUrl,
            reason: _reason,
            details: _detailsController.text,
          );
    } catch (_) {
      _showFailure('تعذر إرسال البلاغ. حاول مرة أخرى.');
      return;
    }
    if (!mounted) return;
    final notifications = ref.read(notificationServiceProvider);
    if (result.accepted) {
      _closeReport();
      notifications.showSuccess(result.message);
      return;
    }
    if (result.requiresBrowserVerification && result.fallbackUri != null) {
      if (ModalRoute.of(context)?.isCurrent != true) {
        // Do not open an external app over a screen the viewer navigated to.
        _showFailure(result.message);
        return;
      }
      bool opened;
      try {
        opened =
            await (widget.openLink?.call(result.fallbackUri!) ??
                launchUrl(
                  result.fallbackUri!,
                  mode: LaunchMode.externalApplication,
                ));
      } on Exception {
        opened = false;
      }
      if (!mounted) return;
      if (!opened) {
        _showFailure('تعذر فتح موقع Witanime.');
      } else {
        _closeReport();
        notifications.showInfo(result.message);
      }
      return;
    }
    _showFailure(result.message);
  }

  @override
  Widget build(BuildContext context) {
    const note = 'تفاصيل إضافية (اختياري)';
    final largeText = MediaQuery.textScalerOf(context).scale(16) > 20;
    return PopScope(
      canPop: !_submitting,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        title: Text('الإبلاغ عن مشكلة · ${widget.title}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RadioGroup<WitanimeReportReason>(
              groupValue: _reason,
              onChanged: (value) {
                if (!_submitting && value != null) {
                  setState(() {
                    if (_reason != value) _error = null;
                    _reason = value;
                  });
                }
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final option in WitanimeReportReason.values)
                    RadioListTile<WitanimeReportReason>(
                      enabled: !_submitting,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: option,
                      title: Text(option.label),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (largeText) ...[
              const ExcludeSemantics(child: Text(note)),
              const SizedBox(height: 8),
            ],
            Semantics(
              label: largeText ? note : null,
              child: TextField(
                controller: _detailsController,
                enabled: !_submitting,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: largeText ? null : note,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            if (_error case final message?) ...[
              const SizedBox(height: 8),
              Semantics(
                key: _feedback,
                liveRegion: true,
                child: Text(
                  message,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _submitting
                ? null
                : () {
                    if (!_submitting) _closeReport();
                  },
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: _submitting
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      semanticsLabel: 'جارٍ إرسال البلاغ',
                      strokeWidth: 2,
                    ),
                  )
                : const Text('إرسال البلاغ'),
          ),
        ],
      ),
    );
  }
}
