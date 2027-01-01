import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';

import '../../../shared/widgets/account_avatar_button.dart';

import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../core/utils/window_controls_inset.dart';
import '../../../core/providers/anime_data_source_settings_provider.dart';
import '../../../core/providers/interface_effects_provider.dart';
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../../core/services/anime_logo_settings.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/theme/theme_provider.dart';

import '../../../shared/widgets/live_previews.dart';
import '../../more/presentation/more_sidebar_shell.dart';
import 'widgets/settings_widgets.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/app_language_tile.dart';
import 'widgets/anime_logo_settings_tiles.dart';
import 'widgets/home_section_customization_dialog.dart';
import 'widgets/taskbar_customization_dialog.dart';
import 'widgets/stream_source_priority_dialog.dart';
import 'player_settings_provider.dart';
import 'general_settings_provider.dart';
import '../../manga/reader/manga_reader_settings_screen.dart';
import 'app_version_provider.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';

import 'cache_provider.dart';

import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../core/navigation/app_layout_style.dart';
import '../../home/presentation/home_sections_provider.dart';
import '../../home/presentation/latest_episodes_provider.dart';
import '../../../shared/widgets/app_layout_picker.dart';
import '../../player/data/anime4k.dart';
import '../../player/presentation/local_video_launcher.dart';
import 'widgets/anime4k_dialog.dart';

/// Categories shared by the Settings index and the desktop panes.
enum SettingsSection {
  player(Icons.play_circle_outline_rounded),
  sources(Icons.dns_outlined),
  downloads(Icons.download_rounded),
  reader(Icons.menu_book_rounded),
  appearance(Icons.palette_outlined),
  home(Icons.dashboard_customize_rounded),
  images(Icons.image_outlined),
  appData(Icons.storage_rounded),
  about(Icons.info_outline_rounded);

  const SettingsSection(this.icon);
  final IconData icon;

  String title(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return switch (this) {
      SettingsSection.player => l10n.player,
      SettingsSection.sources => appText(
        context,
        english: 'Sources and servers',
        arabic: 'المصادر والسيرفرات',
      ),
      SettingsSection.downloads => l10n.downloads,
      SettingsSection.reader => appText(
        context,
        english: 'Manga Reader',
        arabic: 'قارئ المانجا',
      ),
      SettingsSection.appearance => appText(
        context,
        english: 'Appearance and language',
        arabic: 'المظهر واللغة',
      ),
      SettingsSection.home => appText(
        context,
        english: 'Home and navigation',
        arabic: 'الرئيسية والتنقل',
      ),
      SettingsSection.images => appText(
        context,
        english: 'Posters and images',
        arabic: 'البوسترات والصور',
      ),
      SettingsSection.appData => l10n.appData,
      SettingsSection.about => appText(
        context,
        english: 'About and support',
        arabic: 'حول التطبيق والدعم',
      ),
    };
  }
}

typedef _SettingsGroupSpec = ({
  String english,
  String arabic,
  List<SettingsSection> sections,
  bool includeAccount,
});

const _settingsGroups = <_SettingsGroupSpec>[
  (
    english: 'Watching and reading',
    arabic: 'المشاهدة والقراءة',
    sections: [
      SettingsSection.player,
      SettingsSection.sources,
      SettingsSection.downloads,
      SettingsSection.reader,
    ],
    includeAccount: false,
  ),
  (
    english: 'Personalization',
    arabic: 'التخصيص',
    sections: [
      SettingsSection.appearance,
      SettingsSection.home,
      SettingsSection.images,
    ],
    includeAccount: false,
  ),
  (
    english: 'Account and app',
    arabic: 'الحساب والتطبيق',
    sections: [SettingsSection.appData, SettingsSection.about],
    includeAccount: true,
  ),
];

List<SettingsSection> _visibleSettingsSections(
  List<SettingsSection> sections,
) {
  if (PlatformCapabilities.current.supportsBackgroundDownloads) {
    return sections;
  }
  return sections
      .where((section) => section != SettingsSection.downloads)
      .toList(growable: false);
}

