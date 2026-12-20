import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show Bidi;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/details/presentation/source_picker.dart';
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';

import '../../data/adaptive_line_source.dart';
import '../playback_settings_speed_labels.dart';
import '../upscaling_labels.dart';

/// The desktop player's settings panel: one ⚙ button opens it above the
/// bar, and the picture and speed choices live in it as tabs instead of as a
/// row of separate buttons.
///
/// A tab is drawn only when it has something to change: the picture tab for
/// Anime4K and the picture size, the speed tab where the source can be sped
/// up. Each is also hidden by its own switch in "player controls".
class PlayerSettingsPanel extends StatefulWidget {
  const PlayerSettingsPanel({
    super.key,
    required this.showAnime4k,
    required this.anime4kMode,
    required this.onAnime4kMode,
    required this.showResize,
    required this.resizeIndex,
    required this.resizeLabels,
    required this.onResize,
    required this.showSpeed,
    required this.speed,
    this.minSpeed = 0.5,
    required this.maxSpeed,
    required this.onSpeed,
    this.adaptiveLines,
    this.onAdaptiveLines,
    this.qualityLabel,
    this.recoverSource = false,
    this.focusRecoveryOnOpen = false,
    this.loadQualityChoices,
    this.qualityContext,
    this.qualitySelection,
    this.onDismiss,
    this.scrollInsidePanel = false,
  });

  /// Independent line enhancement can still be selected with Anime4K Off.
  final AdaptiveLines? adaptiveLines;
  final ValueChanged<AdaptiveLines>? onAdaptiveLines;

  final bool showAnime4k;
  final Anime4kMode anime4kMode;
  final ValueChanged<Anime4kMode> onAnime4kMode;

  final bool showResize;
  final int resizeIndex;
  final List<String> resizeLabels;
  final ValueChanged<int> onResize;

  final bool showSpeed;
  final double speed;
  final double minSpeed;
  final double maxSpeed;
  final ValueChanged<double> onSpeed;

  /// What is playing now, shown on the quality row; null hides the row.
  final String? qualityLabel;

  /// On startup or failure, open the server list in one tap. Its Back
  /// button still leads to the ordinary settings, not out of the episode.
  final bool recoverSource;

  /// A keyboard-opened recovery list starts at its existing Back action.
  final bool focusRecoveryOnOpen;

  /// Every source the episode has, fetched when the quality list opens —
  /// the same list the picker before playback shows.
  final Future<List<PlayerPanelChoice>> Function()? loadQualityChoices;

  /// Episode identity: the prior episode's list must never live on.
  final Object? qualityContext;

  /// Current playback, independent of the episode's cached inventory.
  final PlayerQualityKey? qualitySelection;

  /// The in-player overlay takes keyboard focus and lets its host close it.
  final VoidCallback? onDismiss;

  /// Keep the rounded panel surface in place while its contents scroll.
  final bool scrollInsidePanel;

  /// Whether the panel has anything to show; the ⚙ button is left out
  /// when it would open an empty panel.
  static bool hasContent({
    required bool showAnime4k,
    required bool showResize,
    required bool showSpeed,
    bool hasQuality = false,
  }) => showAnime4k || showResize || showSpeed || hasQuality;

  @override
  State<PlayerSettingsPanel> createState() => _PlayerSettingsPanelState();
}

// The player panel stays dark in either app theme. Resolve text accents
// against the brightest composite of its translucent surface rather than
// blindly adopting a dark primary from the light Material color scheme.
Color _panelAccent(Color primary) {
  const maxSurface = 0xff252523;
  final background = const Color(maxSurface).computeLuminance();
  final minimum = (background + .05) * 4.5 - .05;
  final opaque = primary.withValues(alpha: 1);
  if (opaque.computeLuminance() >= minimum) return opaque;
  var lower = 0.0;
  var upper = 1.0;
  for (var iteration = 0; iteration < 8; iteration++) {
    final factor = (lower + upper) * .5;
    final blended = Color.lerp(opaque, Colors.white, factor)!;
    if (blended.computeLuminance() >= minimum) {
      upper = factor;
    } else {
      lower = factor;
    }
  }
  return Color.lerp(opaque, Colors.white, upper)!;
}

enum _Tab { picture, speed }

/// A sub-list the picture tab opens from one of its rows.
enum _Sub { none, size, quality }

