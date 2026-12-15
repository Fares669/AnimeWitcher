import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';

import 'widgets/download_log_dialog.dart';
import '../../../shared/widgets/account_avatar_button.dart';

import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/window_controls_inset.dart';
import '../../../core/providers/anime_data_source_settings_provider.dart';
import '../../../core/providers/display_fps_provider.dart';
import '../../../core/providers/interface_effects_provider.dart';
import '../../../core/theme/theme_provider.dart';

import 'widgets/settings_widgets.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/app_language_tile.dart';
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
import '../../details/presentation/widgets/details_seasons_bar.dart';
import '../../details/presentation/widgets/seasons_bar_style_picker.dart';
import '../../home/presentation/latest_episodes_provider.dart';
import '../../../shared/widgets/app_layout_picker.dart';
import '../../player/data/anime4k.dart';
import 'widgets/anime4k_dialog.dart';

/// The same ordered, localized groups for the full Settings list and the
/// desktop More sidebar, without building the rows to get their titles.
enum SettingsSection {
  general,
  player,
  reader,
  downloads,
  images,
  appData,
  about;

  String title(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return switch (this) {
      SettingsSection.general => l10n.general,
      SettingsSection.player => l10n.player,
      SettingsSection.reader => appText(
        context,
        english: 'Reader',
        arabic: 'القارئ',
      ),
      SettingsSection.downloads => l10n.downloads,
      SettingsSection.images => appText(
        context,
        english: 'Images',
        arabic: 'الصور',
      ),
      SettingsSection.appData => l10n.appData,
      SettingsSection.about => l10n.about,
    };
  }
}

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canPop = Navigator.of(context).canPop();
    final title = AppLocalizations.of(context)!.settings;
    final header = _settingsHeader(context, title, canPop);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: header,
      body: SafeArea(
        top: false,
        bottom: false,
        child: _buildSettingsList(
          context,
          ref,
          topInset:
              MediaQuery.paddingOf(context).top + header.preferredSize.height,
        ),
      ),
    );
  }

  PreferredSizeWidget _settingsHeader(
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
    if (!canPop || scaler.scale(style.fontSize ?? 22) <= 32) {
      return AppPageAppBar.adaptive(context, title: title, canPop: canPop);
    }

    // The usual centered heading reserves the Back area symmetrically.
    // Keep it when it fits; otherwise give the full-size title its own row
    // under Back instead of shrinking the user's text or losing letters.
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
      return AppPageAppBar.adaptive(context, title: title, canPop: canPop);
    }
    const headingPadding = EdgeInsets.fromLTRB(16, 0, 16, 12);
    layout.layout(
      maxWidth: (width - headingPadding.horizontal)
          .clamp(0, double.infinity)
          .toDouble(),
    );
    final headingHeight = (layout.height + headingPadding.vertical)
        .ceilToDouble();
    layout.dispose();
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
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(headingHeight),
        child: Padding(
          padding: headingPadding,
          child: Directionality(
            textDirection: direction,
            child: Semantics(
              header: true,
              child: Text(title, style: style, textAlign: TextAlign.center),
            ),
          ),
        ),
      ),
    );
    return PreferredSize(
      preferredSize: backBar.preferredSize,
      child: Directionality(textDirection: TextDirection.ltr, child: backBar),
    );
  }

  Widget _buildSettingsList(
    BuildContext context,
    WidgetRef ref, {
    required double topInset,
  }) {
    // Preserve the full Settings list on the standalone route.
    return Center(
      child: ConstrainedBox(
        // Settings rows are single-column text; letting them stretch across a
        // 3440px ultrawide would put the label and its trailing control on
        // opposite ends of the desk. Clamp to the shared reading measure.
        constraints: const BoxConstraints(
          maxWidth: LayoutConstants.contentMaxWidth,
        ),
        child: ListView(
          padding: EdgeInsets.only(top: topInset, bottom: 100),
          children: [
            const SizedBox(height: LayoutConstants.spacingXs),
            for (final section in SettingsSection.values) ...[
              if (section != SettingsSection.general)
                const SizedBox(height: LayoutConstants.spacingLg),
              buildSection(context, ref, section),
            ],
          ],
        ),
      ),
    );
  }

  /// Marks the reader group, whose one row opens a screen of its own. A pane
  /// wide enough to show a group alone shows that screen's options in it
  /// instead, rather than a link to them.
  static const readerGroupKey = ValueKey<String>('settings-reader-group');

  /// A section starts building its rows and watching its providers only when
  /// the list mounts it near the viewport. More mounts only its selected one.
  static Widget buildSection(
    BuildContext context,
    WidgetRef ref,
    SettingsSection section,
  ) => _SettingsSectionView(
    section: section,
    routeContext: context,
    routeRef: ref,
  );
}