String _settingsAccountTitle(BuildContext context) => appText(
  context,
  english: 'Account and privacy',
  arabic: 'الحساب والخصوصية',
);

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key}) : _section = null;

  const SettingsScreen._detail(this._section);
  final SettingsSection? _section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canPop = Navigator.of(context).canPop();
    void playLocalVideo() =>
        unawaited(ref.read(localVideoLauncherProvider).open(context));
    final title =
        _section?.title(context) ?? AppLocalizations.of(context)!.settings;
    final (header, heading) = _settingsHeader(context, title, canPop);
    final topInset =
        MediaQuery.paddingOf(context).top + header.preferredSize.height;
    Widget settingsList() => _buildSettingsList(
      context,
      ref,
      heading: heading,
      topInset: topInset,
      playLocalVideo: playLocalVideo,
    );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: header,
      body: SafeArea(
        top: false,
        bottom: false,
        child: _section == null && ResponsiveBreakpoints.isDesktopPlatform()
            ? LayoutBuilder(
                builder: (context, pane) {
                  // Use the space this route actually has, not the width of
                  // the whole window when a navigation rail occupies some of it.
                  if (pane.maxWidth < 740 || pane.maxHeight < 640) {
                    return settingsList();
                  }
                  return Padding(
                    padding: EdgeInsets.only(top: topInset),
                    child: MoreSidebarShell(
                      key: const ValueKey('desktop-settings-sidebar'),
                      selectionStorageId: 'desktop-settings-selection',
                      groups: [
                        for (final group in _settingsGroups)
                          MoreDestinationGroup(
                            heading: appText(
                              context,
                              english: group.english,
                              arabic: group.arabic,
                            ),
                            items: [
                              if (group.includeAccount)
                                MoreDestination(
                                  icon: Icons.account_circle_outlined,
                                  label: _settingsAccountTitle(context),
                                  builder: (_) =>
                                      const AnimeWitcherAccountEntry(
                                        showSettings: true,
                                      ),
                                ),
                              for (final section in _visibleSettingsSections(
                                group.sections,
                              ))
                                MoreDestination(
                                  icon: section.icon,
                                  label: section.title(context),
                                  builder: (_) =>
                                      SettingsGroupPane(section: section),
                                ),
                              if (supportsLocalVideoPlayback &&
                                  group.sections.contains(
                                    SettingsSection.reader,
                                  ))
                                MoreDestination.action(
                                  icon: Icons.video_file_outlined,
                                  label: localVideoActionTitle(context),
                                  onPressed: playLocalVideo,
                                ),
                            ],
                          ),
                      ],
                    ),
                  );
                },
              )
            : settingsList(),
      ),
    );
  }

  (PreferredSizeWidget, Widget?) _settingsHeader(
    BuildContext context,
    String title,
    bool canPop,
  ) {
    final theme = Theme.of(context);
    final direction = Directionality.of(context);
    final style =
        (theme.appBarTheme.titleTextStyle ??
                theme.textTheme.titleLarge ??
                const TextStyle())
            .copyWith(
              color:
                  theme.appBarTheme.foregroundColor ??
                  theme.colorScheme.onSurface,
              fontWeight: FontWeight.bold,
            );
    final scaler = MediaQuery.textScalerOf(context);
    if (!canPop) {
      return (
        AppPageAppBar.adaptive(context, title: title, canPop: canPop),
        null,
      );
    }

    // The usual centered heading reserves the Back area symmetrically.
    // Keep it when it fits; otherwise give the full-size title its own row
    // under Back. Let the title scroll away rather than pinning a multiline
    // header over the controls on short screens or at large text scales.
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final layout = TextPainter(
      text: TextSpan(text: title, style: style),
      textDirection: direction,
      textScaler: scaler,
    )..layout();
    if (layout.width <= width - 2 * (56 + windowControlsSymmetricInset)) {
      layout.dispose();
      return (
        AppPageAppBar.adaptive(context, title: title, canPop: canPop),
        null,
      );
    }
    layout.dispose();
    final heading = Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Semantics(
        header: true,
        child: Text(title, style: style, textAlign: TextAlign.center),
      ),
    );
    final backBar = AppBar(
      toolbarHeight: kToolbarHeight,
      automaticallyImplyLeading: false,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      leadingWidth: 56 + windowControlsLeadingInset,
      leading: Padding(
        padding: EdgeInsets.only(left: windowControlsLeadingInset),
        child: const AppBackButton(),
      ),
      flexibleSpace: AppProgressiveHeaderBackdrop(foregroundColor: style.color),
      actions: const [WindowControlsGap()],
    );
    return (
      PreferredSize(
        preferredSize: backBar.preferredSize,
        child: Directionality(textDirection: TextDirection.ltr, child: backBar),
      ),
      heading,
    );
  }

  Widget _buildSettingsList(
    BuildContext context,
    WidgetRef ref, {
    required Widget? heading,
    required double topInset,
    required VoidCallback playLocalVideo,
  }) {
    final section = _section;
    return Center(
      child: ConstrainedBox(
        // Settings rows are single-column text; letting them stretch across a
        // 3440px ultrawide would put the label and its trailing control on
        // opposite ends of the desk. Clamp to the shared reading measure.
        constraints: const BoxConstraints(
          maxWidth: LayoutConstants.contentMaxWidth,
        ),
        child: ListView(
          padding: EdgeInsets.only(
            top: topInset + (section == null ? 0 : LayoutConstants.spacingMd),
            bottom: 96 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          children: [
            ?heading,
            if (section != null)
              buildSection(context, ref, section, showHeading: false)
            else
              for (final group in _settingsGroups)
                _SettingsLinks(
                  title: appText(
                    context,
                    english: group.english,
                    arabic: group.arabic,
                  ),
                  sections: _visibleSettingsSections(group.sections),
                  includeAccount: group.includeAccount,
                  onPlayLocalVideo:
                      supportsLocalVideoPlayback &&
                          group.sections.contains(SettingsSection.reader)
                      ? playLocalVideo
                      : null,
                ),
          ],
        ),
      ),
    );
  }

  /// Don't subscribe to preferences or scan the cache until a category opens.
  static Widget buildSection(
    BuildContext context,
    WidgetRef ref,
    SettingsSection section, {
    bool showHeading = true,
  }) => _SettingsSectionView(
    section: section,
    showHeading: showHeading,
    routeContext: context,
    routeRef: ref,
  );
}

class _SettingsLinks extends StatelessWidget {
  const _SettingsLinks({
    required this.title,
    required this.sections,
    this.includeAccount = false,
    this.onPlayLocalVideo,
  });

