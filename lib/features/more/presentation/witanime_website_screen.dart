import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/account/witanime_account_models.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/extensions/providers/witanime_support_service.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../settings/presentation/widgets/settings_widgets.dart';
import '../../settings/presentation/widgets/witanime_auth_webview_screen.dart';
import 'more_sidebar_shell.dart';

class WitanimeWebsiteScreen extends StatelessWidget {
  const WitanimeWebsiteScreen({super.key, this.openLink});

  final Future<bool> Function(Uri)? openLink;

  static const _account = [
    (Icons.login_rounded, 'تسجيل الدخول', 'Sign in', '/login'),
    (
      Icons.person_add_alt_1_rounded,
      'إنشاء حساب',
      'Create account',
      '/register',
    ),
    (
      Icons.lock_reset_rounded,
      'استعادة كلمة المرور',
      'Reset password',
      '/forgot-password',
    ),
    (Icons.person_outline_rounded, 'الملف الشخصي', 'Profile', '/profile'),
    (
      Icons.bookmarks_outlined,
      'القوائم والمفضلة',
      'Lists and favorites',
      '/profile/lists',
    ),
  ];
  static const _support = [
    (Icons.add_to_queue_rounded, 'طلب أنمي', 'Request anime', '/request'),
    (Icons.mail_outline_rounded, 'التواصل', 'Contact', '/contact'),
    (Icons.description_outlined, 'شروط الاستخدام', 'Terms of use', '/terms'),
    (
      Icons.privacy_tip_outlined,
      'سياسة الخصوصية',
      'Privacy policy',
      '/privacy',
    ),
    (Icons.copyright_rounded, 'حقوق الملكية', 'Copyright', '/dmca'),
  ];

  static WitanimeAuthAction? _authActionForPath(String path) => switch (path) {
    '/login' => WitanimeAuthAction.signIn,
    '/register' => WitanimeAuthAction.register,
    '/forgot-password' => WitanimeAuthAction.forgotPassword,
    _ => null,
  };

