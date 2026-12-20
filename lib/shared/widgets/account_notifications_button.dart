import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_providers.dart';
import '../../core/utils/localized_text.dart';
import '../../features/notifications/presentation/animewitcher_notifications_screen.dart';

final accountNotificationCountProvider = FutureProvider.autoDispose<int>((ref) {
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  final account = ref
      .watch(animeWitcherAccountControllerProvider)
      .asData
      ?.value;
  ref.watch(accountDataRevisionProvider);
  if (account?.isSignedIn != true) return 0;
  return ref.watch(animeWitcherAccountServiceProvider).loadNotificationCount();
});

class AccountNotificationsButton extends ConsumerWidget {
  const AccountNotificationsButton({
    super.key,
    this.foregroundColor,
    this.beforeOpen,
    this.containLargeBadge = false,
  });
  final Color? foregroundColor;
  final VoidCallback? beforeOpen;

  /// Use next to a physical viewport edge in a compact account toolbar.
  final bool containLargeBadge;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref
        .watch(animeWitcherAccountControllerProvider)
        .asData
        ?.value
        .profile;
    if (profile == null) return const SizedBox.shrink();
    final count =
        ref.watch(accountNotificationCountProvider).asData?.value ?? 0;
    final colors = Theme.of(context).colorScheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final contained =
        containLargeBadge && count > 0 && textScaler.scale(12) > 16;
    const bell = Icon(Icons.notifications_none_rounded);
    return IconButton(
      key: const ValueKey('account-notifications-button'),
      tooltip: appText(
        context,
        english: count > 0 ? 'Notifications, $count unread' : 'Notifications',
        arabic: count > 0 ? 'الإشعارات، $count غير مشاهدة' : 'الإشعارات',
      ),
      color: foregroundColor,
      padding: contained ? EdgeInsets.zero : null,
      onPressed: () async {
        final navigator = Navigator.of(context, rootNavigator: true);
        beforeOpen?.call();
        await navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const AnimeWitcherNotificationsScreen(),
          ),
        );
        if (context.mounted) ref.invalidate(accountNotificationCountProvider);
      },
      icon: contained
          ? SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  bell,
                  Align(
                    alignment: Alignment.topCenter,
                    // The button's tooltip already announces the exact count.
                    child: ExcludeSemantics(
                      child: Badge(
                        backgroundColor: colors.primary,
                        textColor: colors.onPrimary,
                        label: Text(
                          count > 999 ? '999+' : '$count',
                          textScaler: textScaler.clamp(maxScaleFactor: 1.3),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          : Badge.count(
              count: count,
              isLabelVisible: count > 0,
              backgroundColor: colors.primary,
              textColor: colors.onPrimary,
              child: bell,
            ),
    );
  }
}