  final String title;
  final List<SettingsSection> sections;
  final bool includeAccount;
  final VoidCallback? onPlayLocalVideo;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final divider = Divider(
      indent: 58,
      endIndent: 18,
      color: colors.onSurface.withValues(alpha: 0.1),
      height: 1,
      thickness: 0,
    );
    return SettingsGroup(
      title: title,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: settingsTileColor(colors),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              if (includeAccount)
                SettingsTile(
                  key: const ValueKey('settings-witcher-account'),
                  grouped: true,
                  icon: Icons.account_circle_outlined,
                  title: _settingsAccountTitle(context),
                  onTap: () => openAccountScreen(context, showSettings: true),
                ),
              for (final section in sections) ...[
                if (includeAccount || section != sections.first) divider,
                SettingsTile(
                  key: ValueKey(section),
                  grouped: true,
                  icon: section.icon,
                  title: section.title(context),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => section == SettingsSection.reader
                          ? const MangaReaderSettingsScreen()
                          : SettingsScreen._detail(section),
                    ),
                  ),
                ),
              ],
              if (onPlayLocalVideo case final play?) ...[
                divider,
                SettingsTile(
                  key: const ValueKey('settings-play-local-video'),
                  grouped: true,
                  icon: Icons.video_file_outlined,
                  title: localVideoActionTitle(context),
                  onTap: play,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsSectionView extends ConsumerWidget {
  const _SettingsSectionView({
    required this.section,
    required this.routeContext,
    required this.routeRef,
    required this.showHeading,
  });

  final SettingsSection section;
  final bool showHeading;

  // Action callbacks keep their route/pane lifetime. A list section can get
  // evicted while an already opened dialog is still awaiting a choice.
  final BuildContext routeContext;
  final WidgetRef routeRef;

  @override
  Widget build(BuildContext context, WidgetRef sectionRef) {
    final ref = routeRef;
    final l10n = AppLocalizations.of(context)!;

    final title = showHeading ? section.title(context) : '';

    List<Widget> appearance() {
      final currentTheme = sectionRef.watch(appThemeStyleProvider);
      final english = appUsesEnglish(context);
      String themeLabel(AppThemeStyle style) => style.label(english: english);
      return [
        SettingsTile(
          icon: Icons.dark_mode_rounded,
          title: l10n.appTheme,
          // At large text sizes the selected chip may be several rows
          // below the fold. Report its value before the choices.
          subtitle: MediaQuery.textScalerOf(context).scale(14) >= 20
              ? appText(
                  context,
                  english: 'Current theme: ${themeLabel(currentTheme)}',
                  arabic: 'المظهر الحالي: ${currentTheme.label()}',
                )
              : null,
          // Picked on the row, each theme with its colour, no dialog in
          // between.
          trailing: const SizedBox.shrink(),
          // Theme names have the tile's full inner width as text grows.
          belowPadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 14),
          below: SettingsChoices<AppThemeStyle>.appearance(
            values: AppThemeStyle.values,
            selected: currentTheme,
            label: themeLabel,
            swatch: (style) => style.swatch,
            onSelected: (style) =>
                ref.read(appThemeStyleProvider.notifier).select(style),
          ),
        ),
        AppLanguageSettingsTile(routeContext: routeContext),
        Consumer(
          builder: (context, rowRef, _) => SettingsToggleTile(
            key: const ValueKey('settings-cinematic-anime-details'),
            icon: Icons.movie_filter_outlined,
            title: appText(
              context,
              english: 'Cinematic anime pages',
              arabic: 'تصميم سينمائي لصفحات الأنمي',
            ),
            subtitle: appText(
              context,
              english: 'Wide artwork, title logos, and a new details panel',
              arabic: 'صور عريضة وشعارات للعناوين ولوحة تفاصيل جديدة',
            ),
            value: rowRef.watch(
              generalSettingsProvider.select((s) => s.cinematicAnimeDetails),
            ),
            onChanged: (enabled) => rowRef
                .read(generalSettingsProvider.notifier)
                .setCinematicAnimeDetails(enabled),
          ),
        ),
        Consumer(
          builder: (context, rowRef, _) => SettingsToggleTile(
            key: const ValueKey('settings-interface-blur'),
            icon: Icons.blur_on_rounded,
            title: appText(
              context,
              english: 'Interface blur',
              arabic: 'تمويه الواجهة',
            ),
            subtitle: appText(
              context,
              english: 'Blur the bars and dim the header',
              arabic: 'تمويه الشريطين وتعتيم أعلى الصفحة',
            ),
            value: rowRef.watch(interfaceBlurProvider),
            onChanged: (enabled) => rowRef
                .read(interfaceBlurProvider.notifier)
                .setEnabled(enabled),
          ),
        ),
        Consumer(
          builder: (context, rowRef, _) => SettingsToggleTile(
            key: const ValueKey('settings-card-flight-animations'),
            icon: Icons.animation_rounded,
            title: appText(
              context,
              english: 'Card opening and closing animations',
              arabic: 'حركة فتح وإغلاق البطاقات',
            ),
            value: rowRef.watch(cardFlightAnimationsProvider),
            onChanged: (enabled) => rowRef
                .read(cardFlightAnimationsProvider.notifier)
                .setEnabled(enabled),
          ),
        ),
      ];
    }

    List<Widget> sources() {
      final settings = sectionRef.watch(
        generalSettingsProvider.select(
          (s) => (
            autoSelectStreamSource: s.autoSelectStreamSource,
            streamServerPriority: s.streamServerPriority,
            streamQualityPriority: s.streamQualityPriority,
          ),
        ),
      );
      final english = appUsesEnglish(context);
      final rtl = Directionality.of(context) == TextDirection.rtl;
      // Preserve the saved order and keep each Latin code intact in Arabic.
      String summary(Iterable<String> items) =>
          items.join(english ? ' → ' : ' ← ');
      // Readex Pro has no arrow glyphs. Separate the visual tokens with
      // middots, keeping the directional summary for assistive technology.
      String display(Iterable<String> items) =>
          (rtl ? items.map((entry) => '\u2068$entry\u2069') : items).join(
            ' · ',
          );
      final qualities = settings.streamQualityPriority.map(
        (entry) => streamQualityLabel(entry, english: english),
      );
      final activeCatalog = sectionRef.watch(activeProviderProvider);
      final usesNativeHome = originalHomeSource(activeCatalog) != null;
      final installedProviders = sectionRef.watch(extensionManagerProvider);
      return [
        SettingsTile(
          key: const ValueKey('settings-active-anime-provider'),
          icon: Icons.video_library_outlined,
          title: appText(
            context,
            english: 'Active anime provider',
            arabic: 'مصدر الأنمي النشط',
          ),
          subtitleIsDescription: true,
          subtitle:
              activeCatalog != null &&
                  activeCatalog is! AnimeWitcherNativeProvider
              ? appText(
                  context,
                  english: 'Manga stays on AnimeWitcher',
                  arabic: 'مصدر المانجا دائمًا AnimeWitcher',
                )
              : installedProviders.length <= 1
              ? activeCatalog?.name ?? 'AnimeWitcher'
              : null,
          trailing: installedProviders.length > 1
              ? const SizedBox.shrink()
              : null,
          below: installedProviders.length > 1
              ? SettingsChoices<AnimeWitcherProvider>(
                  values: installedProviders,
                  selected: activeCatalog ?? installedProviders.first,
                  label: (p) => p.name,
                  onSelected: (p) =>
                      ref.read(activeProviderProvider.notifier).set(p),
                )
              : null,
          onTap: installedProviders.length <= 1
              ? null
              : () async {
                  final currentIndex = installedProviders.indexWhere(
                    (p) => p.packageName == activeCatalog?.packageName,
                  );
                  final next =
                      installedProviders[(currentIndex + 1) %
                          installedProviders.length];
                  await ref.read(activeProviderProvider.notifier).set(next);
                },
        ),
        ...installedProviders
            .where(
              (source) =>
                  !usesNativeHome &&
                  source.supportedTypes.contains(ProviderType.anime),
            )
            .map((source) {
              final id = source.packageName;
              final active = id == activeCatalog?.packageName;
              Future<void> toggle(bool value) => ref
                  .read(latestEpisodesSettingsProvider.notifier)
                  .setEnabled(id, value);
              return Consumer(
                builder: (context, rowRef, _) {
                  final enabled =
                      active ||
                      rowRef.watch(
                        latestEpisodesSettingsProvider.select(
                          (enabledIds) => enabledIds.contains(id),
                        ),
                      );
                  return SettingsToggleTile(
                    key: ValueKey('settings-latest-episodes-$id'),
                    icon: Icons.new_releases_outlined,
                    title: appText(
                      context,
                      english: 'Latest episodes (${source.name})',
                      arabic: 'أحدث الحلقات (${source.name})',
                    ),
                    subtitle: active
                        ? appText(
                            context,
                            english: 'Active provider',
                            arabic: 'المصدر النشط',
                          )
                        : null,
                    value: enabled,
                    onChanged: active ? null : toggle,
                  );
                },
              );
            }),
        SettingsToggleTile(
          key: const ValueKey<String>('settings-auto-source-selection'),
          icon: Icons.auto_awesome_rounded,
          title: appText(
            context,
            english: 'Automatic server selection',
            arabic: 'الاختيار التلقائي للسيرفر',
          ),
          subtitle: appText(
            context,
            english:
                'For playback and downloads: quality first, then server.',
            arabic: 'للمشاهدة والتنزيل: الجودة أولًا ثم السيرفر.',
          ),
          value: settings.autoSelectStreamSource,
          onChanged: (value) => ref
              .read(generalSettingsProvider.notifier)
              .setAutoSelectStreamSource(value),
        ),
        if (settings.autoSelectStreamSource) ...[
          SettingsTile(
            key: const ValueKey<String>('settings-quality-priority'),
            icon: Icons.high_quality_rounded,
            title: appText(
              context,
              english: 'Quality priority',
              arabic: 'أولوية الجودة',
            ),
            subtitleIsDescription: true,
            subtitle: summary(qualities),
            displaySubtitle: display(qualities),
            onTap: () => showStreamQualityPriorityDialog(
              routeContext,
              ref,
              settings.streamQualityPriority,
            ),
          ),
          SettingsTile(
            key: const ValueKey<String>('settings-server-priority'),
            icon: Icons.dns_rounded,
            title: appText(
              context,
              english: 'Server priority',
              arabic: 'أولوية السيرفرات',
            ),
            subtitleIsDescription: true,
            subtitle: summary(settings.streamServerPriority),
            displaySubtitle: display(settings.streamServerPriority),
            onTap: () => showStreamServerPriorityDialog(
              routeContext,
              ref,
              settings.streamServerPriority,
            ),
          ),
        ],
      ];
    }

    List<Widget> home() {
      final settings = sectionRef.watch(
        generalSettingsProvider.select(
          (s) => (
            defaultHomeScreen: s.defaultHomeScreen,
            taskbarOrder: s.taskbarOrder,
            hiddenTaskbarItems: s.hiddenTaskbarItems,
          ),
        ),
      );
      final usesNativeHome = sectionRef.watch(
        activeProviderProvider.select(
          (catalog) => originalHomeSource(catalog) != null,
        ),
      );
      return [
        SettingsTile(
          icon: Icons.home_rounded,
          title: l10n.defaultHomeScreen,
          subtitle: getHomeScreenLabel(settings.defaultHomeScreen, l10n),
          onTap: () => showDefaultHomeScreenDialog(
            routeContext,
            ref,
            settings.defaultHomeScreen,
          ),
        ),
        SettingsToggleTile(
          key: const ValueKey<String>('settings-manga-tab'),
          icon: Icons.menu_book_rounded,
          title: appText(
            context,
            english: 'Separate manga tab',
            arabic: 'قسم المانجا منفصل',
          ),
          subtitle: usesNativeHome
              ? null
              : appText(
                  context,
                  english: 'In the navigation bar instead of Home',
                  arabic: 'في شريط المهام بدلًا من الرئيسية',
                ),
          value: !settings.hiddenTaskbarItems.contains(
            TaskbarDestination.manga.id,
          ),
          onChanged: (show) =>
              ref.read(generalSettingsProvider.notifier).setMangaTab(show),
        ),
        SettingsTile(
          icon: Icons.dashboard_customize_rounded,
          title: appText(
            context,
            english: 'Customize navigation',
            arabic: 'تخصيص شريط المهام',
          ),
          subtitleIsDescription: true,
          subtitle: appText(
            context,
            english: 'Reorder or hide tabs',
            arabic: 'ترتيب التبويبات أو إخفاؤها',
          ),
          onTap: () => showTaskbarCustomizationDialog(
            routeContext,
            ref,
            settings.taskbarOrder,
            settings.hiddenTaskbarItems,
          ),
          isLast: !usesNativeHome && !appLayoutsAvailable(context),
        ),
        if (usesNativeHome)
          SettingsTile(
            key: const ValueKey<String>('settings-customize-home'),
            icon: Icons.view_stream_rounded,
            title: appText(
              context,
              english: 'Customize Home',
              arabic: 'تخصيص الصفحة الرئيسية',
            ),
            subtitle: appText(
              context,
              english: 'Reorder or hide sections',
              arabic: 'ترتيب الأقسام أو إخفاؤها',
            ),
            subtitleIsDescription: true,
            onTap: () => showHomeSectionCustomizationDialog(
              routeContext,
              ref.read(homeSectionDescriptorsProvider),
            ),
            isLast: !appLayoutsAvailable(context),
          ),
        if (appLayoutsAvailable(context))
          SettingsTile(
            icon: Icons.view_quilt_rounded,
            title: appText(
              context,
              english: 'App layout',
              arabic: 'شكل التطبيق',
            ),
            subtitle:
                (sectionRef.watch(appLayoutStyleProvider) ??
                        AppLayoutStyle.dock)
                    .label(english: appUsesEnglish(context)),
            onTap: () => showAppLayoutPicker(routeContext, ref),
            isLast: true,
          ),
      ];
    }

    List<Widget> player() {
      final stored = sectionRef.watch(playerSettingsProvider);
      final playerSettings = stored.value;
      if (playerSettings == null) {
        // Defaults are not saved preferences. Keep edits out of reach until
        // the first read succeeds, while retaining known values on refresh.
        bool canRetry(AsyncValue<PlayerSettings> snapshot) =>
            snapshot.value == null &&
            snapshot.hasError &&
            !snapshot.isLoading &&
            !snapshot.retrying;
        final unavailable = canRetry(stored);
        final status = Semantics(
          container: true,
          liveRegion: true,
          child: Text(
            unavailable
                ? appText(
                    context,
                    english: 'Player settings are unavailable.',
                    arabic: 'إعدادات المشغل غير متاحة حاليًا.',
                  )
                : appText(
                    context,
                    english: 'Loading player settings…',
                    arabic: 'جارٍ تحميل إعدادات المشغل…',
                  ),
          ),
        );
        return [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
            child: unavailable
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      status,
                      const SizedBox(height: LayoutConstants.spacingSm),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton(
                          // Material shrinks horizontal padding at large
                          // text settings. Keep the Arabic descenders
                          // away from the corner of the rounded button.
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: LayoutConstants.spacingLg,
                              vertical: LayoutConstants.spacingXs,
                            ),
                          ),
                          onPressed: () {
                            if (!context.mounted ||
                                ModalRoute.isCurrentOf(context) == false ||
                                !canRetry(
                                  sectionRef.read(playerSettingsProvider),
                                )) {
                              return;
                            }
                            sectionRef.invalidate(playerSettingsProvider);
                          },
                          child: Text(
                            l10n.retry,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  )
                : status,
          ),
        ];
      }
      return [
        SettingsHeading(
          appText(
            context,
            english: 'Playback and controls',
            arabic: 'التشغيل والتحكم',
          ),
        ),
        if (PlatformCapabilities.current.supportsExternalPlayers)
          SettingsTile(
            icon: Icons.smart_display_rounded,
            title: l10n.defaultPlayer,
            subtitle: getPlayerDisplayName(
              playerSettings.preferredPlayer,
              l10n,
            ),
            onTap: () => showDefaultPlayerDialog(
              routeContext,
              ref,
              playerSettings.preferredPlayer,
            ),
          ),
        SettingsTile(
          icon: Icons.av_timer_rounded,
          title: l10n.seekDuration,
          subtitle: formatSeekDuration(playerSettings.seekDuration, l10n),
          onTap: () => showDurationDialog(
            routeContext,
            ref,
            playerSettings.seekDuration,
          ),
        ),
        SettingsTile(
          icon: Icons.tune_rounded,
          title: l10n.playerControls,
          subtitle: l10n.playerControlsSubtitle,
          subtitleIsDescription: true,
          onTap: () => showPlayerControlsDialog(routeContext, ref),
        ),
        SettingsToggleTile(
          key: const ValueKey('settings-prefetch'),
          icon: Icons.bolt_rounded,
          title: appText(
            context,
            english: 'Prepare the next episode',
            arabic: 'تحضير الحلقة التالية',
          ),
          subtitle: appText(
            context,
            english: 'Load its sources while the current episode plays',
            arabic: 'جلب مصادرها أثناء مشاهدة الحلقة الحالية',
          ),
          value: playerSettings.prefetchNextEpisode,
          onChanged: (val) => ref
              .read(playerSettingsProvider.notifier)
              .setPrefetchNextEpisode(val),
        ),

        SettingsHeading(
          appText(
            context,
            english: 'Video and performance',
            arabic: 'الصورة والأداء',
          ),
        ),
        SettingsTile(
          icon: Icons.aspect_ratio_rounded,
          title: l10n.defaultResizeMode,
          subtitle: getResizeModeLabel(
            playerSettings.defaultResizeMode,
            l10n,
          ),
          onTap: () => showResizeDialog(
            routeContext,
            ref,
            playerSettings.defaultResizeMode,
          ),
        ),
        if (PlatformCapabilities.current.supportsAnime4k &&
            (Platform.isWindows ||
                Platform.isMacOS ||
                Platform.isLinux ||
                Platform.isAndroid ||
                Platform.isIOS))
          _Anime4kQuickSettings(settings: playerSettings),
        SettingsToggleTile(
          key: const ValueKey('settings-decoding'),
          icon: Icons.high_quality_rounded,
          title: l10n.hardwareDecoding,
          subtitle: appText(
            context,
            english: 'Use the device’s video decoder',
            arabic: 'استخدام معالج الفيديو في الجهاز',
          ),
          value: playerSettings.hardwareDecoding,
          onChanged: (val) => ref
              .read(playerSettingsProvider.notifier)
              .setHardwareDecoding(val),
        ),
        SettingsTile(
          icon: Icons.timer_outlined,
          title: l10n.bufferDepth,
          subtitle: formatReadahead(playerSettings.readaheadSeconds, l10n),
          onTap: () => showReadaheadDialog(
            routeContext,
            ref,
            playerSettings.readaheadSeconds,
          ),
        ),

        SettingsHeading(
          appText(context, english: 'Skipping', arabic: 'التخطي'),
        ),
        SettingsToggleTile(
          key: const ValueKey('settings-skip-segments'),
          icon: Icons.fast_forward_rounded,
          title: appText(
            context,
            english: 'Skip intro and credits',
            arabic: 'تخطي المقدمة والنهاية',
          ),
          subtitle: appText(
            context,
            english: 'Show the skip button when timings are available',
            arabic: 'إظهار زر التخطي عند توفّر التوقيت',
          ),
          value: playerSettings.skipSegmentsEnabled,
          onChanged: (val) => ref
              .read(playerSettingsProvider.notifier)
              .setSkipSegmentsEnabled(val),
        ),
        // Only meaningful once the skip button itself is on.
        if (playerSettings.skipSegmentsEnabled) ...[
          SettingsToggleTile(
            key: const ValueKey('settings-skip-opening'),
            icon: Icons.skip_next_rounded,
            title: appText(
              context,
              english: 'Skip the opening automatically',
              arabic: 'تخطي المقدمة تلقائيًا',
            ),
            subtitle: appText(
              context,
              english: 'Includes recaps',
              arabic: 'يشمل الملخص أيضًا',
            ),
            value: playerSettings.autoSkipIntro,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setAutoSkipIntro(val),
          ),
          SettingsToggleTile(
            key: const ValueKey('settings-skip-closing'),
            icon: Icons.playlist_play_rounded,
            title: appText(
              context,
              english: 'Skip the credits automatically',
              arabic: 'تخطي النهاية تلقائيًا',
            ),
            value: playerSettings.autoSkipCredits,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setAutoSkipCredits(val),
          ),
        ],
        SettingsTile(
          icon: Icons.fast_forward_rounded,
          title: appText(
            context,
            english: 'Skip filler episodes',
            arabic: 'تخطي حلقات الفلر',
          ),
          subtitle: switch (playerSettings.fillerBehaviour) {
            FillerBehaviour.skip => appText(
              context,
              english: 'Skipped',
              arabic: 'يتم تخطيها',
            ),
            FillerBehaviour.note => appText(
              context,
              english: 'A note with a skip button',
              arabic: 'تنبيه مع زر تخطي',
            ),
            FillerBehaviour.off => appText(
              context,
              english: 'Played like any other',
              arabic: 'تشغيلها كغيرها',
            ),
          },
          onTap: () => showFillerBehaviourDialog(routeContext, ref),
        ),
      ];
    }

    // On wide screens the reader options are shown directly in More.
    // The phone index opens the reader's own route instead.
    List<Widget> reader() {
      final colors = Theme.of(context).colorScheme;
      return [
        // A Material rather than a coloured box, so the rows' ink shows.
        Material(
          key: const ValueKey<String>('settings-reader-inline'),
          color: settingsTileColor(colors),
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: MangaReaderSettingsOptions(showReset: true),
          ),
        ),
      ];
    }

    List<Widget> downloads() {
      if (!PlatformCapabilities.current.supportsBackgroundDownloads) {
        return const <Widget>[];
      }
      final english = appUsesEnglish(context);
      final l10n = AppLocalizations.of(context)!;
      final settings = sectionRef.watch(
        generalSettingsProvider.select(
          (s) => (
            concurrency: s.downloadConcurrency,
            parts: s.downloadParallelParts,
            notifications: s.downloadNotifications,
            iosBackgroundLocation: s.iosBackgroundLocationEnabled,
            iosContinuedProcessing: s.iosContinuedProcessingEnabled,
          ),
        ),
      );
      final showIosBackgroundLocation = !kIsWeb && Platform.isIOS;
      final showIosContinuedProcessing =
          !kIsWeb &&
          Platform.isIOS &&
          (sectionRef
                  .watch(iosContinuedProcessingSupportedProvider)
                  .asData
                  ?.value ==
              true);
      return [
        SettingsTile(
          icon: Icons.low_priority_rounded,
          title: downloadConcurrencyTitle(english: english),
          subtitle: downloadConcurrencySubtitle(settings.concurrency),
          onTap: () => showDownloadConcurrencyDialog(
            routeContext,
            ref,
            settings.concurrency,
          ),
        ),
        SettingsTile(
          icon: Icons.call_split_rounded,
          title: downloadPartsTitle(english: english),
          subtitle: downloadPartsSubtitle(settings.parts, english: english),
          onTap: () =>
              showDownloadPartsDialog(routeContext, ref, settings.parts),
        ),
        SettingsTile(
          icon: Icons.notifications_rounded,
          title: downloadNotificationsTitle(english: english),
          subtitle: downloadNotificationsSubtitle(
            settings.notifications,
            english: english,
          ),
          onTap: () => showDownloadNotificationsDialog(routeContext, ref),
          isLast: !showIosBackgroundLocation && !showIosContinuedProcessing,
        ),
        if (showIosBackgroundLocation)
          SettingsToggleTile(
            icon: Icons.location_on_rounded,
            title: l10n.iosBackgroundLocationTitle,
            subtitle: l10n.iosBackgroundLocationSubtitle,
            value: settings.iosBackgroundLocation,
            onChanged: (value) async {
              final ok = await ref
                  .read(generalSettingsProvider.notifier)
                  .setIosBackgroundLocationEnabled(value);
              if (!ok && routeContext.mounted) {
                ref
                    .read(notificationServiceProvider)
                    .showError(l10n.iosBackgroundLocationPermissionDenied);
              }
            },
            isLast: !showIosContinuedProcessing,
          ),
        if (showIosContinuedProcessing)
          SettingsToggleTile(
            icon: Icons.downloading_rounded,
            title: l10n.iosContinuedProcessingTitle,
            subtitle: l10n.iosContinuedProcessingSubtitle,
            value: settings.iosContinuedProcessing,
            onChanged: (value) => ref
                .read(generalSettingsProvider.notifier)
                .setIosContinuedProcessingEnabled(value),
            isLast: true,
          ),
      ];
    }

    List<Widget> images() {
      final animeDataSettings = sectionRef.watch(
        animeDataSourceSettingsProvider,
      );
      return [
        SettingsToggleTile(
          icon: Icons.image_rounded,
          title: appText(
            context,
            english: 'Episode images',
            arabic: 'صور الحلقات',
          ),
          subtitle: appText(
            context,
            english: 'Use episode images from AniZip',
            arabic: 'استخدام صور الحلقات من AniZip',
          ),
          value: animeDataSettings.episodeImagesFromAniZip,
          onChanged: (value) => ref
              .read(animeDataSourceSettingsProvider.notifier)
              .setEpisodeImagesFromAniZip(value),
        ),
        SettingsToggleTile(
          icon: Icons.hd_rounded,
          title: appText(
            context,
            english: 'High quality posters',
            arabic: 'بوسترات بجودة عالية',
          ),
          subtitle: appText(
            context,
            english: 'Uses more memory',
            arabic: 'تستهلك ذاكرة أكثر',
          ),
          value: animeDataSettings.highQualityPosters,
          onChanged: (value) => ref
              .read(animeDataSourceSettingsProvider.notifier)
              .setHighQualityPosters(value),
        ),
        SettingsToggleTile(
          icon: Icons.image_search_rounded,
          title: appText(
            context,
            english: 'Find posters elsewhere',
            arabic: 'البحث عن البوسترات من مصدر آخر',
          ),
          subtitle: appText(
            context,
            english: 'Look on AniList if posters don’t load',
            arabic: 'البحث في AniList إذا لم تظهر البوسترات',
          ),
          value: animeDataSettings.artworkFallback,
          onChanged: (value) => ref
              .read(animeDataSourceSettingsProvider.notifier)
              .setArtworkFallback(value),
        ),
        AnimeLogoPrioritySettingsTile(
          key: const ValueKey('anime-logo-priority-settings'),
          routeContext: routeContext,
        ),
        AnimeLogoCredentialSettingsTile(
          key: const ValueKey('anime-logo-tmdb-settings'),
          source: AnimeLogoSource.tmdb,
          routeContext: routeContext,
        ),
        AnimeLogoCredentialSettingsTile(
          key: const ValueKey('anime-logo-tvdb-settings'),
          source: AnimeLogoSource.tvdb,
          routeContext: routeContext,
          isLast: true,
        ),
      ];
    }

    List<Widget> appData() {
      return [
        if (!kIsWeb)
          _ClearCacheTile(onTap: () => showClearCacheDialog(routeContext)),
        _FactoryResetTile(routeContext: routeContext),
      ];
    }

    List<Widget> about() {
      final versionAsync = sectionRef.watch(appVersionProvider);
      return [
        _AboutExternalLinkTile(
          icon: Icons.language_rounded,
          title: appText(
            context,
            english: 'AnimeWitcher Website',
            arabic: 'موقع AnimeWitcher',
          ),
          destination: 'animewitcher.com',
          uri: Uri.parse("https://www.animewitcher.com"),
        ),
        _AboutExternalLinkTile(
          icon: Icons.support_agent_rounded,
          title: appText(
            context,
            english: 'Technical Support',
            arabic: 'الدعم الفني',
          ),
          destination: 't.me/animewitcher_support',
          uri: Uri.parse("https://t.me/animewitcher_support"),
        ),
        _AboutExternalLinkTile(
          icon: Icons.email_outlined,
          title: appText(
            context,
            english: 'Email Support',
            arabic: 'التواصل عبر البريد',
          ),
          destination: 'animewitcher1@gmail.com',
          uri: Uri.parse(
            "mailto:animewitcher1@gmail.com?subject=${Uri.encodeComponent('AnimeWitcher Support')}",
          ),
        ),
        _AboutExternalLinkTile(
          icon: Icons.send_rounded,
          title: appText(
            context,
            english: 'Telegram Channel',
            arabic: 'قناة التلجرام',
          ),
          destination: 't.me/AnimeWitcherUpdates',
          uri: Uri.parse("https://t.me/AnimeWitcherUpdates"),
        ),
        SettingsTile(
          key: const ValueKey('component-licenses-settings'),
          icon: Icons.description_outlined,
          title: l10n.componentLicenses,
          subtitle: 'Anime4K',
          onTap: () => showComponentLicenses(routeContext),
        ),
        SettingsTile(
          key: const ValueKey('anime-logo-credits-settings'),
          icon: Icons.collections_bookmark_outlined,
          title: appText(
            context,
            english: 'Artwork credits',
            arabic: 'مصادر الشعارات',
          ),
          subtitle: 'TMDB, TheTVDB, Cinemeta',
          onTap: () => showAnimeLogoCredits(routeContext),
        ),
        versionAsync.when<Widget>(
          data: (value) => _AboutVersionTile(
            key: ValueKey<String>(value),
            title: l10n.version,
            version: value,
          ),
          loading: () =>
              _AboutVersionTile(title: l10n.version, hint: l10n.loading),
          error: (_, _) =>
              _AboutVersionTile(title: l10n.version, hint: l10n.unknown),
        ),
      ];
    }

    final children = switch (section) {
      SettingsSection.appearance => appearance(),
      SettingsSection.home => home(),
      SettingsSection.sources => sources(),
      SettingsSection.player => player(),
      SettingsSection.reader => reader(),
      SettingsSection.downloads => downloads(),
      SettingsSection.images => images(),
      SettingsSection.appData => appData(),
      SettingsSection.about => about(),
    };
    return SettingsGroup(title: title, children: children);
  }
}