  Future<void> _open(BuildContext context, String path) async {
    final authAction = _authActionForPath(path);
    if (openLink == null &&
        authAction != null &&
        WitanimeAuthWebViewScreen.isSupported) {
      final result = await WitanimeAuthWebViewScreen.open(
        context,
        action: authAction,
      );
      if (!context.mounted || result == null) return;
      try {
        ProviderScope.containerOf(context, listen: false)
            .read(notificationServiceProvider)
            .showSuccess(
              appText(
                context,
                english:
                    'Witanime account linked: ${result.profile.displayName}',
                arabic: 'تم ربط حساب Witanime: ${result.profile.displayName}',
              ),
            );
      } catch (_) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              appText(
                context,
                english:
                    'Witanime account linked: ${result.profile.displayName}',
                arabic: 'تم ربط حساب Witanime: ${result.profile.displayName}',
              ),
            ),
          ),
        );
      }
      return;
    }

    final uri = WitanimeProvider.websiteUri(path);
    try {
      final opened =
          await (openLink?.call(uri) ??
              launchUrl(uri, mode: LaunchMode.externalApplication));
      if (opened) return;
    } on Exception {
      // The platform may be unable to launch a browser.
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          appText(
            context,
            english: 'Could not open the Witanime website.',
            arabic: 'تعذر فتح موقع Witanime.',
          ),
        ),
      ),
    );
  }

  Future<void> _openSupportForm(
    BuildContext context, {
    required String path,
    required String title,
    required String primaryLabel,
    required String primaryKey,
  }) async {
    ProviderContainer? container;
    try {
      container = ProviderScope.containerOf(context, listen: false);
    } catch (_) {
      await _open(context, path);
      return;
    }
    if (!context.mounted) return;
    final activeContainer = container;
    final english = appUsesEnglish(context);
    await showDialog<void>(
      context: context,
      builder: (_) => _WitanimeSupportFormDialog(
        title: title,
        primaryLabel: primaryLabel,
        onSubmit: (primary, message) async {
          final result = await activeContainer
              .read(witanimeSupportServiceProvider)
              .submitSupportForm(
                path: path,
                fields: {
                  primaryKey: primary,
                  if (message.isNotEmpty) 'message': message,
                },
              );
          if (result.accepted) {
            activeContainer
                .read(notificationServiceProvider)
                .showSuccess(
                  english ? 'Request sent to Witanime.' : result.message,
                );
            return true;
          }
          if (result.requiresBrowserVerification) {
            if (context.mounted) await _open(context, path);
            return true;
          }
          activeContainer
              .read(notificationServiceProvider)
              .showError(
                english
                    ? 'Could not send this form to Witanime. Try again or use the official website.'
                    : result.message,
              );
          return false;
        },
      ),
    );
  }

  Widget _group(
    BuildContext context,
    String title,
    List<(IconData, String, String, String)> actions,
  ) => SettingsGroup(
    title: title,
    children: [
      for (var i = 0; i < actions.length; i++)
        SettingsTile(
          icon: actions[i].$1,
          title: appUsesEnglish(context) ? actions[i].$3 : actions[i].$2,
          trailing: const Icon(Icons.open_in_new_rounded, size: 18),
          onTap: () => _open(context, actions[i].$4),
          isLast: i == actions.length - 1,
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final embedded = MorePaneScope.of(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar(
        title: 'Witanime',
        canPop: !embedded && Navigator.of(context).canPop(),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          appPageHeaderContentTopInset(context) + 12,
          16,
          100,
        ),
        children: [
          _group(
            context,
            appText(
              context,
              english: 'Witanime account on the website',
              arabic: 'حساب Witanime على الموقع',
            ),
            _account,
          ),
          const SizedBox(height: 16),
          _group(
            context,
            appText(context, english: 'Support', arabic: 'الدعم'),
            _support,
          ),
          const SizedBox(height: 16),
          SettingsGroup(
            title: appText(
              context,
              english: 'Support forms in the app',
              arabic: 'نماذج الدعم داخل التطبيق',
            ),
            children: [
              SettingsTile(
                icon: Icons.add_to_queue_rounded,
                title: appText(
                  context,
                  english: 'Request anime in the app',
                  arabic: 'طلب أنمي من التطبيق',
                ),
                onTap: () => _openSupportForm(
                  context,
                  path: '/request',
                  title: appText(
                    context,
                    english: 'Request anime',
                    arabic: 'طلب أنمي',
                  ),
                  primaryLabel: appText(
                    context,
                    english: 'Anime title',
                    arabic: 'اسم الأنمي',
                  ),
                  primaryKey: 'title',
                ),
              ),
              SettingsTile(
                icon: Icons.support_agent_rounded,
                title: appText(
                  context,
                  english: 'Contact support in the app',
                  arabic: 'مراسلة الدعم من التطبيق',
                ),
                onTap: () => _openSupportForm(
                  context,
                  path: '/contact',
                  title: appText(
                    context,
                    english: 'Contact Witanime',
                    arabic: 'التواصل مع Witanime',
                  ),
                  primaryLabel: appText(
                    context,
                    english: 'Subject',
                    arabic: 'الموضوع',
                  ),
                  primaryKey: 'subject',
                ),
                isLast: true,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WitanimeSupportFormDialog extends StatefulWidget {
  const _WitanimeSupportFormDialog({
    required this.title,
    required this.primaryLabel,
    required this.onSubmit,
  });

  final String title;
  final String primaryLabel;
  final Future<bool> Function(String primary, String message) onSubmit;

  @override
  State<_WitanimeSupportFormDialog> createState() =>
      _WitanimeSupportFormDialogState();
}

class _WitanimeSupportFormDialogState
    extends State<_WitanimeSupportFormDialog> {
  final _primaryController = TextEditingController();
  final _messageController = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _primaryController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _primaryController,
              enabled: !_submitting,
              decoration: InputDecoration(
                labelText: widget.primaryLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _messageController,
              enabled: !_submitting,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: appText(
                  context,
                  english: 'Additional details',
                  arabic: 'تفاصيل إضافية',
                ),
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
        ),
        FilledButton(
          onPressed: _submitting
              ? null
              : () async {
                  final primary = _primaryController.text.trim();
                  if (primary.isEmpty) return;
                  setState(() => _submitting = true);
                  final close = await widget.onSubmit(
                    primary,
                    _messageController.text.trim(),
                  );
                  if (!context.mounted) return;
                  if (close) {
                    Navigator.of(context).pop();
                  } else {
                    setState(() => _submitting = false);
                  }
                },
          child: Text(appText(context, english: 'Send', arabic: 'إرسال')),
        ),
      ],
    );
  }
}
