import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/utils/account_profile_avatar.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../settings/presentation/account_screen.dart';
import '../../settings/presentation/account_ui_helpers.dart';
import '../../settings/presentation/settings_screen.dart';
import 'alphabetical_anime_catalog.dart';
import 'broadcast_schedule_screen.dart';
import 'coming_soon_screen.dart';
import 'global_statistics_screen.dart';
import 'seasons_screen.dart';
import 'witanime_website_screen.dart';
import '../../../core/utils/localized_text.dart';
import 'more_sidebar_shell.dart';

class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  List<MoreDestination> _settingsDestinations(BuildContext context) => [
    for (final section in SettingsSection.values)
      MoreDestination(
        icon: section.icon,
        label: section.title(context),
        builder: (_) => SettingsGroupPane(section: section),
      ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A window with room for two columns keeps the list of destinations on
    // screen beside the one being read, and opens on the account rather than
    // on a page of links to press.
    //
    // A tablet gets the desktop layout in both orientations, upright
    // included: the sidebar takes 272 points, which still leaves a 10-inch
    // tablet's 800 with 528 for the page — the measure a settings pane keeps
    // to on a desktop anyway.
    //
    // Both dimensions are asked for, not the device class. A phone in
    // landscape is wide enough to pass a width test and far too short to
    // read two columns; the shortest side is what separates it from a
    // tablet, whatever platform reports it.
    const twoPaneMinimumWidth = 740.0;
    // Above a 4:3 desktop window's 600: two columns need height as much as
    // width, and a short window is better served by the single list.
    const twoPaneMinimumShortestSide = 640.0;
    final size = MediaQuery.sizeOf(context);
    final usableWidth = size.width - MediaQuery.paddingOf(context).horizontal;
    final twoPane =
        usableWidth >= twoPaneMinimumWidth &&
        size.height >= twoPaneMinimumShortestSide;
    final headerTop = appPageAdaptiveHeaderContentTopInset(context);
    final pageTitle = appText(context, english: 'More', arabic: 'المزيد');
    if (twoPane) {
      return Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppPageAppBar.adaptive(
          context,
          title: pageTitle,
          canPop: false,
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          minimum: EdgeInsets.only(top: headerTop),
          child: MoreSidebarShell(
            header: const _MoreSidebarAccountHeader(),
            groups: <MoreDestinationGroup>[
              MoreDestinationGroup(
                heading: moreHeadingSetup(context),
                items: <MoreDestination>[
                  MoreDestination(
                    icon: Icons.person_rounded,
                    label: appText(
                      context,
                      english: 'Account',
                      arabic: 'الحساب',
                    ),
                    builder: (_) => const AnimeWitcherAccountScreen(),
                  ),
                ],
              ),
              MoreDestinationGroup(
                heading: moreHeadingBrowse(context),
                items: <MoreDestination>[
                  MoreDestination(
                    icon: Icons.sort_by_alpha_rounded,
                    label: alphabeticalAnimeCatalogTitle(context),
                    builder: (_) => const AlphabeticalAnimeCatalog(),
                  ),
                  MoreDestination(
                    icon: Icons.upcoming_rounded,
                    label: appText(
                      context,
                      english: 'Coming soon',
                      arabic: 'القادم قريبًا',
                    ),
                    builder: (_) => const ComingSoonScreen(),
                  ),
                  MoreDestination(
                    icon: Icons.query_stats_rounded,
                    label: appText(
                      context,
                      english: 'Global rankings',
                      arabic: 'الإحصائيات العالمية',
                    ),
                    builder: (_) => const GlobalStatisticsScreen(),
                  ),
                  MoreDestination(
                    icon: Icons.calendar_month_rounded,
                    label: appText(
                      context,
                      english: 'Seasons',
                      arabic: 'المواسم',
                    ),
                    builder: (_) => const SeasonsScreen(),
                  ),
                  MoreDestination(
                    icon: Icons.calendar_month_rounded,
                    label: broadcastScheduleTitle(context),
                    builder: (_) => const BroadcastScheduleScreen(),
                  ),
                ],
              ),
              // Settings arrive as their own rows rather than as one row that
              // opens a page of six groups: the sidebar is the place a viewer
              // looks for "player" or "downloads", and a list of names is what
              // it is for.
              MoreDestinationGroup(
                heading: moreHeadingApp(context),
                items: _settingsDestinations(context),
              ),
              MoreDestinationGroup(
                heading: 'Witanime',
                items: [
                  MoreDestination(
                    icon: Icons.support_agent_rounded,
                    label: appText(
                      context,
                      english: 'Account and support on the website',
                      arabic: 'الحساب والدعم على الموقع',
                    ),
                    builder: (_) => const WitanimeWebsiteScreen(),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    // Account sync frequently publishes a fresh snapshot without changing
    // anything shown in this menu. Observe only the handset menu's fields.
    final account = ref.watch(
      animeWitcherAccountControllerProvider.select((state) {
        final profile = state.asData?.value.profile;
        final loading = state.isLoading;
        final name = profile == null ? null : accountPublicName(profile);
        final email = profile?.email?.trim() ?? '';
        return (
          name: name == '' ? 'AnimeWitcher' : name,
          photoUrl: profile?.photoUrl?.trim() ?? '',
          email: loading || email.isEmpty ? null : maskedAccountEmail(email),
          loading: loading,
        );
      }),
    );
    final signedIn = account.name != null;

    // Only the handset menu displays the catalog provider's name.
    final witanime = ref.watch(
      activeProviderProvider.select((provider) => provider is WitanimeProvider),
    );
    final catalogLabel = witanime ? 'Witanime' : 'AnimeWitcher';
    final theme = Theme.of(context);
    final bottomPadding = MediaQuery.viewPaddingOf(context).bottom + 88;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppPageAppBar.adaptive(
        context,
        title: pageTitle,
        canPop: false,
        titleActionClearance: AppSideMenuButton.size + 20,
        actions: <Widget>[
          AppSideMenuButton(padding: EdgeInsetsDirectional.only(end: 12)),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16 + MediaQuery.paddingOf(context).left,
          headerTop + 12,
          16 + MediaQuery.paddingOf(context).right,
          bottomPadding,
        ),
        children: [
          _MorePanel(
            children: [
              _MoreTile(
                icon: !signedIn
                    ? Icons.account_circle_rounded
                    : Icons.cloud_done_rounded,
                leading: account.photoUrl.isEmpty
                    ? null
                    : CircleAvatar(
                        radius: 24,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        foregroundImage: AccountProfileAvatar(
                          NetworkImage(account.photoUrl),
                        ),
                        onForegroundImageError: (_, _) {},
                        child: Icon(
                          Icons.person_rounded,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                title:
                    account.name ??
                    appText(
                      context,
                      english: 'Sign in or create an account',
                      arabic: 'تسجيل الدخول أو إنشاء حساب',
                    ),
                subtitle: account.loading
                    ? appText(
                        context,
                        english: 'Checking your account…',
                        arabic: 'جارٍ التحقق من الحساب...',
                      )
                    : !signedIn
                    ? appText(
                        context,
                        english: 'Sync your lists, watched episodes, and playback progress',
                        arabic:
                            'مزامنة القوائم والحلقات المشاهدة '
                            'وتقدم التشغيل',
                      )
                    : account.email ??
                          appText(
                            context,
                            english: 'Sync is on',
                            arabic: 'المزامنة مفعلة',
                          ),
                subtitleDirection: account.email == null
                    ? null
                    : TextDirection.ltr,
                trailing: account.loading
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AnimeWitcherAccountScreen(),
                  ),
                ),
              ),
              _MoreTile(
                icon: Icons.sort_by_alpha_rounded,
                title: alphabeticalAnimeCatalogTitle(context),
                subtitle: appText(
                  context,
                  english: 'Browse all AnimeWitcher titles alphabetically',
                  arabic: 'تصفّح كل أعمال AnimeWitcher بالترتيب الأبجدي',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AlphabeticalAnimeCatalog(),
                  ),
                ),
              ),
              _MoreTile(
                icon: Icons.upcoming_rounded,
                title: appText(
                  context,
                  english: 'Coming soon',
                  arabic: 'القادم قريبًا',
                ),
                subtitle: appText(
                  context,
                  english:
                      'Anime that has not aired yet, according to $catalogLabel',
                  arabic: 'أنميات لم يتم بثها بعد حسب بيانات $catalogLabel',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ComingSoonScreen(),
                  ),
                ),
              ),
              _MoreTile(
                icon: Icons.query_stats_rounded,
                title: appText(
                  context,
                  english: 'Global rankings',
                  arabic: 'الإحصائيات العالمية',
                ),
                subtitle: appText(
                  context,
                  english: 'Rankings for anime series, movies, and more',
                  arabic: 'إحصائيات المشاهدات والحلقات والأفلام',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const GlobalStatisticsScreen(),
                  ),
                ),
              ),
              _MoreTile(
                icon: Icons.calendar_month_rounded,
                title: appText(context, english: 'Seasons', arabic: 'المواسم'),
                subtitle: appText(
                  context,
                  english: 'Browse previous, current, upcoming, and archived seasons',
                  arabic: 'الموسم السابق والحالي والقادم وجميع المواسم',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SeasonsScreen(),
                  ),
                ),
              ),
              _MoreTile(
                icon: Icons.calendar_month_rounded,
                title: broadcastScheduleTitle(context),
                subtitle: appText(
                  context,
                  english: 'Anime organized by weekday',
                  arabic: 'الأنميات موزعة على أيام الأسبوع السبعة',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const BroadcastScheduleScreen(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _MorePanel(
            children: [
              _MoreTile(
                icon: Icons.settings_rounded,
                title: appText(
                  context,
                  english: 'Settings',
                  arabic: 'الإعدادات',
                ),
                subtitle: appText(
                  context,
                  english: 'App and player settings',
                  arabic: 'إعدادات التطبيق والمشغل',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsScreen(),
                  ),
                ),
              ),
              _MoreTile(
                icon: Icons.support_agent_rounded,
                title: 'Witanime',
                subtitle: appText(
                  context,
                  english: 'Account and support on the website',
                  arabic: 'الحساب والدعم على الموقع',
                ),
                onTap: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const WitanimeWebsiteScreen(),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// Visible account updates need only this header, not the sidebar groups or
// the catalogue/settings pane selected beside it.
class _MoreSidebarAccountHeader extends ConsumerWidget {
  const _MoreSidebarAccountHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(
      animeWitcherAccountControllerProvider.select((state) {
        final profile = state.asData?.value.profile;
        return (
          name: profile == null ? null : _accountDisplayName(profile),
          photoUrl: profile?.photoUrl?.trim() ?? '',
        );
      }),
    );
    return MoreSidebarHeader(
      name:
          account.name ??
          appText(context, english: 'Sign in', arabic: 'تسجيل الدخول'),
      // Only Account can reveal the complete address.
      subtitle: account.name == null
          ? appText(
              context,
              english: 'Sync your lists and progress',
              arabic: 'مزامنة القوائم والتقدم',
            )
          : appText(context, english: 'Signed in', arabic: 'مسجّل الدخول'),
      photoUrl: account.photoUrl,
    );
  }
}

/// Distinguish unnamed accounts without exposing the full address.
String _accountDisplayName(AnimeWitcherProfile profile) {
  final userName = accountPublicName(profile);
  if (userName.isNotEmpty) return userName;
  final email = profile.email?.trim() ?? '';
  return email.isEmpty ? 'AnimeWitcher' : maskedAccountEmail(email);
}

/// The destinations, in one panel.
///
/// Eight rounded cards down a phone screen is eight objects to take in before
/// you have read a word. One panel with hairlines between its rows is a list,
/// which is what this is.
class _MorePanel extends StatelessWidget {
  const _MorePanel({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      // The same neutral grey the settings panels use — mixed from the page,
      // since the amber-seeded surface tokens carry a brown tint.
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          colors.onSurface.withValues(alpha: 0.06),
          colors.surface,
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.onSurface.withValues(alpha: 0.1)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Column(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  indent: 54,
                  endIndent: 14,
                  color: colors.onSurface.withValues(alpha: 0.1),
                ),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// One destination: its glyph, its name, and what it holds.
class _MoreTile extends StatelessWidget {
  final IconData icon;
  final Widget? leading;
  final String title;
  final String subtitle;
  final TextDirection? subtitleDirection;
  final Widget? trailing;
  final VoidCallback onTap;

  const _MoreTile({
    required this.icon,
    this.leading,
    required this.title,
    required this.subtitle,
    this.subtitleDirection,
    this.trailing,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 20;

    return Material(
      color: Colors.transparent,
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                // The glyph on its own, as the settings rows draw theirs: one
                // list style across the app rather than a second one here.
                leading ??
                    SizedBox.square(
                      dimension: 26,
                      child: Icon(icon, size: 22, color: colors.primary),
                    ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: largeText ? null : 2,
                        overflow: largeText
                            ? TextOverflow.clip
                            : TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        textDirection: subtitleDirection,
                        maxLines: largeText ? null : 2,
                        overflow: largeText
                            ? TextOverflow.clip
                            : TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                trailing ?? const Icon(Icons.chevron_right_rounded, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