/// The row opens full setup; its separate switch and mode chips share a single
/// in-flight preference change. Playback itself is not created by this row.
class _Anime4kQuickSettings extends ConsumerStatefulWidget {
  const _Anime4kQuickSettings({required this.settings});

  final PlayerSettings settings;

  @override
  ConsumerState<_Anime4kQuickSettings> createState() =>
      _Anime4kQuickSettingsState();
}

class _Anime4kQuickSettingsState extends ConsumerState<_Anime4kQuickSettings> {
  bool _saving = false;
  bool _failed = false;
  bool get _ready =>
      mounted && !_saving && ModalRoute.isCurrentOf(context) == true;

  Future<void> _save({bool? enable, Anime4kMode? mode}) async {
    assert((enable == null) != (mode == null));
    if (!_ready) return;
    final settings = ref.read(playerSettingsProvider).asData?.value;
    if (settings == null || enable == settings.anime4kEnabled) return;
    if (mode != null &&
        (!settings.anime4kEnabled || mode == settings.anime4kMode)) {
      return;
    }
    final notifier = ref.read(playerSettingsProvider.notifier);
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      if (mode != null) {
        await notifier.setAnime4kMode(mode);
      } else {
        if (enable! && settings.anime4kMode == Anime4kMode.off) {
          await notifier.setAnime4kMode(Anime4kMode.a);
        }
        await notifier.setAnime4kEnabled(enable);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
      return;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (enable != true || !mounted || !_ready) return;
    final current = ref.read(playerSettingsProvider).asData?.value;
    if (current != null &&
        current.anime4kEnabled &&
        current.anime4kShaderDirectory.trim().isEmpty) {
      await showAnime4kDialog(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    return SettingsTile(
      key: const ValueKey('anime4k-settings'),
      icon: Icons.auto_awesome_rounded,
      title: 'Anime4K',
      subtitle: appText(
        context,
        english: 'Upscales anime as it plays',
        arabic: 'يرفع جودة الأنمي أثناء التشغيل',
      ),
      trailing: Semantics(
        container: true,
        label: appText(
          context,
          english: 'Enable Anime4K',
          arabic: 'تشغيل Anime4K',
        ),
        child: Switch(
          value: settings.anime4kEnabled,
          onChanged: _saving ? null : (on) => _save(enable: on),
        ),
      ),
      onTap: _saving
          ? null
          : () {
              if (_ready) showAnime4kDialog(context);
            },
      below: !settings.anime4kEnabled && !_failed
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_failed) const SettingsSaveFeedback(failed: true),
                if (settings.anime4kEnabled)
                  SettingsChoices<Anime4kMode>(
                    values: [
                      for (final mode in Anime4kMode.values)
                        if (mode != Anime4kMode.off) mode,
                    ],
                    selected: settings.anime4kMode,
                    label: (mode) => mode.label,
                    enabled: !_saving,
                    onSelected: (mode) => _save(mode: mode),
                  ),
              ],
            ),
    );
  }
}

