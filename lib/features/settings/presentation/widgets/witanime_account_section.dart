import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/witanime_account_models.dart';
import '../../../../core/account/witanime_account_service.dart';
import '../../../../core/extensions/providers/witanime_provider.dart';
import '../../../../core/services/notification_service.dart';
import '../../../more/presentation/witanime_website_screen.dart';
import 'settings_widgets.dart';
import 'witanime_auth_webview_screen.dart';

class WitanimeAccountSection extends ConsumerWidget {
  const WitanimeAccountSection({
    super.key,
    this.returnRoute,
    this.inAppAuthLauncher,
  });

  final String? returnRoute;
  final Future<WitanimeBrowserAuthResult?> Function(
    BuildContext context,
    WitanimeAuthAction action,
  )?
  inAppAuthLauncher;

  Future<void> _startOfficialAuth(
    BuildContext context,
    WidgetRef ref,
    WitanimeAuthAction action,
  ) async {
    final service = ref.read(witanimeAccountServiceProvider);
    if (inAppAuthLauncher != null || WitanimeAuthWebViewScreen.isSupported) {
      service.recordPendingAuthReturnRoute(returnRoute);
      final launcher =
          inAppAuthLauncher ??
          (ctx, act) => WitanimeAuthWebViewScreen.open(ctx, action: act);
      final result = await launcher(context, action);
      if (!context.mounted || result == null) return;
      ref
          .read(notificationServiceProvider)
          .showSuccess(
            appText(
              context,
              english: 'Witanime account linked: ${result.profile.displayName}',
              arabic: 'تم ربط حساب Witanime: ${result.profile.displayName}',
            ),
          );
      return;
    }

    final opened = await service.beginOfficialAuth(
      action,
      returnRoute: returnRoute,
    );
    if (!context.mounted) return;
    if (!opened) {
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not open the Witanime website.',
              arabic: 'تعذر فتح موقع Witanime.',
            ),
          );
      return;
    }
    await _showSessionVerificationDialog(context, ref);
  }

  Future<void> _showSessionVerificationDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final cookieController = TextEditingController();
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: Text(
            appText(
              context,
              english: 'Confirm Witanime session',
              arabic: 'تأكيد جلسة Witanime',
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                appText(
                  context,
                  english: 'After signing in to Witanime, enter the session ID to link your account.',
                  arabic: 'بعد تسجيل الدخول إلى Witanime، أدخل معرّف الجلسة لربط حسابك.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: cookieController,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: appText(
                    context,
                    english: 'Witanime session',
                    arabic: 'جلسة Witanime',
                  ),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
              child: Text(appText(context, english: 'Later', arabic: 'لاحقًا')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() => busy = true);
                      try {
                        final result = await ref
                            .read(witanimeAccountServiceProvider)
                            .completeBrowserAuth(
                              sessionCookie: cookieController.text,
                            );
                        if (!dialogContext.mounted) return;
                        Navigator.of(dialogContext).pop();
                        ref
                            .read(notificationServiceProvider)
                            .showSuccess(
                              appText(
                                context,
                                english:
                                    'Witanime account linked: ${result.profile.displayName}',
                                arabic:
                                    'تم ربط حساب Witanime: ${result.profile.displayName}',
                              ),
                            );
                      } catch (error) {
                        if (!dialogContext.mounted) return;
                        setState(() => busy = false);
                        ref
                            .read(notificationServiceProvider)
                            .showError(error.toString());
                      }
                    },
              child: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      appText(
                        context,
                        english: 'Link account',
                        arabic: 'تأكيد الربط',
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
    cookieController.dispose();
  }

  Future<void> _showEditProfileDialog(
    BuildContext context,
    WidgetRef ref,
    WitanimeProfile profile,
  ) async {
    final nameController = TextEditingController(text: profile.displayName);
    final emailController = TextEditingController(text: profile.email ?? '');
    final avatarController = TextEditingController(
      text: profile.avatarUrl ?? '',
    );
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: Text(
            appText(
              context,
              english: 'Edit Witanime account',
              arabic: 'تعديل حساب Witanime',
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: appText(
                      context,
                      english: 'Name',
                      arabic: 'الاسم',
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: emailController,
                  enabled: !busy,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(
                    labelText: appText(
                      context,
                      english: 'Email address',
                      arabic: 'البريد الإلكتروني',
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: avatarController,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: appText(
                      context,
                      english: 'Image URL (optional)',
                      arabic: 'رابط الصورة (اختياري)',
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
              child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() => busy = true);
                      try {
                        await ref
                            .read(witanimeAccountServiceProvider)
                            .updateProfile(
                              displayName: nameController.text,
                              email: emailController.text,
                              avatarUrl: avatarController.text,
                            );
                        if (!dialogContext.mounted) return;
                        Navigator.of(dialogContext).pop();
                        ref
                            .read(notificationServiceProvider)
                            .showSuccess(
                              appText(
                                context,
                                english: 'Witanime account updated.',
                                arabic: 'تم تحديث بيانات حساب Witanime.',
                              ),
                            );
                      } catch (error) {
                        if (!dialogContext.mounted) return;
                        setState(() => busy = false);
                        ref
                            .read(notificationServiceProvider)
                            .showError(error.toString());
                      }
                    },
              child: Text(appText(context, english: 'Save', arabic: 'حفظ')),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    emailController.dispose();
    avatarController.dispose();
  }

  Future<void> _showChangePasswordDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final currentController = TextEditingController();
    final nextController = TextEditingController();
    final confirmController = TextEditingController();
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: Text(
            appText(
              context,
              english: 'Change Witanime password',
              arabic: 'تغيير كلمة مرور Witanime',
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: currentController,
                  obscureText: true,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: appText(
                      context,
                      english: 'Current password',
                      arabic: 'كلمة المرور الحالية',
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nextController,
                  obscureText: true,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: appText(
                      context,
                      english: 'New password',
                      arabic: 'كلمة المرور الجديدة',
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: confirmController,
                  obscureText: true,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: appText(
                      context,
                      english: 'Confirm new password',
                      arabic: 'تأكيد كلمة المرور الجديدة',
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
              child: Text(appText(context, english: 'Cancel', arabic: 'إلغاء')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() => busy = true);
                      try {
                        await ref
                            .read(witanimeAccountServiceProvider)
                            .updatePassword(
                              currentPassword: currentController.text,
                              newPassword: nextController.text,
                              confirmPassword: confirmController.text,
                            );
                        if (!dialogContext.mounted) return;
                        Navigator.of(dialogContext).pop();
                        ref
                            .read(notificationServiceProvider)
                            .showSuccess(
                              appText(
                                context,
                                english: 'Witanime password updated.',
                                arabic: 'تم تحديث كلمة مرور Witanime.',
                              ),
                            );
                      } catch (error) {
                        if (!dialogContext.mounted) return;
                        setState(() => busy = false);
                        ref
                            .read(notificationServiceProvider)
                            .showError(error.toString());
                      }
                    },
              child: Text(appText(context, english: 'Update', arabic: 'تحديث')),
            ),
          ],
        ),
      ),
    );
    currentController.dispose();
    nextController.dispose();
    confirmController.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.watch(witanimeAccountServiceProvider);
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final profile = service.profile;
        if (profile == null) {
          return SettingsGroup(
            title: 'Witanime',
            children: [
              SettingsTile(
                icon: Icons.login_rounded,
                title: appText(
                  context,
                  english: 'Sign in to Witanime',
                  arabic: 'تسجيل الدخول إلى Witanime',
                ),
                subtitle: appText(
                  context,
                  english: 'Link your account in the in-app browser.',
                  arabic: 'ربط الحساب تلقائيًا عبر المتصفح المدمج',
                ),
                onTap: () =>
                    _startOfficialAuth(context, ref, WitanimeAuthAction.signIn),
              ),
              SettingsTile(
                icon: Icons.person_add_alt_1_rounded,
                title: appText(
                  context,
                  english: 'Create a Witanime account',
                  arabic: 'إنشاء حساب Witanime',
                ),
                onTap: () => _startOfficialAuth(
                  context,
                  ref,
                  WitanimeAuthAction.register,
                ),
              ),
              SettingsTile(
                icon: Icons.lock_reset_rounded,
                title: appText(
                  context,
                  english: 'Reset Witanime password',
                  arabic: 'استعادة كلمة مرور Witanime',
                ),
                onTap: () => _startOfficialAuth(
                  context,
                  ref,
                  WitanimeAuthAction.forgotPassword,
                ),
              ),
              SettingsTile(
                icon: Icons.verified_user_outlined,
                title: appText(
                  context,
                  english: 'Witanime account on the website',
                  arabic: 'حساب Witanime على الموقع',
                ),
                subtitle: appText(
                  context,
                  english: 'Open the official account and support pages.',
                  arabic: 'فتح صفحات الحساب والدعم الرسمية',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const WitanimeWebsiteScreen(),
                  ),
                ),
                isLast: true,
              ),
            ],
          );
        }

        final counts = profile.counts;
        final countsSummary = appUsesEnglish(context)
            ? 'Watching ${counts.watching} · Completed ${counts.completed} · '
                  'Plan to watch ${counts.planToWatch} · Favorites ${counts.favorites}'
            : 'أشاهده ${counts.watching} · أكملته ${counts.completed} · '
                  'أنوي مشاهدته ${counts.planToWatch} · المفضلة ${counts.favorites}';
        return SettingsGroup(
          title: 'Witanime',
          children: [
            SettingsTile(
              icon: Icons.account_circle_rounded,
              title: profile.displayName,
              subtitle: service.usingInMemorySessionFallback
                  ? appText(
                      context,
                      english: '$countsSummary (temporary session)',
                      arabic: '$countsSummary (جلسة مؤقتة بالذاكرة)',
                    )
                  : (profile.email?.isNotEmpty == true
                        ? '${profile.email!} · $countsSummary'
                        : countsSummary),
              trailing: const Icon(Icons.refresh_rounded, size: 18),
              onTap: () => service.refreshProfile(),
            ),
            SettingsTile(
              icon: Icons.edit_outlined,
              title: appText(
                context,
                english: 'Edit name, email, and image',
                arabic: 'تعديل الاسم والبريد والصورة',
              ),
              onTap: () => _showEditProfileDialog(context, ref, profile),
            ),
            SettingsTile(
              icon: Icons.password_rounded,
              title: appText(
                context,
                english: 'Change Witanime password',
                arabic: 'تغيير كلمة مرور Witanime',
              ),
              onTap: () => _showChangePasswordDialog(context, ref),
            ),
            SettingsTile(
              icon: Icons.bookmarks_outlined,
              title: appText(
                context,
                english: 'Witanime account on the website',
                arabic: 'حساب Witanime على الموقع',
              ),
              onTap: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => const WitanimeWebsiteScreen(),
                ),
              ),
            ),
            SettingsTile(
              icon: Icons.delete_forever_outlined,
              title: appText(
                context,
                english: 'Request Witanime account deletion',
                arabic: 'طلب حذف حساب Witanime',
              ),
              subtitle: WitanimeProvider.websiteUri('/privacy').toString(),
              onTap: () => service.openDeleteAccountChannel(),
            ),
            SettingsTile(
              icon: Icons.logout_rounded,
              title: appText(
                context,
                english: 'Sign out of Witanime',
                arabic: 'تسجيل الخروج من Witanime',
              ),
              onTap: () => service.signOut(),
              isLast: true,
            ),
          ],
        );
      },
    );
  }
}
