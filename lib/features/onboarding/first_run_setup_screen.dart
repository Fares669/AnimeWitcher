import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_download.dart';
import 'package:animewitcher/features/player/presentation/widgets/anime4k_player_sheet.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart'
    show SettingsChoices;
import 'package:animewitcher/shared/widgets/live_previews.dart';

/// Whether the first-launch setup has been completed on this install.
///
/// One flag for the whole screen rather than one per question: the screen
/// is shown once, and each answer is also stored by its own setting, which
/// settings can change later.
class FirstRunSetup {
  // v8: the manga choice and an account step in every build.
  static const String storageKey = 'first_run_setup_v8';

  static bool isDone(StorageService storage) {
    try {
      return storage.getString(storageKey) == 'done';
    } catch (_) {
      // Unreadable storage should not put the setup in front of someone on
      // every launch.
      return true;
    }
  }

  static Future<void> markDone(StorageService storage) =>
      storage.setString(storageKey, 'done');
}

/// Opens the setup over everything, and waits until it is finished.
Future<void> showFirstRunSetup(BuildContext context) {
  final duration = MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : const Duration(milliseconds: 250);
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: duration,
      reverseTransitionDuration: duration == Duration.zero
          ? Duration.zero
          : const Duration(milliseconds: 300),
      pageBuilder: (_, _, _) => const FirstRunSetupScreen(),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

enum _Step { appearance, player, account }

/// The first-launch setup, one part of the app at a time: how it looks,
/// the player, then the account.
/// Each step has its choices on one side and a picture of that part of the
/// app on the other, redrawn as the choices change.
///
/// Everything here is also in settings; the screen exists so a new viewer
/// meets the choices once, with a preview, instead of finding them later.
/// It takes the place of the earlier welcome dialog, which asked for the
/// theme, the skip options and a sign-in in a smaller box of its own.
class FirstRunSetupScreen extends ConsumerStatefulWidget {
  const FirstRunSetupScreen({super.key});

  @override
  ConsumerState<FirstRunSetupScreen> createState() =>
      _FirstRunSetupScreenState();
}

class _FirstRunSetupScreenState extends ConsumerState<FirstRunSetupScreen> {
  late AppLayoutStyle _layout;
  late bool _anime4k;
  late Anime4kMode _mode;
  late bool _skipSegments;
  late bool _skipIntro;
  late bool _skipCredits;
  late FillerBehaviour _filler;
  late bool _mangaTab;
  _Step _selectedStep = _Step.appearance;
  final _optionsScroll = ScrollController();

  void _goTo(_Step step) {
    // The pinned Next button stays visible even at the bottom of a preview.
    // Always start the new step at its title rather than mid-way through it.
    if (_optionsScroll.hasClients) _optionsScroll.jumpTo(0);
    setState(() {
      _selectedStep = step;
      _finishFailed = false;
    });
  }

  @override
  void dispose() {
    _optionsScroll.dispose();
    super.dispose();
  }

  bool _finishing = false;
  bool _finishFailed = false;

  /// Desktops and tablets choose among three layouts; phones have one.
  bool get _isDesktop => appLayoutsAvailable(context);

  /// [_layout] as this screen can draw it: a choice another kind of screen
  /// made reads as the dock here.
  AppLayoutStyle get _effectiveLayout =>
      effectiveAppLayout(stored: _layout, isDesktopPlatform: _isDesktop);

  List<_Step> get _steps => [
    _Step.appearance,
    _Step.player,
    // Always: a build without the account service says so here, rather
    // than the step silently not being there.
    _Step.account,
  ];

  @override
  void initState() {
    super.initState();
    _layout = ref.read(appLayoutStyleProvider) ?? AppLayoutStyle.dock;
    final player =
        ref.read(playerSettingsProvider).asData?.value ??
        const PlayerSettings();
    _anime4k = player.anime4kEnabled;
    _mode = player.anime4kMode == Anime4kMode.off
        ? Anime4kMode.a
        : player.anime4kMode;
    _skipSegments = player.skipSegmentsEnabled;
    _skipIntro = player.autoSkipIntro;
    _skipCredits = player.autoSkipCredits;
    _filler = player.fillerBehaviour;
    _mangaTab = ref.read(mangaHasOwnTabProvider);
  }

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() {
      _finishing = true;
      _finishFailed = false;
    });
    try {
      await _saveChoicesAndFinish();
    } catch (_) {
      if (!mounted) return;
      setState(() => _finishFailed = true);
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  Future<void> _saveChoicesAndFinish() async {
    // Held before the awaits below: the download outlives this screen, so it
    // is started on the app's container rather than on this widget.
    final container = ProviderScope.containerOf(context, listen: false);
    if (_isDesktop) {
      ref.read(appLayoutStyleProvider.notifier).select(_effectiveLayout);
    }
    if (_mangaTab != ref.read(mangaHasOwnTabProvider)) {
      await ref.read(generalSettingsProvider.notifier).setMangaTab(_mangaTab);
    }

    final settings = ref.read(playerSettingsProvider.notifier);
    final player =
        ref.read(playerSettingsProvider).asData?.value ??
        const PlayerSettings();
    if (_skipSegments != player.skipSegmentsEnabled) {
      await settings.setSkipSegmentsEnabled(_skipSegments);
    }
    // Automatic skipping is under skipping: with that off, so are these.
    final autoIntro = _skipSegments && _skipIntro;
    final autoCredits = _skipSegments && _skipCredits;
    if (autoIntro != player.autoSkipIntro) {
      await settings.setAutoSkipIntro(autoIntro);
    }
    if (autoCredits != player.autoSkipCredits) {
      await settings.setAutoSkipCredits(autoCredits);
    }
    if (_filler != player.fillerBehaviour) {
      await settings.setFillerBehaviour(_filler);
    }
    if (_anime4k != player.anime4kEnabled) {
      await settings.setAnime4kEnabled(_anime4k);
    }
    if (_anime4k && _mode != player.anime4kMode) {
      await settings.setAnime4kMode(_mode);
    }
    // Keep the setup visible if final preferences cannot be recorded, and
    // don't start an optional shader download again on a persistence retry.
    await FirstRunSetup.markDone(container.read(storageServiceProvider));
    if (_anime4k && player.anime4kShaderDirectory.trim().isEmpty) {
      // The shaders are a separate download. It runs behind the app rather
      // than in front of the first screen; the player applies them once
      // they are there.
      unawaited(
        container
            .read(anime4kDownloaderProvider)
            .download()
            .then(
              (result) => container
                  .read(playerSettingsProvider.notifier)
                  .setAnime4kShaderDirectory(result.directory),
            )
            .catchError((Object _) {
              // Settings → Anime4K offers the download again.
            }),
      );
    }

    if (mounted) Navigator.of(context).pop();
  }

  void _openSignIn() {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => const AnimeWitcherAccountScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final steps = _steps;
    final index = steps.indexOf(_selectedStep);
    final step = steps[index];
    final isLast = index == steps.length - 1;
    final wide = MediaQuery.sizeOf(context).width >= 820;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final themeStyle = ref.watch(appThemeStyleProvider);
    // Sources and account refreshes should not rebuild the initial
    // previews. The account snapshot is only rendered on the last step.
    final profile = step == _Step.account
        ? ref.watch(
            animeWitcherAccountControllerProvider.select(
              (account) => account.asData?.value.profile,
            ),
          )
        : null;

    final options = _StepPanel(
      stepNumber: index + 1,
      stepCount: steps.length,
      title: switch (step) {
        _Step.appearance => appText(
          context,
          english: 'Appearance',
          arabic: 'المظهر',
        ),
        _Step.player => appText(context, english: 'Player', arabic: 'المشغل'),
        _Step.account => appText(context, english: 'Account', arabic: 'الحساب'),
      },
      description: switch (step) {
        _Step.appearance => appText(
          context,
          english: 'Choose app colors and where navigation appears.',
          arabic: 'ألوان التطبيق ومكان قائمة التنقل.',
        ),
        _Step.player => appText(
          context,
          english: 'Improve video quality and skip intros and credits.',
          arabic: 'تحسين الصورة وتخطي المقدمة والخاتمة.',
        ),
        _Step.account => appText(
          context,
          english: 'Sign in to sync your library and watch history. This is optional.',
          arabic: 'تسجيل الدخول اختياري لمزامنة المكتبة وسجل المشاهدة.',
        ),
      },
      onBack: index == 0 ? null : () => _goTo(steps[index - 1]),
      onNext: isLast ? _finish : () => _goTo(steps[index + 1]),
      busy: _finishing,
      finishFailed: _finishFailed,
      nextLabel: isLast
          ? appText(context, english: 'Start watching', arabic: 'ابدأ المشاهدة')
          : appText(context, english: 'Next', arabic: 'التالي'),
      children: switch (step) {
        _Step.appearance => [
          _Heading(appText(context, english: 'Colors', arabic: 'الألوان')),
          SettingsChoices<AppThemeStyle>.onboarding(
            values: AppThemeStyle.values,
            selected: themeStyle,
            label: (style) => style.label(english: appUsesEnglish(context)),
            swatch: (style) => style.swatch,
            // Applied at once, so the app around the setup changes too.
            onSelected: (style) =>
                ref.read(appThemeStyleProvider.notifier).select(style),
          ),
          // Phones have no layout to choose: the bar and the side menu.
          if (_isDesktop) ...[
            _Heading(
              appText(context, english: 'App layout', arabic: 'شكل التطبيق'),
            ),
            for (final style in appLayoutChoices(wide: true))
              _OptionTile(
                selected: style == _effectiveLayout,
                icon: switch (style) {
                  AppLayoutStyle.dock => Icons.call_to_action_rounded,
                  AppLayoutStyle.sideRail => Icons.view_sidebar_rounded,
                  AppLayoutStyle.topBar => Icons.web_asset_rounded,
                },
                title: style.label(english: appUsesEnglish(context)),
                subtitle: style.description(english: appUsesEnglish(context)),
                onTap: () => setState(() => _layout = style),
              ),
          ],
          // One compact row rather than two tiles: the step already holds
          // the colours and the layouts, and must still fit with its Next.
          // Its own Material, so the row's ink shows over the panel.
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              key: const ValueKey<String>('setup-manga-own-tab'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              secondary: const Icon(Icons.menu_book_rounded),
              title: Text(
                appText(
                  context,
                  english: 'Show Manga in navigation',
                  arabic: 'قسم خاص للمانجا في الشريط',
                ),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                appText(
                  context,
                  english: 'When off, new chapters appear on Home.',
                  arabic: 'بدونه تظهر الفصول الجديدة في الرئيسية.',
                ),
                style: TextStyle(color: Colors.white.withValues(alpha: 0.55)),
              ),
              value: _mangaTab,
              onChanged: (value) => setState(() => _mangaTab = value),
            ),
          ),
        ],
        _Step.player => [
          _SwitchTile(
            value: _anime4k,
            title: appText(
              context,
              english: 'Anime4K · Video enhancement',
              arabic: 'Anime4K · تحسين الصورة',
            ),
            subtitle: appText(
              context,
              english: 'Requires a one-time download and a compatible GPU.',
              arabic: 'يتطلّب تنزيلًا لمرة واحدة ومعالج رسوميات مناسبًا.',
            ),
            onChanged: (value) => setState(() => _anime4k = value),
          ),
          if (_anime4k)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsChoices<Anime4kMode>.onboarding(
                    values: [
                      for (final mode in Anime4kMode.values)
                        if (mode != Anime4kMode.off) mode,
                    ],
                    selected: _mode,
                    label: (mode) => mode.label,
                    onSelected: (mode) => setState(() => _mode = mode),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    anime4kModeHint(context, _mode),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.6),
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          _SwitchTile(
            value: _skipSegments,
            title: appText(
              context,
              english: 'Skip intros and credits',
              arabic: 'تخطي المقدمة والخاتمة',
            ),
            subtitle: appText(
              context,
              english: 'Show a Skip button when the intro or credits begin.',
              arabic: 'يعرض زر التخطي عند بدء كل منهما.',
            ),
            onChanged: (value) => setState(() => _skipSegments = value),
          ),
          // The automatic versions only mean something once skipping is on.
          if (_skipSegments) ...[
            _SwitchTile(
              nested: true,
              value: _skipIntro,
              title: appText(
                context,
                english: 'Automatically skip intros',
                arabic: 'تخطي المقدمة تلقائيًا',
              ),
              subtitle: appText(
                context,
                english: 'No need to press Skip.',
                arabic: 'بدون الضغط على الزر.',
              ),
              onChanged: (value) => setState(() => _skipIntro = value),
            ),
            _SwitchTile(
              nested: true,
              value: _skipCredits,
              title: appText(
                context,
                english: 'Automatically skip credits',
                arabic: 'تخطي الخاتمة تلقائيًا',
              ),
              subtitle: appText(
                context,
                english: 'Skip as soon as the credits begin.',
                arabic: 'ينتقل مباشرة عند بدء الخاتمة.',
              ),
              onChanged: (value) => setState(() => _skipCredits = value),
            ),
          ],
          _Heading(
            appText(context, english: 'Filler episodes', arabic: 'حلقات الفلر'),
          ),
          SettingsChoices<FillerBehaviour>.onboarding(
            values: FillerBehaviour.values,
            selected: _filler,
            label: (option) => switch (option) {
              FillerBehaviour.off => appText(
                context,
                english: 'Play',
                arabic: 'تشغيلها',
              ),
              FillerBehaviour.note => appText(
                context,
                english: 'Show a Skip button',
                arabic: 'تنبيه مع زر تخطي',
              ),
              FillerBehaviour.skip => appText(
                context,
                english: 'Skip',
                arabic: 'تخطيها',
              ),
            },
            onSelected: (option) => setState(() => _filler = option),
          ),
          Text(
            switch (_filler) {
              FillerBehaviour.off => appText(
                context,
                english: 'Play filler episodes normally.',
                arabic: 'تُشغّل حلقات الفلر كغيرها.',
              ),
              FillerBehaviour.note => appText(
                context,
                english:
                    'Show a notice and a button to skip the filler episode.',
                arabic: 'يعرض تنبيهًا وخيار تخطي حلقة الفلر.',
              ),
              FillerBehaviour.skip => appText(
                context,
                english: 'Continue with the next story episode.',
                arabic: 'يستمر التشغيل من حلقة القصة التالية.',
              ),
            },
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.6),
              fontSize: 12,
            ),
          ),
        ],
        _Step.account => [
          if (!AnimeWitcherAccountConfig.firebaseConfigured)
            Text(
              key: const ValueKey<String>('setup-account-unavailable'),
              appText(
                context,
                english: 'Sign-in is unavailable in this build. Use the GitHub version to sign in.',
                arabic: 'تسجيل الدخول غير متاح في هذه النسخة. استخدم نسخة GitHub لتسجيل الدخول.',
              ),
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.7),
                height: 1.5,
              ),
            )
          else if (profile != null)
            _OptionTile(
              selected: true,
              isChoice: false,
              icon: Icons.account_circle_rounded,
              title: profile.userName?.trim().isNotEmpty == true
                  ? profile.userName!.trim()
                  : appText(
                      context,
                      english: 'Signed in',
                      arabic: 'تم تسجيل الدخول',
                    ),
              subtitle: profile.email ?? '',
              onTap: _finishing ? null : _openSignIn,
            )
          else ...[
            FilledButton.tonalIcon(
              onPressed: _finishing ? null : _openSignIn,
              icon: const Icon(Icons.login_rounded),
              label: Text(
                appText(context, english: 'Sign in', arabic: 'تسجيل الدخول'),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Text(
              appText(
                context,
                english: 'You can sign in later in Settings.',
                arabic: 'يمكنك تسجيل الدخول لاحقًا من الإعدادات.',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.55),
                fontSize: 12,
              ),
            ),
          ],
        ],
      },
    );

    // A phone sees its own home: upright, in the layout it picked.
    final phoneHome = !_isDesktop && step == _Step.appearance;
    final preview = LivePreviewFrame(
      caption: appText(
        context,
        english: 'Live preview',
        arabic: 'معاينة مباشرة',
      ),
      designSize: phoneHome ? LivePreviewFrame.phoneSize : null,
      note: step == _Step.player && _skipSegments && _skipIntro
          ? appText(
              context,
              english: 'Playback starts after the intro without showing the Skip button.',
              arabic: 'تبدأ الحلقة بعد المقدمة دون إظهار زر التخطي.',
            )
          : null,
      child: AnimatedSwitcher(
        duration: reducedMotion
            ? Duration.zero
            : const Duration(milliseconds: 250),
        child: KeyedSubtree(
          key: ValueKey(step),
          child: switch (step) {
            _Step.appearance => HomeLayoutPreview(
              layout: _effectiveLayout,
              theme: themeStyle,
              phone: phoneHome,
              // The switch below shows on the bar at once.
              mangaTab: _mangaTab,
            ),
            _Step.player => PlayerSettingsPreview(
              anime4k: _anime4k,
              mode: _mode,
              skipSegments: _skipSegments,
              skipIntro: _skipIntro,
              skipCredits: _skipCredits,
            ),
            _Step.account => _AccountPreview(signedIn: profile != null),
          },
        ),
      ),
    );

    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_finishing && index > 0) _goTo(steps[index - 1]);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0E0E0D),
        // On a narrow screen the page scrolls; Back and Next stay at its foot.
        bottomNavigationBar: wide
            ? null
            : SafeArea(
                child: Container(
                  color: const Color(0xFF161615),
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                  child: options.buttons(context),
                ),
              ),
        body: SafeArea(
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 400,
                      child: ColoredBox(
                        color: const Color(0xFF161615),
                        child: Column(
                          children: [
                            Expanded(
                              child: SingleChildScrollView(
                                controller: _optionsScroll,
                                child: options,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(28, 8, 28, 24),
                              child: options.buttons(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 72, 32, 32),
                        child: preview,
                      ),
                    ),
                  ],
                )
              : ListView(
                  controller: _optionsScroll,
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    options,
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                      child: AspectRatio(
                        aspectRatio: phoneHome ? 0.8 : 1.2,
                        child: preview,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

// ── The choices side ─────────────────────────────────────────────────────

class _StepPanel extends StatelessWidget {
  const _StepPanel({
    required this.stepNumber,
    required this.stepCount,
    required this.title,
    required this.description,
    required this.children,
    required this.onBack,
    required this.onNext,
    required this.nextLabel,
    required this.busy,
    required this.finishFailed,
  });

  final int stepNumber;
  final int stepCount;
  final String title;
  final String description;
  final List<Widget> children;
  final VoidCallback? onBack;
  final VoidCallback onNext;
  final String nextLabel;
  final bool busy;
  final bool finishFailed;

  /// Back and Next, kept apart from the choices so the screen can pin them
  /// to its foot: a long step must never push Next out of sight.
  Widget buttons(BuildContext context) {
    return Row(
      children: [
        if (onBack != null) ...[
          OutlinedButton(
            onPressed: busy ? null : onBack,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.25)),
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            child: Text(appText(context, english: 'Back', arabic: 'رجوع')),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: FilledButton(
            onPressed: busy ? null : onNext,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            child: Text(
              nextLabel,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final muted = Colors.white.withValues(alpha: 0.6);
    return Container(
      color: const Color(0xFF161615),
      padding: const EdgeInsets.fromLTRB(28, 64, 28, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 4,
            children: [
              Text(
                'AnimeWitcher',
                style: TextStyle(
                  color: accent,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 1; i <= stepCount; i++)
                    AnimatedContainer(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      margin: const EdgeInsetsDirectional.only(start: 5),
                      width: i == stepNumber ? 22 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: i <= stepNumber
                            ? accent
                            : Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 26),
          Text(
            appText(
              context,
              english: 'Step $stepNumber of $stepCount',
              arabic: 'الخطوة $stepNumber من $stepCount',
            ),
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Semantics(
            header: true,
            child: Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            description,
            style: TextStyle(color: muted, fontSize: 13, height: 1.5),
          ),
          if (busy || finishFailed)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  busy
                      ? appText(
                          context,
                          english: 'Saving your choices…',
                          arabic: 'جارٍ حفظ خياراتك…',
                        )
                      : appText(
                          context,
                          english: 'Couldn’t save your choices. Try again.',
                          arabic: 'تعذّر حفظ الخيارات. جرّب مرة ثانية.',
                        ),
                  style: TextStyle(
                    color: busy ? Colors.white70 : Colors.orangeAccent,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 16),
          for (final child in children) ...[child, const SizedBox(height: 10)],
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.selected,
    this.isChoice = true,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final bool isChoice;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Semantics(
      button: true,
      selected: isChoice ? selected : null,
      child: Material(
        color: const Color(0xFF232322),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? accent : Colors.transparent,
                width: 2,
              ),
            ),
            child: Row(
              children: [
                Icon(icon, color: selected ? accent : Colors.white70),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.6),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (selected) Icon(Icons.check_circle_rounded, color: accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchTile extends StatelessWidget {
  const _SwitchTile({
    required this.value,
    required this.title,
    required this.subtitle,
    required this.onChanged,
    this.nested = false,
  });

  final bool value;
  final String title;
  final String subtitle;
  final ValueChanged<bool> onChanged;

  /// Drawn indented under the switch it depends on.
  final bool nested;

  @override
  Widget build(BuildContext context) {
    final tile = Material(
      color: nested ? const Color(0xFF1C1C1B) : const Color(0xFF232322),
      borderRadius: BorderRadius.circular(14),
      child: SwitchListTile(
        value: value,
        onChanged: onChanged,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.6),
            fontSize: 12,
            height: 1.4,
          ),
        ),
      ),
    );
    if (!nested) return tile;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22),
      child: tile,
    );
  }
}

/// What an account keeps, for the sign-in step.
class _AccountPreview extends StatelessWidget {
  const _AccountPreview({required this.signedIn});

  final bool signedIn;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final rows = <(IconData, String, String)>[
      (
        Icons.video_library_rounded,
        appText(
          context,
          english: 'Your library and lists',
          arabic: 'مكتبتك وقوائمك',
        ),
        appText(
          context,
          english: 'Keep them in sync across devices.',
          arabic: 'نفسها على كل أجهزتك.',
        ),
      ),
      (
        Icons.history_rounded,
        appText(context, english: 'Watch history', arabic: 'سجل المشاهدة'),
        appText(
          context,
          english: 'Pick up where you left off, even on another device.',
          arabic: 'تكمل من حيث توقفت، حتى على جهاز آخر.',
        ),
      ),
      (
        Icons.forum_rounded,
        appText(
          context,
          english: 'Comments and ratings',
          arabic: 'التعليقات والتقييمات',
        ),
        appText(
          context,
          english: 'Share your thoughts on episodes and anime.',
          arabic: 'شارك رأيك في الحلقات والأنميات.',
        ),
      ),
    ];

    return Directionality(
      textDirection: appUsesEnglish(context)
          ? TextDirection.ltr
          : TextDirection.rtl,
      child: Container(
        color: const Color(0xFF141413),
        padding: const EdgeInsets.symmetric(horizontal: 90, vertical: 60),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: accent.withValues(alpha: 0.15),
              ),
              child: Icon(
                signedIn ? Icons.verified_user_rounded : Icons.person_rounded,
                color: accent,
                size: 52,
              ),
            ),
            const SizedBox(height: 30),
            for (final (icon, title, subtitle) in rows)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF232322),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Icon(icon, color: accent, size: 30),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            subtitle,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (signedIn)
                      Icon(Icons.check_circle_rounded, color: accent),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