class _ClearCacheTile extends ConsumerStatefulWidget {
  const _ClearCacheTile({required this.onTap});

  final VoidCallback onTap;

  @override
  ConsumerState<_ClearCacheTile> createState() => _ClearCacheTileState();
}

class _ClearCacheTileState extends ConsumerState<_ClearCacheTile>
    with AutomaticKeepAliveClientMixin<_ClearCacheTile> {
  // Once reached, keep the cache size for this visit even if the App Data
  // group scrolls away. Leaving Settings still releases the subscription.
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = AppLocalizations.of(context)!;
    final status = ref.watch(cacheClearProvider);
    final cacheSize = ref.watch(cacheSizeProvider);
    final message = switch (status) {
      CacheClearStatus.idle => null,
      CacheClearStatus.running => appText(
        context,
        english: 'Clearing temporary files…',
        arabic: 'جارٍ مسح الملفات المؤقتة…',
      ),
      CacheClearStatus.failed => appText(
        context,
        english: 'Couldn’t clear temporary files. Try again.',
        arabic: 'تعذّر مسح الملفات المؤقتة. حاول مرة أخرى.',
      ),
    };
    return SettingsTile(
      icon: Icons.cleaning_services_rounded,
      title: l10n.clearCache,
      // Keep e.g. “12 MB” together and in reading order in Arabic.
      subtitleDirection: cacheSize.asData == null ? null : TextDirection.ltr,
      subtitle: cacheSize.when(
        data: _formatBytes,
        loading: () => l10n.calculating,
        error: (_, _) => l10n.clearCacheSubtitle,
      ),
      onTap: status == CacheClearStatus.running ? null : widget.onTap,
      below: message == null
          ? null
          : Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: TextStyle(
                    color: status == CacheClearStatus.failed
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var size = bytes.toDouble();
  var unitIndex = 0;
  while (size >= 1024 && unitIndex < units.length - 1) {
    size /= 1024;
    unitIndex++;
  }
  final value = unitIndex == 0
      ? size.toStringAsFixed(0)
      : size.toStringAsFixed(1);
  return '$value ${units[unitIndex]}';
}

/// Leaves privacy-safe ways to recover when the OS has no external handler.
class _AboutExternalLinkTile extends StatefulWidget {
  const _AboutExternalLinkTile({
    required this.icon,
    required this.title,
    required this.destination,
    required this.uri,
  });

  final IconData icon;
  final String title;
  final String destination;
  final Uri uri;

  @override
  State<_AboutExternalLinkTile> createState() => _AboutExternalLinkTileState();
}

class _AboutExternalLinkTileState extends State<_AboutExternalLinkTile> {
  var _launching = false;
  var _copying = false;
  String? _message;
  var _failed = false;

  Future<void> _launch() async {
    if (_launching || _copying) return;
    setState(() {
      _launching = true;
      _message = null;
      _failed = false;
    });
    var ok = false;
    try {
      ok = await launchUrl(widget.uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Do not surface platform exception details in the About pane.
    }
    if (!mounted) return;
    setState(() {
      _launching = false;
      _failed = !ok;
      _message = ok
          ? null
          : appText(
              context,
              english: 'Couldn’t open the link.',
              arabic: 'تعذّر فتح الرابط.',
            );
    });
  }

  Future<void> _copy() async {
    if (_copying) return;
    _copying = true;
    final english = appUsesEnglish(context);
    String message;
    try {
      final uri = widget.uri;
      final text = uri.scheme == 'mailto' ? uri.path : uri.toString();
      await Clipboard.setData(ClipboardData(text: text));
      message = english ? 'Copied' : 'تم النسخ';
    } catch (_) {
      message = english
          ? 'Couldn’t copy. Try again.'
          : 'تعذّر النسخ. جرّب مرة ثانية.';
    } finally {
      _copying = false;
    }
    if (!mounted) return;
    setState(() => _message = message);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: widget.icon,
    title: widget.title,
    subtitle: widget.destination,
    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
    onTap: _launching ? null : _launch,
    actionHint: _launching
        ? null
        : appText(
            context,
            english: 'Opens outside the app',
            arabic: 'يفتح خارج التطبيق',
          ),
    below: _message == null
        ? null
        : Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(liveRegion: true, child: Text(_message!)),
                if (_failed)
                  TextButton(
                    onPressed: _copy,
                    child: Text(
                      widget.uri.scheme == 'mailto'
                          ? appText(
                              context,
                              english: 'Copy email',
                              arabic: 'نسخ البريد',
                            )
                          : appText(
                              context,
                              english: 'Copy link',
                              arabic: 'نسخ الرابط',
                            ),
                    ),
                  ),
              ],
            ),
          ),
  );
}

