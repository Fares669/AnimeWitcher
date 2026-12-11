import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_account_models.dart';
import '../../../../core/account/animewitcher_title_report.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../shared/widgets/glass_dialog.dart';
import '../../../settings/presentation/account_screen.dart';

const animeWitcherReportLabel = 'الإبلاغ عن مشكلة';

Future<void> showAnimeWitcherReportDialog(
  BuildContext context,
  WidgetRef ref, {
  required AnimeWitcherTitleReportTarget target,
  required String title,
}) async {
  final service = ref.read(animeWitcherAccountServiceProvider);
  final notifications = ref.read(notificationServiceProvider);
  if (!service.isSignedIn) {
    notifications.showInfo(
      'سجّل الدخول لإرسال بلاغ عن هذا العمل.',
      icon: Icons.lock_outline_rounded,
    );
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(builder: (_) => const AnimeWitcherAccountScreen()),
    );
    if (!context.mounted || !service.isSignedIn) return;
  }
  final submit = service.beginTitleReport(target);
  final sent = await showGlassDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AnimeWitcherReportDialog(title: title, submit: submit),
  );
  if (sent == true && context.mounted) {
    notifications.showSuccess('تم إرسال البلاغ.');
  }
}

class AnimeWitcherReportDialog extends StatefulWidget {
  const AnimeWitcherReportDialog({
    super.key,
    required this.title,
    required this.submit,
  });

  final String title;
  final Future<void> Function(String) submit;

  @override
  State<AnimeWitcherReportDialog> createState() =>
      _AnimeWitcherReportDialogState();
}

class _AnimeWitcherReportDialogState extends State<AnimeWitcherReportDialog> {
  final _controller = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    final problem = _controller.text.trim();
    final invalid = animeWitcherReportProblemError(problem);
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.submit(problem);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = switch (error) {
          AnimeWitcherAccountException(
            code: 'session-changed' || 'not-signed-in',
          ) =>
            'تغيّر الحساب. أغلق البلاغ وافتحه من جديد.',
          _ => 'تعذّر إرسال البلاغ. حاول مرة أخرى.',
        };
      });
      return;
    }
    if (!mounted) return;
    final route = ModalRoute.of<bool>(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(true);
    } else {
      // A notification can cover the form while the network is in flight.
      // Complete the submitted form, never the unrelated foreground route.
      navigator.removeRoute(route, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: PopScope(
        canPop: !_sending,
        child: AlertDialog(
          scrollable: true,
          icon: const Icon(Icons.flag_outlined),
          title: const Text(animeWitcherReportLabel),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                enabled: !_sending,
                minLines: 2,
                maxLines: 4,
                maxLength: animeWitcherReportProblemLimit,
                decoration: InputDecoration(
                  labelText: 'وصف المشكلة',
                  hintText: 'ما الذي لم يعمل كما توقعت؟',
                  errorText: _error,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: _sending
                  ? null
                  : () => Navigator.of(context).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: _sending ? null : _send,
              child: _sending
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: 'جارٍ الإرسال',
                      ),
                    )
                  : const Text('إرسال البلاغ'),
            ),
          ],
        ),
      ),
    );
  }
}
