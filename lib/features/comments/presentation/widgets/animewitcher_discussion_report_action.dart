import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_account_models.dart';
import '../../../../core/account/animewitcher_account_service.dart';
import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/account/animewitcher_discussion_report.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/account_avatar_button.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';

/// Reports a published native post after the viewer is signed in.
class AnimeWitcherDiscussionReportAction extends ConsumerStatefulWidget {
  const AnimeWitcherDiscussionReportAction({
    super.key,
    required this.comment,
    this.useOverflowMenu = false,
  });

  final AnimeWitcherComment comment;

  /// Preserves the familiar history-card ellipsis without exposing private
  /// edit/delete actions on another person's profile.
  final bool useOverflowMenu;

  @override
  ConsumerState<AnimeWitcherDiscussionReportAction> createState() =>
      _AnimeWitcherDiscussionReportActionState();
}

typedef _ReportMenuSelection = ({
  String path,
  String author,
  AnimeWitcherAccountService service,
  Object? session,
  bool signedIn,
});

class _AnimeWitcherDiscussionReportActionState
    extends ConsumerState<AnimeWitcherDiscussionReportAction> {
  bool _opening = false;

  Future<void> _open() async {
    if (_opening || ModalRoute.of(context)?.isCurrent != true) return;
    final notifications = ref.read(notificationServiceProvider);
    final comment = widget.comment;
    setState(() => _opening = true);
    try {
      var service = ref.read(animeWitcherAccountServiceProvider);
      if (!service.isSignedIn) {
        notifications.showInfo(
          _reportErrorText(context, 'not-signed-in'),
          icon: Icons.lock_outline_rounded,
        );
        await openAccountScreen(context);
        if (!mounted || widget.comment.path != comment.path) return;
        service = ref.read(animeWitcherAccountServiceProvider);
        if (!service.isSignedIn || service.ownsComment(comment)) return;
      }
      final title = _reportTitle(context, comment);
      final submit = service.beginDiscussionReport(comment);
      final sent = await showModalOverTaskbar<bool>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => _DiscussionReportSheet(title: title, submit: submit),
      );
      if (sent == true && mounted) {
        notifications.showSuccess(
          appText(context, english: 'Report sent.', arabic: 'تم التبليغ.'),
        );
      }
    } on AnimeWitcherAccountException catch (error) {
      if (mounted) {
        notifications.showError(_reportErrorText(context, error.code));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final comment = widget.comment;
    if (!animeWitcherCanReportDiscussion(comment)) {
      return const SizedBox.shrink();
    }
    // Rebuild the affordance on sign-in, sign-out, and account switches, not
    // every profile edit or sync. The service independently checks at submit.
    ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => state.asData?.value.profile?.documentId,
      ),
    );
    final service = ref.watch(animeWitcherAccountServiceProvider);
    if (service.isSignedIn && service.ownsComment(comment)) {
      return const SizedBox.shrink();
    }
    if (widget.useOverflowMenu) {
      return PopupMenuButton<_ReportMenuSelection>(
        tooltip: appText(
          context,
          english: 'More actions',
          arabic: 'المزيد من الخيارات',
        ),
        enabled: !_opening,
        itemBuilder: (menuContext) => [
          PopupMenuItem<_ReportMenuSelection>(
            // Retain the target and session at menu-open time. The widget's
            // onSelected may otherwise be replaced while the menu is visible.
            value: (
              path: comment.path,
              author: comment.userId,
              service: service,
              session: service.animeLibrarySessionIdentity,
              signedIn: service.isSignedIn,
            ),
            child: Row(
              children: [
                const Icon(Icons.flag_outlined, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(_reportTitle(menuContext, comment))),
              ],
            ),
          ),
        ],
        onSelected: (choice) {
          if (!mounted ||
              choice.path != widget.comment.path ||
              choice.author != widget.comment.userId ||
              !animeWitcherCanReportDiscussion(widget.comment)) {
            return;
          }
          final active = ref.read(animeWitcherAccountServiceProvider);
          if (!identical(active, choice.service) ||
              active.animeLibrarySessionIdentity != choice.session ||
              active.isSignedIn != choice.signedIn ||
              active.ownsComment(widget.comment)) {
            return;
          }
          unawaited(_open());
        },
      );
    }
    return IconButton(
      tooltip: _reportTitle(context, comment),
      icon: const Icon(Icons.flag_outlined, size: 20),
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      onPressed: _opening ? null : _open,
    );
  }
}

String _reportTitle(BuildContext context, AnimeWitcherComment comment) {
  if (comment.path.endsWith('/replies/${comment.id}')) {
    return appText(context, english: 'Report reply', arabic: 'الإبلاغ عن رد');
  }
  return comment.isReview
      ? appText(
          context,
          english: 'Report review',
          arabic: 'الإبلاغ عن مراجعة',
        )
      : appText(
          context,
          english: 'Report comment',
          arabic: 'الإبلاغ عن تعليق',
        );
}