class _FactoryResetTile extends StatefulWidget {
  const _FactoryResetTile({required this.routeContext});
  final BuildContext routeContext;

  @override
  State<_FactoryResetTile> createState() => _FactoryResetTileState();
}

class _FactoryResetTileState extends State<_FactoryResetTile> {
  bool _confirming = false;

  Future<void> _open() async {
    if (_confirming) return;
    _confirming = true;
    try {
      await showFactoryResetDialog(widget.routeContext);
    } finally {
      _confirming = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SettingsTile(
      icon: Icons.delete_forever_rounded,
      title: l10n.factoryReset,
      subtitle: l10n.factoryResetSubtitle,
      isLast: true,
      onTap: _open,
    );
  }
}

class _AboutVersionTile extends StatefulWidget {
  const _AboutVersionTile({
    super.key,
    required this.title,
    this.version,
    this.hint,
  });

  final String title;
  final String? version;
  final String? hint;

  @override
  State<_AboutVersionTile> createState() => _AboutVersionTileState();
}

class _AboutVersionTileState extends State<_AboutVersionTile> {
  var _copying = false;
  String? _message;

  Future<void> _copy() async {
    final value = widget.version?.trim();
    if (_copying || value == null || value.isEmpty) return;
    _copying = true;
    final english = appUsesEnglish(context);
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      message = english ? 'Version copied' : 'تم نسخ رقم الإصدار';
    } catch (_) {
      message = english
          ? 'Couldn’t copy. Try again.'
          : 'تعذّر النسخ. جرّب مرة ثانية.';
    } finally {
      _copying = false;
    }
    if (mounted) setState(() => _message = message);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: Icons.info_outline_rounded,
    title: widget.title,
    subtitle: widget.hint,
    isLast: true,
    trailing: widget.version?.trim().isNotEmpty == true
        ? IconButton(
            tooltip: appText(
              context,
              english: 'Copy version',
              arabic: 'نسخ رقم الإصدار',
            ),
            onPressed: _copy,
            icon: const Icon(Icons.copy_rounded),
          )
        : const SizedBox.shrink(),
    below: widget.version == null && _message == null
        ? null
        : Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.version case final version?)
                  Text(version, textDirection: TextDirection.ltr),
                if (_message case final message?)
                  Semantics(liveRegion: true, child: Text(message)),
              ],
            ),
          ),
  );
}