/// A server link may resolve to a different playback URL. Keep both opaque
/// identities private to the picker; use the displayed rendition only as a
/// fallback when there is no exact link. Never expose a signed URL in a key.
typedef PlayerQualityKey = ({
  String url,
  String? refreshUrl,
  (String, StreamSourceLanguage, StreamSourceAudioType?, String) rendition,
});

/// One entry in a list the panel opens: a label, whether it is the current
/// one, and what choosing it does.
class PlayerPanelChoice {
  const PlayerPanelChoice({
    required this.label,
    required this.selected,
    required this.onTap,
    this.sectionLabel,
    this.language,
    this.audioType,
    this.selectionKey,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? sectionLabel;
  final StreamSourceLanguage? language;
  final StreamSourceAudioType? audioType;
  final PlayerQualityKey? selectionKey;
}

/// The picker owns one completed source snapshot. Group it once instead of
/// re-scanning all rows on every playback update or language/audio toggle.
class _QualitySources {
  _QualitySources(
    this.ungrouped,
    this.groups,
    this.languages,
    this.defaultLanguage,
  );

  final List<PlayerPanelChoice> ungrouped;
  final Map<StreamSourceLanguage, _LanguageSources> groups;
  final List<StreamSourceLanguage> languages;
  final StreamSourceLanguage? defaultLanguage;

  bool get isEmpty => languages.isEmpty && ungrouped.isEmpty;

  PlayerQualityKey? _resolvedKey;
  PlayerPanelChoice? _resolvedChoice;

  // Switching the active stream must not refetch the inventory or rescan
  // on every position, title, focus or chip update. A tie is not a match:
  // two identically labelled mirrors cannot both be the active one.
  PlayerPanelChoice? current(PlayerQualityKey? active) {
    if (active == null) return null;
    if (_resolvedKey == active) return _resolvedChoice;
    _resolvedKey = active;
    _resolvedChoice = null;
    var best = 0;
    for (final group in groups.values) {
      for (final choices in group.choicesByMode.values) {
        for (final choice in choices) {
          final key = choice.selectionKey;
          if (key == null) continue;
          final direct = key.url.isNotEmpty && key.url == active.url;
          final refresh = active.refreshUrl;
          final server =
              refresh != null &&
              refresh.isNotEmpty &&
              (refresh == key.url || refresh == key.refreshUrl);
          final link = direct ? 4 : (server ? 2 : 0);
          final score = link + (key.rendition == active.rendition ? 1 : 0);
          if (score > best) {
            _resolvedChoice = choice;
            best = score;
          } else if (score == best) {
            _resolvedChoice = null;
          }
        }
      }
    }
    return _resolvedChoice;
  }

  factory _QualitySources.fromChoices(List<PlayerPanelChoice> choices) {
    final groups = <StreamSourceLanguage, _LanguageSources>{};
    for (final choice in choices) {
      final language = choice.language;
      if (language == null) continue;
      (groups[language] ??= _LanguageSources()).add(choice);
    }
    if (groups.isEmpty) {
      return _QualitySources(choices, groups, const [], null);
    }
    // The previous picker chose the first selected group in enum order,
    // not the group whose selected choice was first in server order.
    final languages = [
      for (final language in StreamSourceLanguage.values)
        if (groups.containsKey(language)) language,
    ];
    StreamSourceLanguage? selected;
    for (final language in languages) {
      final group = groups[language]!;
      group.finish();
      if (group.hasSelection) selected ??= language;
    }
    return _QualitySources(
      const [],
      groups,
      languages,
      selected ?? languages.first,
    );
  }
}

class _LanguageSources {
  final choicesByMode = <StreamSourceAudioType?, List<PlayerPanelChoice>>{};
  StreamSourceAudioType? _selectedMode;
  bool hasSelection = false;
  late final List<StreamSourceAudioType> modes;
  StreamSourceAudioType? defaultMode;

  void add(PlayerPanelChoice choice) {
    final mode = choice.audioType;
    (choicesByMode[mode] ??= <PlayerPanelChoice>[]).add(choice);
    if (choice.selected) {
      hasSelection = true;
      final previous = _selectedMode;
      if (mode != null && (previous == null || mode.index < previous.index)) {
        _selectedMode = mode;
      }
    }
  }

  void finish() {
    modes = [
      for (final mode in StreamSourceAudioType.values)
        if (choicesByMode.containsKey(mode)) mode,
    ];
    if (modes.isEmpty) return;
    // Unlabelled audio was only displayed when the language had no modes.
    choicesByMode.remove(null);
    defaultMode = _selectedMode ?? modes.first;
  }
}

class _PlayerSettingsPanelState extends State<PlayerSettingsPanel> {
  late _Tab _tab = _tabs.first;
  late _Sub _sub = widget.recoverSource && widget.qualityLabel != null
      ? _Sub.quality
      : _Sub.none;
  final _scope = FocusScopeNode(debugLabel: 'player_settings_scope');
  final _sizeFocus = FocusNode(debugLabel: 'player_settings_size');
  final _qualityFocus = FocusNode(debugLabel: 'player_settings_quality');
  final _subBackFocus = FocusNode(debugLabel: 'player_settings_submenu_back');
  final _retryFocus = FocusNode(debugLabel: 'player_settings_source_retry');
  FocusNode? _returnFocus;

  /// The source projection, shared for this opening unless the user retries.
  Future<_QualitySources>? _qualityFuture;
  PlayerQualityKey? _filterOrigin;
  ({
    List<PlayerPanelChoice> choices,
    Color accent,
    double maxHeight,
    bool english,
    PlayerPanelChoice? selection,
    Widget body,
  })?
  _qualityRows;
  StreamSourceLanguage? _sourceLanguage;
  StreamSourceAudioType? _sourceAudioType;
  ({Color raw, Color resolved})? _accent;

  Color _visibleAccent(Color raw) {
    final cached = _accent;
    if (cached != null && cached.raw == raw) return cached.resolved;
    final resolved = _panelAccent(raw);
    _accent = (raw: raw, resolved: resolved);
    return resolved;
  }

  List<_Tab> get _tabs => [
    if (widget.showAnime4k ||
        widget.showResize ||
        widget.qualityLabel != null ||
        widget.adaptiveLines != null)
      _Tab.picture,
    if (widget.showSpeed) _Tab.speed,
  ];

  void _selectSourceLanguage(StreamSourceLanguage language) {
    setState(() {
      _qualityRows = null;
      _sourceLanguage = language;
      _sourceAudioType = null;
    });
  }

  void _selectSourceAudioType(
    StreamSourceLanguage language,
    StreamSourceAudioType audioType,
  ) {
    setState(() {
      _qualityRows = null;
      _sourceLanguage = language;
      _sourceAudioType = audioType;
    });
  }

  Future<_QualitySources> _loadQuality() =>
      Future<List<PlayerPanelChoice>>.sync(
        () => widget.loadQualityChoices?.call() ?? const <PlayerPanelChoice>[],
      ).then(_QualitySources.fromChoices);

  @override
  void initState() {
    super.initState();
    // The direct recovery list bypasses the top-level autofocus tab and
    // _openSub. Transfer focus once, not when the inventory/frame arrives.
    if (widget.focusRecoveryOnOpen && _sub == _Sub.quality) {
      _scheduleFocus(_subBackFocus, _Sub.quality);
    }
  }

  void _scheduleFocus(FocusNode node, _Sub expected) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _sub == expected &&
          node.context != null &&
          ModalRoute.isCurrentOf(context) != false) {
        node.requestFocus();
      }
    });
  }

  void _revealQualityBack() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _sub != _Sub.quality) return;
      final target = _subBackFocus.context;
      if (target == null) return;
      // The inventory skeleton is taller than the old spinner. Do not retain
      // the main panel's bottom scroll position or move touch focus.
      Scrollable.ensureVisible(
        target,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  void _retryQuality() {
    final wasFocused = _retryFocus.hasFocus;
    setState(() => _qualityFuture = null);
    if (wasFocused) _scheduleFocus(_subBackFocus, _Sub.quality);
    _revealQualityBack();
  }

  void _returnToMain() {
    final origin = _returnFocus;
    final row = _sub == _Sub.quality ? _qualityFocus : _sizeFocus;
    _returnFocus = null;
    _sub = _Sub.none;
    _qualityRows = null;
    if (origin != null) {
      _scheduleFocus(origin, _Sub.none);
      return;
    }
    // A short submenu can collapse the enclosing scroll extent. Restore
    // the initiating row to the viewport without stealing touch focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _sub != _Sub.none) return;
      final target = row.context;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  void _back() => setState(_returnToMain);

  void _openSub(_Sub target, FocusNode trigger) {
    final keyboardOwnsTrigger = trigger.hasFocus;
    setState(() {
      _returnFocus = keyboardOwnsTrigger ? trigger : null;
      _sub = target;
      if (target == _Sub.quality && _filterOrigin != widget.qualitySelection) {
        // Back retains a deliberate filter unless playback changed.
        _filterOrigin = widget.qualitySelection;
        _sourceLanguage = null;
        _sourceAudioType = null;
      }
    });
    if (keyboardOwnsTrigger) _scheduleFocus(_subBackFocus, target);
    if (target == _Sub.quality) _revealQualityBack();
  }

  KeyEventResult _handlePanelKey(FocusNode _, KeyEvent event) {
    final key = event.logicalKey;
    final trigger = switch (_sub) {
      _Sub.size => _sizeFocus,
      _Sub.quality => _qualityFocus,
      _Sub.none => null,
    };
    if (event is KeyDownEvent) {
      // A list opened with a pointer can become keyboard-owned before it
      // closes. Restore its own trigger, not the top-level Picture tab.
      if (trigger != null &&
          (key == LogicalKeyboardKey.tab ||
              key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.space)) {
        _returnFocus ??= trigger;
      }
      if (_sub != _Sub.none && key == LogicalKeyboardKey.escape) {
        _back();
        return KeyEventResult.handled;
      }
      if (widget.onDismiss case final dismiss?) {
        if (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.keyS) {
          dismiss();
          return KeyEventResult.handled;
        }
      }
    }
    if (widget.onDismiss != null &&
        (event is KeyDownEvent || event is KeyRepeatEvent)) {
      final direction = switch (key) {
        LogicalKeyboardKey.arrowUp => TraversalDirection.up,
        LogicalKeyboardKey.arrowDown => TraversalDirection.down,
        LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
        LogicalKeyboardKey.arrowRight => TraversalDirection.right,
        _ => null,
      };
      if (direction != null) {
        _returnFocus ??= trigger;
        // The parent also uses the arrows. Keep them here even at an edge.
        FocusManager.instance.primaryFocus?.focusInDirection(direction);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _retryFocus.dispose();
    _subBackFocus.dispose();
    _sizeFocus.dispose();
    _qualityFocus.dispose();
    _scope.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(PlayerSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.qualityContext != oldWidget.qualityContext) {
      _qualityFuture = null;
      _qualityRows = null;
      _filterOrigin = null;
      _sourceLanguage = null;
      _sourceAudioType = null;
      if (_sub == _Sub.quality) _returnToMain();
    }
    if (_sub == _Sub.quality && widget.qualityLabel == null ||
        _sub == _Sub.size && !widget.showResize) {
      _returnToMain();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs;
    if (tabs.isEmpty) return const SizedBox.shrink();
    if (!tabs.contains(_tab)) _tab = tabs.first;
    final accent = _visibleAccent(Theme.of(context).colorScheme.primary);
    return FocusScope(
      node: _scope,
      onKeyEvent: _handlePanelKey,
      child: _buildPanel(context, tabs, accent),
    );
  }

  Widget _buildPanel(BuildContext context, List<_Tab> tabs, Color accent) {
    final content = Material(
      type: MaterialType.transparency,
      child: _sub != _Sub.none
          ? _buildSubList(context, accent)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 16,
                  children: [
                    for (final tab in tabs)
                      _TabLabel(
                        label: switch (tab) {
                          _Tab.picture => appText(
                            context,
                            english: 'Picture',
                            arabic: 'الصورة',
                          ),
                          _Tab.speed => appText(
                            context,
                            english: 'Speed',
                            arabic: 'السرعة',
                          ),
                        },
                        selected: tab == _tab,
                        accent: accent,
                        autofocus: widget.onDismiss != null && tab == _tab,
                        onTap: () => setState(() => _tab = tab),
                      ),
                  ],
                ),
                Divider(color: Colors.white.withValues(alpha: 0.1), height: 18),
                ...switch (_tab) {
                  _Tab.picture => [
                    if (widget.showAnime4k) ...[
                      _RowLabel('Anime4K'),
                      _Chips<Anime4kMode>(
                        values: [
                          for (final mode in Anime4kMode.values)
                            if (mode != Anime4kMode.off) mode,
                          Anime4kMode.off,
                        ],
                        selected: widget.anime4kMode,
                        label: (mode) => mode == Anime4kMode.off
                            ? appText(context, english: 'Off', arabic: 'إيقاف')
                            : mode.label,
                        accent: accent,
                        exposeSelection: true,
                        onSelected: widget.onAnime4kMode,
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (widget.adaptiveLines case final level?) ...[
                      _RowLabel(adaptiveLineTitle(context)),
                      _Chips<AdaptiveLines>(
                        values: AdaptiveLines.values,
                        selected: level,
                        label: (option) => option.label(context),
                        accent: accent,
                        exposeSelection: true,
                        onSelected: (option) =>
                            widget.onAdaptiveLines?.call(option),
                      ),
                      const SizedBox(height: 12),
                    ],
                    // Size and quality are a row each — the name, the current
                    // value and › — opening a short list of their own.
                    if (widget.showResize)
                      _ValueRow(
                        label: appText(
                          context,
                          english: 'Size',
                          arabic: 'الحجم',
                        ),
                        value:
                            widget.resizeLabels[widget.resizeIndex.clamp(
                              0,
                              widget.resizeLabels.length - 1,
                            )],
                        focusNode: _sizeFocus,
                        onTap: () => _openSub(_Sub.size, _sizeFocus),
                      ),
                    if (widget.qualityLabel != null)
                      _ValueRow(
                        label: appText(
                          context,
                          english: 'Quality',
                          arabic: 'الجودة',
                        ),
                        value: widget.qualityLabel!.isNotEmpty
                            ? sourceQualityDisplayLabel(
                                context,
                                widget.qualityLabel!,
                              )
                            : appText(
                                context,
                                english: 'Unknown',
                                arabic: 'غير معروف',
                              ),
                        focusNode: _qualityFocus,
                        onTap: () => _openSub(_Sub.quality, _qualityFocus),
                      ),
                  ],
                  _Tab.speed => [_speedOptions(accent)],
                },
              ],
            ),
    );
    final paddedContent = Padding(
      padding: const EdgeInsets.all(14),
      child: content,
    );
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        width: widget.scrollInsidePanel ? 344 : 300,
        clipBehavior: widget.scrollInsidePanel ? Clip.antiAlias : Clip.none,
        decoration: BoxDecoration(
          color: const Color(0xEE141412),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: widget.scrollInsidePanel
            ? SingleChildScrollView(child: paddedContent)
            : paddedContent,
      ),
    );
  }
}

extension on _PlayerSettingsPanelState {
  Widget _speedOptions(Color accent) {
    final speed = widget.speed;
    final selected = speed.isFinite ? (speed * 100).round() / 100 : speed;
    return _Chips<double>(
      values: playerSettingsSpeedChoices(
        min: widget.minSpeed,
        max: widget.maxSpeed,
        selected: selected,
      ),
      selected: selected,
      label: playerSettingsSpeedLabel,
      exposeSelection: true,
      accent: accent,
      onSelected: (next) {
        if (next != selected) widget.onSpeed(next);
      },
    );
  }

  /// The list a row opens: a way back, then each option with the current
  /// one ticked. Choosing one applies it and returns to the rows.
  Widget _buildSubList(BuildContext context, Color accent) {
    final (title, choices) = switch (_sub) {
      _Sub.size => (
        appText(context, english: 'Size', arabic: 'الحجم'),
        <PlayerPanelChoice>[
          for (var i = 0; i < widget.resizeLabels.length; i++)
            PlayerPanelChoice(
              label: widget.resizeLabels[i],
              selected: i == widget.resizeIndex,
              onTap: () {
                if (i != widget.resizeIndex) widget.onResize(i);
              },
            ),
        ],
      ),
      _ => (
        widget.recoverSource
            ? appText(
                context,
                english: 'Server & quality',
                arabic: 'السيرفر والجودة',
              )
            : appText(context, english: 'Quality', arabic: 'الجودة'),
        null,
      ),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: appText(
            context,
            english: 'Back to player settings',
            arabic: 'رجوع إلى إعدادات المشغّل',
          ),
          textDirection: appUsesEnglish(context)
              ? TextDirection.ltr
              : TextDirection.rtl,
          button: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            focusNode: _subBackFocus,
            onTap: _back,
            child: ExcludeSemantics(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  textDirection: TextDirection.ltr,
                  children: [
                    const Icon(
                      Icons.chevron_left_rounded,
                      color: Colors.white70,
                      size: 20,
                      textDirection: TextDirection.ltr,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        title,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          color: AppTheme.darkWarmOnSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Divider(color: Colors.white.withValues(alpha: 0.1), height: 14),
        if (choices != null)
          _choiceItems(choices, accent)
        else
          FutureBuilder<_QualitySources>(
            future: _qualityFuture ??= _loadQuality(),
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: _qualityListMaxHeight),
                  child: ListView.builder(
                    primary: false,
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: SourcePickerSkeletonGroup.groupCount,
                    itemBuilder: (context, index) => SourcePickerSkeletonGroup(
                      index: index,
                      compact: true,
                      loadingLabel: index == 0
                          ? appText(
                              context,
                              english: 'Loading episode sources',
                              arabic: 'جارٍ تحميل مصادر الحلقة',
                            )
                          : null,
                    ),
                  ),
                );
              }
              final loaded = snapshot.data;
              if (snapshot.hasError ||
                  (widget.recoverSource &&
                      (loaded == null || loaded.isEmpty))) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        snapshot.hasError
                            ? appText(
                                context,
                                english: 'Could not load episode sources',
                                arabic: 'تعذّر تحميل مصادر الحلقة',
                              )
                            : appText(
                                context,
                                english: 'No playback sources found',
                                arabic: 'لم يتم العثور على مصادر تشغيل',
                              ),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      focusNode: _retryFocus,
                      onPressed: _retryQuality,
                      style: TextButton.styleFrom(
                        foregroundColor: accent,
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(
                        appText(
                          context,
                          english: 'Retry',
                          arabic: 'إعادة المحاولة',
                        ),
                      ),
                    ),
                  ],
                );
              }
              if (loaded == null || loaded.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      appText(
                        context,
                        english: 'No other sources for this episode',
                        arabic: 'لا توجد مصادر أخرى لهذه الحلقة',
                      ),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ),
                );
              }
              return _sourceChoices(loaded, accent);
            },
          ),
      ],
    );
  }

  Widget _sourceChoices(_QualitySources sources, Color accent) {
    final languages = sources.languages;
    if (languages.isEmpty) {
      return _choiceItems(sources.ungrouped, accent, retainQualityRows: true);
    }

    final active = sources.current(widget.qualitySelection);
    final language = languages.contains(_sourceLanguage)
        ? _sourceLanguage!
        : active?.language ?? sources.defaultLanguage!;
    final group = sources.groups[language]!;
    final modes = group.modes;
    final preferredMode =
        _sourceAudioType ??
        (active?.language == language ? active?.audioType : null);
    final mode = modes.contains(preferredMode)
        ? preferredMode
        : group.defaultMode;
    final visible = group.choicesByMode[mode]!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (languages.length > 1 ||
            languages.first != StreamSourceLanguage.unknown)
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final option in languages)
                  ChoiceChip(
                    key: ValueKey('player-source-language-${option.name}'),
                    label: Text(option.labelFor(context)),
                    selected: option == language,
                    onSelected: (selected) {
                      if (selected) _selectSourceLanguage(option);
                    },
                  ),
              ],
            ),
          ),
        if (modes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 4,
                runSpacing: 3,
                children: [
                  for (final option in modes)
                    ChoiceChip(
                      key: ValueKey('player-source-mode-${option.name}'),
                      label: Text(option.labelFor(context)),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      visualDensity: VisualDensity.standard,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 1),
                      selected: option == mode,
                      onSelected: (selected) {
                        if (selected) _selectSourceAudioType(language, option);
                      },
                    ),
                ],
              ),
            ),
          ),
        _choiceItems(
          visible,
          accent,
          retainQualityRows: true,
          selection: active,
        ),
      ],
    );
  }

  // The pending list and completed rows share the same height budget, so
  // a phone on its side can still scroll without growing the floating panel.
  double get _qualityListMaxHeight =>
      (MediaQuery.sizeOf(context).height * 0.4).clamp(120.0, 260.0).toDouble();

  Widget _choiceItems(
    List<PlayerPanelChoice> list,
    Color accent, {
    bool retainQualityRows = false,
    PlayerPanelChoice? selection,
  }) {
    final maxHeight = _qualityListMaxHeight;
    final english = appUsesEnglish(context);
    // Only the grouped, app-owned completed snapshot is reused. Keep one
    // current list with the same focusable rows and callbacks.
    final previous = retainQualityRows ? _qualityRows : null;
    if (previous != null &&
        previous.selection == selection &&
        identical(previous.choices, list) &&
        previous.accent == accent &&
        previous.maxHeight == maxHeight &&
        previous.english == english) {
      return previous.body;
    }

    bool isSelected(PlayerPanelChoice item) =>
        item.selectionKey == null ? item.selected : identical(selection, item);

    // Distinguish mirrors that would otherwise have identical names in a
    // resolution group. Do this only when rebuilding a visible inventory.
    List<int>? ordinals;
    if (retainQualityRows && list.length > 1) {
      final seen = <(String?, String), ({int first, int count})>{};
      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        if (item.label.isEmpty) continue;
        final key = (item.sectionLabel, item.label);
        final prior = seen[key];
        if (prior == null) {
          seen[key] = (first: i, count: 1);
          continue;
        }
        ordinals ??= List<int>.filled(list.length, 0);
        ordinals[prior.first] = 1;
        ordinals[i] = prior.count + 1;
        seen[key] = (first: prior.first, count: prior.count + 1);
      }
    }

    late final unnamed = appText(context, english: 'Source', arabic: 'المصدر');
    String name(int index) =>
        list[index].label.isEmpty ? '$unnamed ${index + 1}' : list[index].label;

    String? spokenName(int index) {
      final item = list[index];
      if (!retainQualityRows) return null;
      final number = ordinals?[index] ?? 0;
      return [
        name(index),
        if (number > 0) '$number',
        if (item.sectionLabel case final section?)
          sourceQualityDisplayLabel(context, section),
        if (item.language != null &&
            item.language != StreamSourceLanguage.unknown)
          item.language!.labelFor(context),
        ?item.audioType?.labelFor(context),
      ].join(', ');
    }

    Widget choiceLabel(int index, BuildContext layoutContext) {
      final label = name(index);
      final selected = isSelected(list[index]);
      return Semantics(
        label: spokenName(index),
        excludeSemantics: retainQualityRows,
        child: Text(
          label,
          textDirection: Bidi.startsWithRtl(label)
              ? TextDirection.rtl
              : TextDirection.ltr,
          textAlign: Directionality.of(layoutContext) == TextDirection.rtl
              ? TextAlign.right
              : TextAlign.left,
          // An unbreakable server name can be wider than its own slot at
          // large text sizes. Keep it away from Play and the trailing marker;
          // the row still exposes the full name through its semantics.
          overflow: list[index].sectionLabel != null
              ? TextOverflow.ellipsis
              : null,
          style: TextStyle(
            color: selected ? accent : AppTheme.darkWarmOnSurface,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      );
    }

    final listBody = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        key: ObjectKey(list),
        primary: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < list.length; index++) ...[
              if (list[index].sectionLabel != null &&
                  (index == 0 ||
                      list[index - 1].sectionLabel != list[index].sectionLabel))
                Padding(
                  padding: EdgeInsets.only(top: index == 0 ? 2 : 12, bottom: 4),
                  child: Semantics(
                    header: true,
                    child: Text(
                      sourceQualityDisplayLabel(
                        context,
                        list[index].sectionLabel!,
                      ),
                      style: const TextStyle(
                        color: AppTheme.darkWarmOnSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              Semantics(
                button: true,
                selected: isSelected(list[index]),
                inMutuallyExclusiveGroup: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    if (!mounted ||
                        _sub !=
                            (retainQualityRows ? _Sub.quality : _Sub.size) ||
                        (retainQualityRows &&
                            !identical(_qualityRows?.choices, list))) {
                      return;
                    }
                    _back();
                    list[index].onTap();
                  },
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        if (list[index].sectionLabel != null) ...[
                          Icon(
                            Icons.play_circle_outline_rounded,
                            color: isSelected(list[index])
                                ? accent
                                : Colors.white70,
                            size: 24,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: list[index].sectionLabel == null
                              ? choiceLabel(index, context)
                              : Builder(
                                  // Read the row direction inside the panel,
                                  // not the surrounding LTR player chrome.
                                  builder: (rowContext) =>
                                      choiceLabel(index, rowContext),
                                ),
                        ),
                        if (ordinals?[index] case final int number
                            when number > 0)
                          ExcludeSemantics(
                            child: Container(
                              margin: const EdgeInsetsDirectional.only(
                                start: 6,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white12,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '$number',
                                style: const TextStyle(
                                  color: AppTheme.darkWarmOnSurface,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        if (isSelected(list[index]))
                          Padding(
                            padding: const EdgeInsetsDirectional.only(start: 6),
                            child: Icon(
                              list[index].sectionLabel == null
                                  ? Icons.check_rounded
                                  : Icons.radio_button_checked_rounded,
                              color: accent,
                              size: 18,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    // The scroll advances the focused row into view; use stable row order
    // rather than sorting stationary and already-scrolled rectangles together.
    final body = FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: listBody,
    );
    if (retainQualityRows) {
      _qualityRows = (
        choices: list,
        accent: accent,
        maxHeight: maxHeight,
        english: english,
        selection: selection,
        body: body,
      );
    }
    return body;
  }
}

/// A setting's name, its current value and ›, opening its list.
class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.label,
    required this.value,
    required this.focusNode,
    required this.onTap,
  });

  final String label;
  final String value;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final wrap =
        MediaQuery.sizeOf(context).shortestSide < 600 ||
        MediaQuery.textScalerOf(context).scale(13) >= 17;
    final title = Text(
      label,
      style: const TextStyle(
        color: AppTheme.darkWarmOnSurface,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
    final summary = Text(
      value,
      textDirection: Bidi.detectRtlDirectionality(value)
          ? TextDirection.rtl
          : TextDirection.ltr,
      textAlign: Directionality.of(context) == TextDirection.rtl
          ? TextAlign.left
          : TextAlign.right,
      maxLines: wrap ? 3 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: Colors.white.withValues(alpha: 0.8),
        fontSize: 13,
      ),
    );

    return Semantics(
      button: true,
      label: label,
      value: value,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        focusNode: focusNode,
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                if (wrap)
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [title, summary],
                    ),
                  )
                else ...[
                  title,
                  const SizedBox(width: 8),
                  Expanded(child: summary),
                ],
                const SizedBox(width: 2),
                Icon(
                  Directionality.of(context) == TextDirection.rtl
                      ? Icons.chevron_left_rounded
                      : Icons.chevron_right_rounded,
                  // Direction was resolved above; do not mirror the icon again.
                  textDirection: TextDirection.ltr,
                  color: Colors.white.withValues(alpha: 0.65),
                  size: 18,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabLabel extends StatelessWidget {
  const _TabLabel({
    required this.label,
    required this.selected,
    required this.accent,
    required this.autofocus,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        autofocus: autofocus,
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          padding: const EdgeInsets.only(bottom: 4),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? accent : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              label,
              style: TextStyle(
                color: selected ? accent : Colors.white70,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RowLabel extends StatelessWidget {
  const _RowLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: AppTheme.darkWarmOnSurface,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Chips<T> extends StatelessWidget {
  const _Chips({
    required this.values,
    required this.selected,
    required this.label,
    required this.accent,
    required this.onSelected,
    this.exposeSelection = false,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) label;
  final Color accent;
  final ValueChanged<T> onSelected;
  final bool exposeSelection;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final value in values) _chip(context, value)],
    );
  }

  Widget _chip(BuildContext context, T value) {
    final active = value == selected;
    final labelFont = Theme.of(context).textTheme.labelLarge;
    final chip = InkWell(
      onTap: () => onSelected(value),
      borderRadius: BorderRadius.circular(99),
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 150),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? accent : Colors.white.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label(value),
            style: TextStyle(
              color: active ? Colors.black : Colors.white,
              fontFamily: labelFont?.fontFamily,
              fontFamilyFallback: labelFont?.fontFamilyFallback,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
    if (!exposeSelection) return chip;
    return Semantics(
      key: ValueKey(value),
      container: true,
      button: true,
      inMutuallyExclusiveGroup: true,
      selected: active,
      child: chip,
    );
  }
}

/// A key's name in a small outlined box, drawn under a desktop player
/// button so its shortcut can be learned by looking.
class PlayerKeyHint extends StatelessWidget {
  const PlayerKeyHint(this.keyName, {super.key});

  final String keyName;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    // Readex Pro omits the arrow glyphs, and desktop fallback fonts vary.
    // These are physical keys, not locale-relative navigation directions.
    final arrow = switch (keyName) {
      '←' => Icons.arrow_back_rounded,
      '→' => Icons.arrow_forward_rounded,
      _ => null,
    };
    final color = Colors.white.withValues(alpha: 0.75);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
      ),
      child: arrow == null
          ? Text(
              keyName,
              style: TextStyle(
                color: color,
                fontSize: 9,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            )
          : Semantics(
              container: true,
              child: Icon(
                arrow,
                color: color,
                size: scale.scale(12),
                textDirection: TextDirection.ltr,
                semanticLabel: keyName == '←'
                    ? appText(
                        context,
                        english: 'Left arrow',
                        arabic: 'السهم الأيسر',
                      )
                    : appText(
                        context,
                        english: 'Right arrow',
                        arabic: 'السهم الأيمن',
                      ),
              ),
            ),
    );
  }
}