String _reportErrorText(BuildContext context, String? code) => switch (code) {
  'session-changed' => appText(
    context,
    english: 'Your account changed. Close and reopen the report.',
    arabic: 'تغيّر الحساب. أغلق البلاغ وافتحه من جديد.',
  ),
  'not-signed-in' || 'invalid-session' => appText(
    context,
    english: 'Sign in to AnimeWitcher to report this content.',
    arabic: 'سجّل الدخول إلى AnimeWitcher لإرسال البلاغ.',
  ),
  'invalid-report-target' => appText(
    context,
    english: 'This content cannot be reported.',
    arabic: 'لا يمكن الإبلاغ عن هذا المحتوى.',
  ),
  'permission-denied' => appText(
    context,
    english: 'AnimeWitcher did not allow this report.',
    arabic: 'لم يسمح AnimeWitcher بإرسال هذا البلاغ.',
  ),
  _ => appText(
    context,
    english: 'Could not send the report. Try again.',
    arabic: 'فشل إرسال البلاغ. حاول مرة أخرى.',
  ),
};

class _DiscussionReportSheet extends StatefulWidget {
  const _DiscussionReportSheet({required this.title, required this.submit});

  final String title;
  final Future<void> Function(AnimeWitcherDiscussionReportReason) submit;

  @override
  State<_DiscussionReportSheet> createState() => _DiscussionReportSheetState();
}

class _DiscussionReportSheetState extends State<_DiscussionReportSheet> {
  AnimeWitcherDiscussionReportReason? _reason;
  bool _sending = false;
  bool _finished = false;
  bool _blocked = false;
  String? _error;

  void _cancel() {
    if (_sending || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _finished = true;
    Navigator.of(context).pop();
  }

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null ||
        _sending ||
        _blocked ||
        _finished ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.submit(reason);
    } catch (error) {
      if (!mounted) return;
      final code = error is AnimeWitcherAccountException ? error.code : null;
      setState(() {
        _sending = false;
        _blocked = const {
          'session-changed',
          'not-signed-in',
          'invalid-session',
          'invalid-report-target',
          'permission-denied',
        }.contains(code);
        _error = _reportErrorText(context, code);
      });
      return;
    }
    if (!mounted) return;
    final route = ModalRoute.of<bool>(context);
    if (route == null || !route.isActive) return;
    _finished = true;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(true);
    } else {
      // A new notification can open while the report is in flight. Never
      // dismiss that unrelated screen when the write finishes.
      navigator.removeRoute(route, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final media = MediaQuery.of(context);
    final error = _error;
    return PopScope(
      canPop: !_sending,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (media.size.height - media.padding.top - 12)
                .clamp(0.0, 620.0)
                .toDouble(),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(11),
                        child: Icon(
                          Icons.flag_outlined,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            appText(
                              context,
                              english: 'Choose a reason for your report',
                              arabic: 'اختر سبب الإبلاغ',
                            ),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                for (final reason in AnimeWitcherDiscussionReportReason.values)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _ReasonTile(
                      reason: reason,
                      selected: _reason == reason,
                      onTap: _sending || _blocked
                          ? null
                          : () => setState(() {
                              _reason = reason;
                              _error = null;
                            }),
                    ),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 6),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        error,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.error,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    TextButton(
                      onPressed: _sending ? null : _cancel,
                      child: Text(
                        appText(context, english: 'Cancel', arabic: 'إلغاء'),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _reason == null || _sending || _blocked
                          ? null
                          : _send,
                      icon: _sending
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.flag_outlined, size: 18),
                      label: Text(
                        _sending
                            ? appText(
                                context,
                                english: 'Sending report…',
                                arabic: 'جارٍ إرسال البلاغ…',
                              )
                            : appText(
                                context,
                                english: 'Send report',
                                arabic: 'إرسال البلاغ',
                              ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReasonTile extends StatelessWidget {
  const _ReasonTile({
    required this.reason,
    required this.selected,
    required this.onTap,
  });

  final AnimeWitcherDiscussionReportReason reason;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, label, description) = switch (reason) {
      AnimeWitcherDiscussionReportReason.spoiler => (
        Icons.visibility_off_outlined,
        appText(context, english: 'Spoiler', arabic: 'حرق الأحداث'),
        appText(
          context,
          english: 'Reveals part of the story without a warning.',
          arabic: 'كشف تفاصيل مهمة من القصة دون تحذير',
        ),
      ),
      AnimeWitcherDiscussionReportReason.offense => (
        Icons.gpp_bad_outlined,
        appText(context, english: 'Abuse', arabic: 'إساءة'),
        appText(
          context,
          english: 'Insults, bullying, or hate speech.',
          arabic: 'شتائم أو تنمّر أو خطاب كراهية',
        ),
      ),
      AnimeWitcherDiscussionReportReason.spam => (
        Icons.forum_outlined,
        appText(context, english: 'Off-topic', arabic: 'خارج الموضوع'),
        appText(
          context,
          english: 'Content unrelated to the discussion.',
          arabic: 'محتوى لا علاقة له بالنقاش',
        ),
      ),
    };

    return Material(
      color: selected ? colors.secondaryContainer : colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        side: BorderSide(
          color: selected ? colors.primary : colors.outlineVariant,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: onTap,
        enabled: onTap != null,
        selected: selected,
        selectedColor: colors.onSecondaryContainer,
        leading: Icon(icon),
        title: Text(label),
        subtitle: Text(description),
        trailing: Icon(
          selected ? Icons.check_circle_rounded : Icons.circle_outlined,
          size: 20,
          color: selected ? colors.primary : colors.outline,
        ),
      ),
    );
  }
}