class _SettingsSectionView extends ConsumerWidget {
  const _SettingsSectionView({
    required this.section,
    required this.routeContext,
    required this.routeRef,
  });

  final SettingsSection section;

  // Action callbacks keep their route/pane lifetime. A list section can get
  // evicted while an already opened dialog is still awaiting a choice.
  final BuildContext routeContext;
  final WidgetRef routeRef;

  @override
  Widget build(BuildContext context, WidgetRef sectionRef) {
    final ref = routeRef;
    final l10n = AppLocalizations.of(context)!;

    SettingsGroup general() {
      final settings = sectionRef.watch(
        generalSettingsProvider.select(
          (s) => (
            autoSelectStreamSource: s.autoSelectStreamSource,
            streamServerPriority: s.streamServerPriority,
            streamQualityPriority: s.streamQualityPriority,
            defaultHomeScreen: s.defaultHomeScreen,
            taskbarOrder: s.taskbarOrder,
            hiddenTaskbarItems: s.hiddenTaskbarItems,
          ),
        ),
      );
      final activeCatalog = sectionRef.watch(activeProviderProvider);
      final installedProviders = sectionRef.watch(extensionManagerProvider);
      final seasonsBarStyle = sectionRef.watch(seasonsBarStyleProvider);
      final currentTheme = sectionRef.watch(appThemeStyleProvider);
      final english = appUsesEnglish(context);
      String themeLabel(AppThemeStyle style) => !english
          ? style.label()
          : switch (style) {
              AppThemeStyle.dark => l10n.dark,
              AppThemeStyle.light => l10n.light,
              AppThemeStyle.amber => 'Amber',
              AppThemeStyle.amoled => 'AMOLED black',
              AppThemeStyle.ocean => 'Ocean',
              AppThemeStyle.forest => 'Forest',
              AppThemeStyle.sakura => 'Sakura',
              AppThemeStyle.violet => 'Violet',
              AppThemeStyle.crimson => 'Crimson',
            };
      final catalogName = activeCatalog?.name ?? 'AnimeWitcher';
      final providers = installedProviders.length;
      return SettingsGroup(
        title: SettingsSection.general.title(context),
        children: [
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
              key: const ValueKey('settings-display-fps'),
              icon: Icons.speed_rounded,
              title: appText(
                context,
                english: 'FPS meter',
                arabic: 'عداد الإطارات (FPS)',
              ),
              subtitle: appText(
                context,
                english: 'Show the app interface’s live frame rate, not the video’s.',
                arabic: 'يعرض معدل إطارات واجهة التطبيق لحظيًا، وليس إطارات الفيديو.',
              ),
              value: rowRef.watch(displayFpsProvider),
              onChanged: (enabled) =>
                  rowRef.read(displayFpsProvider.notifier).setEnabled(enabled),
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
                english: 'Progressive header blur and tint, and bottom bar blur.',
                arabic: 'التمويه المتدرج والتعتيم العلوي وتمويه الشريط السفلي.',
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
              subtitle: appText(
                context,
                english: 'Use CardFlight instead of the standard page transition.',
                arabic: 'استخدام حركة البطاقات بدل حركة انتقال الصفحات العادية.',
              ),
              value: rowRef.watch(cardFlightAnimationsProvider),
              onChanged: (enabled) => rowRef
                  .read(cardFlightAnimationsProvider.notifier)
                  .setEnabled(enabled),
            ),
          ),
          SettingsTile(
            key: const ValueKey('settings-witcher-account'),
            icon: Icons.account_circle_outlined,
            title: appText(
              context,
              english: 'AnimeWitcher account',
              arabic: 'حساب AnimeWitcher',
            ),
            onTap: () => openAccountScreen(routeContext),
          ),
          SettingsTile(
            key: const ValueKey('settings-active-anime-provider'),
            icon: Icons.video_library_outlined,
            title: appText(
              context,
              english: 'Active anime provider',
              arabic: 'مصدر الأنمي النشط',
            ),
            // The English provider name + count often exceeds the value
            // pill's fixed width. Show the complete value under the title.
            subtitleIsDescription: english,
            subtitle:
                activeCatalog != null &&
                    activeCatalog is! AnimeWitcherNativeProvider
                ? appText(
                    context,
                    english: '$catalogName · Manga on AnimeWitcher',
                    arabic: '$catalogName · المانجا على AnimeWitcher',
                  )
                : appText(
                    context,
                    english:
                        '$catalogName ($providers ${providers == 1 ? 'provider' : 'providers'})',
                    arabic: '$catalogName ($providers مزوّد)',
                  ),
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
                (source) => source.supportedTypes.contains(ProviderType.anime),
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
          LayoutBuilder(
            builder: (context, constraints) => SettingsTile(
              icon: Icons.view_carousel_rounded,
              title: appText(
                context,
                english: 'Season bar',
                arabic: 'شريط المواسم',
              ),
              subtitle: !english
                  ? seasonsBarStyle.label()
                  : seasonsBarStyle == SeasonsBarStyle.cards
                  ? 'Artwork cards'
                  : 'Compact buttons',
              // In a narrow pane the value pill can consume all the clear
              // space for the title before the large-text rule takes effect.
              subtitleIsDescription: constraints.maxWidth < 320,
              onTap: () => showSeasonsBarStylePicker(routeContext, ref),
            ),
          ),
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
                  'Automatically picks a source for playback and downloads. '
                  'Quality priority is always applied before server priority.',
              arabic:
                  'يختار المصدر تلقائيًا للتشغيل والتنزيل. أولوية الجودة '
                  'تُطبق دائمًا قبل أولوية السيرفر.',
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
              subtitle: settings.streamQualityPriority.join(' ← '),
              // Keep each quality code intact without combining them into a
              // single left-to-right run inside the Arabic priority list.
              displaySubtitle: Directionality.of(context) == TextDirection.rtl
                  ? settings.streamQualityPriority
                        .map((quality) => '\u2068$quality\u2069')
                        .join(' ← ')
                  : null,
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
              subtitle: settings.streamServerPriority.join(' ← '),
              onTap: () => showStreamServerPriorityDialog(
                routeContext,
                ref,
                settings.streamServerPriority,
              ),
            ),
          ],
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
            subtitle: appText(
              context,
              english: 'Show manga in its own tab instead of on Home.',
              arabic: 'المانجا في الشريط بقسم خاص بدل الصفحة الرئيسية',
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
            subtitle: appText(
              context,
              english: 'Reorder, hide, or show tabs',
              arabic: 'ترتيب العناصر وإخفاؤها أو إظهارها',
            ),
            onTap: () => showTaskbarCustomizationDialog(
              routeContext,
              ref,
              settings.taskbarOrder,
              settings.hiddenTaskbarItems,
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
                      .label(),
              onTap: () => showAppLayoutPicker(routeContext, ref),
              isLast: true,
            ),
        ],
      );
    }

    SettingsGroup player() {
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
        return SettingsGroup(
          title: SettingsSection.player.title(context),
          children: [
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
          ],
        );
      }
      return SettingsGroup(
        title: SettingsSection.player.title(context),
        children: [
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
            icon: Icons.timer_outlined,
            title: l10n.bufferDepth,
            subtitle: formatReadahead(playerSettings.readaheadSeconds, l10n),
            onTap: () => showReadaheadDialog(
              routeContext,
              ref,
              playerSettings.readaheadSeconds,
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
          SettingsToggleTile(
            key: const ValueKey('settings-decoding'),
            icon: Icons.high_quality_rounded,
            title: l10n.hardwareDecoding,
            subtitle: playerSettings.hardwareDecoding
                ? '${l10n.enabled} (${l10n.recommended})'
                : l10n.disabled,
            value: playerSettings.hardwareDecoding,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setHardwareDecoding(val),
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
              english: playerSettings.skipSegmentsEnabled
                  ? 'A skip button appears when the episode has known '
                        'times. The times are community-submitted '
                        '(AniSkip), so some episodes have none.'
                  : 'Disabled',
              arabic: playerSettings.skipSegmentsEnabled
                  ? 'يظهر زر التخطي عند توفر توقيتات للحلقة. التوقيتات '
                        'من مساهمات المستخدمين (AniSkip)، لذا لا تتوفر '
                        'لكل الحلقات.'
                  : 'معطل',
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
                english: playerSettings.autoSkipIntro
                    ? 'Openings and recaps are skipped without asking'
                    : 'A skip button is shown instead',
                arabic: playerSettings.autoSkipIntro
                    ? 'يتم تخطي المقدمة والملخص تلقائيًا دون الضغط على الزر'
                    : 'يظهر زر التخطي بدلاً من ذلك',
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
              subtitle: appText(
                context,
                english: playerSettings.autoSkipCredits
                    ? 'The credits run to the end, so the episode '
                          'finishes and the next one is offered'
                    : 'A skip button is shown instead',
                arabic: playerSettings.autoSkipCredits
                    ? 'النهاية تمتد حتى آخر الحلقة، لذا تنتهي الحلقة '
                          'ويتم عرض الحلقة التالية'
                    : 'يظهر زر التخطي بدلاً من ذلك',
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
              english: playerSettings.prefetchNextEpisode
                  ? 'Its sources are fetched while this one plays, so '
                        '"next" opens without a wait'
                  : 'Its sources are fetched only when you ask for them',
              arabic: playerSettings.prefetchNextEpisode
                  ? 'تُجلب مصادرها أثناء تشغيل الحالية، فتفتح "التالية" '
                        'بلا انتظار'
                  : 'تُجلب مصادرها عند طلبها فقط',
            ),
            value: playerSettings.prefetchNextEpisode,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setPrefetchNextEpisode(val),
          ),
          if (Platform.isWindows ||
              Platform.isMacOS ||
              Platform.isLinux ||
              Platform.isAndroid ||
              Platform.isIOS)
            _Anime4kQuickSettings(settings: playerSettings),
          SettingsTile(
            icon: Icons.tune_rounded,
            title: l10n.playerControls,
            subtitle: l10n.playerControlsSubtitle,
            isLast: true,
            onTap: () => showPlayerControlsDialog(routeContext, ref),
          ),
        ],
      );
    }

    SettingsGroup reader() {
      return SettingsGroup(
        key: SettingsScreen.readerGroupKey,
        title: SettingsSection.reader.title(context),
        children: [
          SettingsTile(
            icon: Icons.chrome_reader_mode_rounded,
            title: appText(
              context,
              english: 'Manga Reader',
              arabic: 'قارئ المانجا',
            ),
            subtitle: appText(
              context,
              english: 'Reading modes, display, navigation and color filters',
              arabic: 'أوضاع القراءة والعرض والتنقل وفلاتر الألوان',
            ),
            isLast: true,
            onTap: () => Navigator.of(routeContext).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const MangaReaderSettingsScreen(),
              ),
            ),
          ),
        ],
      );
    }

    SettingsGroup downloads() {
      final settings = sectionRef.watch(
        generalSettingsProvider.select(
          (s) => (
            concurrency: s.downloadConcurrency,
            parts: s.downloadParallelParts,
            notifications: s.downloadNotifications,
          ),
        ),
      );
      return SettingsGroup(
        title: SettingsSection.downloads.title(context),
        children: [
          SettingsTile(
            icon: Icons.low_priority_rounded,
            title: downloadConcurrencyTitle(),
            subtitle: downloadConcurrencySubtitle(settings.concurrency),
            onTap: () => showDownloadConcurrencyDialog(
              routeContext,
              ref,
              settings.concurrency,
            ),
          ),
          SettingsTile(
            icon: Icons.call_split_rounded,
            title: downloadPartsTitle(),
            subtitle: downloadPartsSubtitle(settings.parts),
            onTap: () =>
                showDownloadPartsDialog(routeContext, ref, settings.parts),
          ),
          SettingsTile(
            icon: Icons.notifications_rounded,
            title: downloadNotificationsTitle(),
            subtitle: downloadNotificationsSubtitle(settings.notifications),
            onTap: () => showDownloadNotificationsDialog(routeContext, ref),
          ),
          SettingsTile(
            icon: Icons.bug_report_outlined,
            title: appText(
              context,
              english: 'Download log',
              arabic: 'سجل التنزيلات (Log)',
            ),
            subtitle: appText(
              context,
              english: 'Track downloads in the log folder. Tap to manage and export.',
              arabic: 'تتبّع التنزيلات في مجلد log. اضغط للتفعيل وعرض الملفات وتصديرها.',
            ),
            isLast: true,
            onTap: () => showDialog<void>(
              context: routeContext,
              builder: (_) => const DownloadLogDialog(),
            ),
          ),
        ],
      );
    }

    SettingsGroup images() {
      final animeDataSettings = sectionRef.watch(
        animeDataSourceSettingsProvider,
      );
      return SettingsGroup(
        title: SettingsSection.images.title(context),
        children: [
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
              english: 'Off loads the standard posters and uses less memory',
              arabic: 'عند التعطيل يتم تحميل البوسترات العادية باستهلاك أقل',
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
              english:
                  'Turn on only if posters do not load: looks them up '
                  'on AniList when the usual host is blocked',
              arabic:
                  'فعّله فقط إذا كانت البوسترات لا تظهر: يبحث عنها في '
                  'AniList عند حجب المصدر المعتاد',
            ),
            value: animeDataSettings.artworkFallback,
            onChanged: (value) => ref
                .read(animeDataSourceSettingsProvider.notifier)
                .setArtworkFallback(value),
            isLast: true,
          ),
        ],
      );
    }

    SettingsGroup appData() {
      return SettingsGroup(
        title: SettingsSection.appData.title(context),
        children: [
          if (!kIsWeb)
            _ClearCacheTile(onTap: () => showClearCacheDialog(routeContext)),
          _FactoryResetTile(routeContext: routeContext),
        ],
      );
    }

    SettingsGroup about() {
      final versionAsync = sectionRef.watch(appVersionProvider);
      return SettingsGroup(
        title: SettingsSection.about.title(context),
        children: [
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
        ],
      );
    }

    return switch (section) {
      SettingsSection.general => general(),
      SettingsSection.player => player(),
      SettingsSection.reader => reader(),
      SettingsSection.downloads => downloads(),
      SettingsSection.images => images(),
      SettingsSection.appData => appData(),
      SettingsSection.about => about(),
    };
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
      below: !settings.anime4kEnabled && !_saving && !_failed
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_saving || _failed) SettingsSaveFeedback(failed: _failed),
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
    final message = switch (status) {
      CacheClearStatus.idle => null,
      CacheClearStatus.running => 'جارٍ مسح الذاكرة المؤقتة…',
      CacheClearStatus.failed => 'تعذّر مسح الذاكرة المؤقتة. جرّب مرة ثانية.',
    };
    return SettingsTile(
      icon: Icons.cleaning_services_rounded,
      title: l10n.clearCache,
      subtitle: ref
          .watch(cacheSizeProvider)
          .when(
            data: (bytes) =>
                '${l10n.clearCacheSubtitle} • ${_formatBytes(bytes)}',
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
      _message = ok ? null : 'تعذّر فتح الرابط. يمكنك نسخه وفتحه يدويًا.';
    });
  }

  Future<void> _copy() async {
    if (_copying) return;
    _copying = true;
    String message;
    try {
      final uri = widget.uri;
      final text = uri.scheme == 'mailto' ? uri.path : uri.toString();
      await Clipboard.setData(ClipboardData(text: text));
      message = 'تم النسخ';
    } catch (_) {
      message = 'تعذّر النسخ. جرّب مرة ثانية.';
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
    actionHint: _launching ? null : 'يفتح خارج التطبيق',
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
                          ? 'نسخ البريد'
                          : 'نسخ الرابط',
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
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      message = 'تم نسخ رقم الإصدار';
    } catch (_) {
      message = 'تعذّر النسخ. جرّب مرة ثانية.';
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
            tooltip: 'نسخ رقم الإصدار',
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