class SettingsGroupPane extends ConsumerWidget {
  const SettingsGroupPane({super.key, required this.section});

  final SettingsSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Settings rows are a label at one end and its value at the other. Left
    // to fill a 1600-point pane they put the two on opposite sides of the
    // desk, so they keep to the shared reading measure.
    final list = ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: LayoutConstants.contentMaxWidth,
      ),
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          8,
          16,
          8,
          MediaQuery.viewPaddingOf(context).bottom + 96,
        ),
        children: [SettingsScreen.buildSection(context, ref, section)],
      ),
    );

    if (section != SettingsSection.home &&
        section != SettingsSection.appearance) {
      return Center(child: list);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final showPreviews = constraints.maxWidth >= 900;
        // Keep the list and its focused row mounted when a resize shows or
        // hides the previews. Only the neighboring column is replaced.
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Align(
                alignment: showPreviews
                    ? Alignment.topCenter
                    : Alignment.center,
                child: list,
              ),
            ),
            if (showPreviews)
              SizedBox(
                width: (constraints.maxWidth * 0.36).clamp(320.0, 520.0),
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(16, 20, 24, 24),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(height: 420, child: _HomeSettingsPreview()),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Only wide panes mount the Home preview, which observes its own settings.
class _HomeSettingsPreview extends ConsumerWidget {
  const _HomeSettingsPreview();

  @override
  Widget build(BuildContext context, WidgetRef ref) => LivePreviewFrame(
    followTheme: true,
    caption: appText(
      context,
      english: 'Home preview',
      arabic: 'معاينة الرئيسية',
    ),
    child: HomeLayoutPreview(
      layout: effectiveAppLayout(
        stored: ref.watch(appLayoutStyleProvider),
        isDesktopPlatform: appLayoutsAvailable(context),
      ),
      theme: ref.watch(appThemeStyleProvider),
      mangaTab: ref.watch(mangaHasOwnTabProvider),
    ),
  );
}
