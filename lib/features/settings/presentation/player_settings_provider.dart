import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/storage/settings_repository.dart';
import '../../player/data/anime4k.dart';
import '../../player/data/adaptive_line_source.dart';
import '../../player/data/upscaling_preferences.dart';

part 'player_settings_provider.g.dart';

const String _anime4kManagedFolderName = 'anime4k_shaders';

bool _isManagedAnime4kShaderDirectory(String value) {
  final normalized = p.normalize(value.trim());
  if (p.basename(normalized) != _anime4kManagedFolderName) return false;

  final support = p.dirname(normalized);
  if (p.basename(support) != 'Application Support') return false;

  return p.basename(p.dirname(support)) == 'Library';
}

Future<String> _currentAnime4kShaderDirectory(String stored) async {
  final trimmed = stored.trim();
  if (trimmed.isEmpty || !_isManagedAnime4kShaderDirectory(trimmed)) {
    return trimmed;
  }

  final support = await getApplicationSupportDirectory();
  return p.join(support.path, _anime4kManagedFolderName);
}

enum PlayerGesture { brightness, volume, none }

/// What playback does when the next episode is filler.
///
/// The catalog marks filler episodes, and until now the player walked into
/// one without a word. A viewer following the story wants to be told, and
/// some want it stepped over entirely.
enum FillerBehaviour {
  /// Treat a filler episode like any other.
  off,

  /// Say so on the next-episode card, with a button to jump past it.
  note,

  /// Continue at the next episode that is not filler.
  skip;

  static FillerBehaviour fromName(String? raw) => switch (raw) {
    'note' => FillerBehaviour.note,
    'skip' => FillerBehaviour.skip,
    _ => FillerBehaviour.off,
  };
}

class PlayerSettings {
  final int seekDuration;
  final String defaultResizeMode;
  final double subtitleSize;
  final int subtitleColor;
  final int subtitleBackgroundColor;
  final double subtitleBackgroundOpacity;
  final bool hardwareDecoding;
  final String?
  preferredPlayer; // null = internal, 'vlc' / 'mpv' etc. = external
  final int readaheadSeconds;
  final double subtitlePosition;

  // New subtitle appearance properties
  final double? subFixedTextSize;
  final int? subTypeface;
  final String? subTypefaceFilePath;
  final int subEdgeType;
  final double? subEdgeSize;
  final double? subBackgroundRadius;
  final int subElevation;
  final bool subRemoveBloat;
  final bool subRemoveCaptions;
  final bool subUpperCase;
  final bool subBold;
  final bool subItalic;
  final int subForegroundColor;
  final int subBackgroundColor;
  final int subEdgeColor;
  final double subBackgroundOpacity;
  final int? subAlignment;

  /// When true, the progress-bar time header shows the remaining time
  /// (e.g. "-1:23:45 / 2:00:00") instead of the elapsed time. Sticky
  /// across sessions because users who prefer one view almost always
  /// want it always.
  final bool showRemainingTime;

  /// Default playback speed restored on every new playback session.
  /// 1.0 = normal. Stored as a double to support fractional values
  /// (1.25, 1.5, 1.75, 2.0). Capped at the engine's supported range
  /// at playback time (`maxPlaybackSpeed`).
  final double defaultPlaybackSpeed;

  /// Toggles for the remaining optional player control-bar buttons.
  /// All default to visible.
  final bool showPip;
  final bool showResize;
  final bool showRotate;
  final bool showPlaybackSpeed;
  final bool showEpisodes;

  /// The rest of the player's buttons, hidden and shown the same way.
  final bool showLock;
  final bool showEpisodeNav;
  final bool showSeekButtons;
  final bool showAnime4kButton;
  final bool showFullscreen;

  /// The keyboard key drawn under each desktop player button.
  final bool showKeyHints;

  /// Master switch for crowd-sourced intro/credits skip segments (AniSkip
  /// and friends). When off, no lookup runs and no skip button appears.
  final bool skipSegmentsEnabled;

  /// Skip openings and recaps automatically instead of showing a button.
  /// Only meaningful while [skipSegmentsEnabled] is on.
  final bool autoSkipIntro;

  /// Skip the credits automatically. Kept separate from [autoSkipIntro]
  /// because the credits run to the end of the file, so skipping them
  /// effectively ends the episode and raises the next-episode prompt —
  /// wanted while bingeing, jarring otherwise.
  final bool autoSkipCredits;

  /// What to do when the next episode is marked filler.
  final FillerBehaviour fillerBehaviour;

  /// Ask the provider for the next episode's sources while this one plays.
  ///
  /// Costs one request per episode and saves the wait that lands the moment
  /// a viewer has decided to keep watching.
  final bool prefetchNextEpisode;

  /// Whether the feature is set up and wanted at all.
  ///
  /// Separate from [anime4kMode] on purpose. The mode says which pipeline
  /// runs; this says whether the viewer has turned the feature on. Choosing
  /// "off" from the player's mode list should stop the shaders without
  /// retiring the button that chose them — conflating the two hid the only
  /// control that could bring them back.
  bool get anime4kEnabled => upscalingEngine == UpscalingEngine.anime4k;

  final UpscalingEngine upscalingEngine;
  final UpscalingEngine? _lastUpscalingEngine;

  /// The engine whose controls remain available while processing is off.
  /// Playback must use [upscalingEngine], never this preference.
  UpscalingEngine? get lastUpscalingEngine =>
      upscalingEngine != UpscalingEngine.off
      ? upscalingEngine
      : _lastUpscalingEngine == UpscalingEngine.off
      ? null
      : _lastUpscalingEngine;
  final CunnyPreset cunnyNvlPreset;

  /// Which Anime4K pipeline to run while it is enabled.
  final Anime4kMode anime4kMode;

  /// The size of network the Anime4K shaders use. Each step up roughly
  /// doubles the GPU time.
  final Anime4kQuality anime4kQuality;
  final AdaptiveLines adaptiveLines;

  /// Where the viewer's Anime4K `.glsl` files live. Empty until they choose a
  /// folder, which is what keeps the mode from doing anything.
  final String anime4kShaderDirectory;

  const PlayerSettings({
    this.fillerBehaviour = FillerBehaviour.note,
    this.prefetchNextEpisode = true,
    bool anime4kEnabled = false,
    UpscalingEngine? upscalingEngine,
    UpscalingEngine? lastUpscalingEngine,
    this.cunnyNvlPreset = CunnyPreset.hybridDefault,
    this.anime4kMode = Anime4kMode.off,
    this.anime4kQuality = Anime4kQuality.m,
    this.adaptiveLines = AdaptiveLines.off,
    this.anime4kShaderDirectory = '',
    this.seekDuration = 10,
    this.defaultResizeMode = 'Fit',
    this.subtitleSize = 22.0,
    this.subtitleColor = 0xFFFFFFFF, // White
    this.subtitleBackgroundColor = 0x00000000, // Transparent
    this.subtitleBackgroundOpacity = 0.5, // Default opacity (50%)
    this.hardwareDecoding = true,
    this.preferredPlayer,
    this.readaheadSeconds = 180,
    this.subtitlePosition = 100.0,
    this.subFixedTextSize,
    this.subTypeface,
    this.subTypefaceFilePath,
    this.subEdgeType = 1,
    this.subEdgeSize,
    this.subBackgroundRadius,
    this.subElevation = 20,
    this.subRemoveBloat = true,
    this.subRemoveCaptions = false,
    this.subUpperCase = false,
    this.subBold = false,
    this.subItalic = false,
    this.subForegroundColor = 0xFFFFFFFF,
    this.subBackgroundColor = 0x00000000,
    this.subEdgeColor = 0xFF000000,
    this.subBackgroundOpacity = 0.5,
    this.subAlignment,
    this.showRemainingTime = false,
    this.defaultPlaybackSpeed = 1.0,
    this.showPip = true,
    this.showResize = true,
    this.showRotate = true,
    this.showPlaybackSpeed = true,
    this.showEpisodes = true,
    this.showLock = true,
    this.showEpisodeNav = true,
    this.showSeekButtons = true,
    this.showAnime4kButton = true,
    this.showFullscreen = true,
    this.showKeyHints = true,
    this.skipSegmentsEnabled = true,
    this.autoSkipIntro = false,
    this.autoSkipCredits = false,
  }) : _lastUpscalingEngine = lastUpscalingEngine,
       upscalingEngine =
           upscalingEngine ??
           (anime4kEnabled ? UpscalingEngine.anime4k : UpscalingEngine.off);

  PlayerSettings copyWith({
    int? seekDuration,
    String? defaultResizeMode,
    double? subtitleSize,
    int? subtitleColor,
    int? subtitleBackgroundColor,
    double? subtitleBackgroundOpacity,
    bool? hardwareDecoding,
    String? preferredPlayer,
    bool clearPreferredPlayer = false,
    int? readaheadSeconds,
    double? subtitlePosition,
    double? Function()? subFixedTextSize,
    int? Function()? subTypeface,
    String? Function()? subTypefaceFilePath,
    int? subEdgeType,
    double? Function()? subEdgeSize,
    double? Function()? subBackgroundRadius,
    int? subElevation,
    bool? subRemoveBloat,
    bool? subRemoveCaptions,
    bool? subUpperCase,
    bool? subBold,
    bool? subItalic,
    int? subForegroundColor,
    int? subBackgroundColor,
    int? subEdgeColor,
    double? subBackgroundOpacity,
    int? Function()? subAlignment,
    bool? showRemainingTime,
    double? defaultPlaybackSpeed,
    bool? showPip,
    bool? showResize,
    bool? showRotate,
    bool? showPlaybackSpeed,
    bool? showEpisodes,
    bool? showLock,
    bool? showEpisodeNav,
    bool? showSeekButtons,
    bool? showAnime4kButton,
    bool? showFullscreen,
    bool? showKeyHints,
    bool? skipSegmentsEnabled,
    FillerBehaviour? fillerBehaviour,
    bool? prefetchNextEpisode,
    bool? anime4kEnabled,
    UpscalingEngine? upscalingEngine,
    CunnyPreset? cunnyNvlPreset,
    Anime4kMode? anime4kMode,
    Anime4kQuality? anime4kQuality,
    AdaptiveLines? adaptiveLines,
    String? anime4kShaderDirectory,
    bool? autoSkipIntro,
    bool? autoSkipCredits,
  }) {
    return PlayerSettings(
      seekDuration: seekDuration ?? this.seekDuration,
      defaultResizeMode: defaultResizeMode ?? this.defaultResizeMode,
      subtitleSize: subtitleSize ?? this.subtitleSize,
      subtitleColor: subtitleColor ?? this.subtitleColor,
      subtitleBackgroundColor:
          subtitleBackgroundColor ?? this.subtitleBackgroundColor,
      subtitleBackgroundOpacity:
          subtitleBackgroundOpacity ?? this.subtitleBackgroundOpacity,
      hardwareDecoding: hardwareDecoding ?? this.hardwareDecoding,
      preferredPlayer: clearPreferredPlayer
          ? null
          : (preferredPlayer ?? this.preferredPlayer),
      readaheadSeconds: readaheadSeconds ?? this.readaheadSeconds,
      subtitlePosition: subtitlePosition ?? this.subtitlePosition,
      subFixedTextSize: subFixedTextSize != null
          ? subFixedTextSize()
          : this.subFixedTextSize,
      subTypeface: subTypeface != null ? subTypeface() : this.subTypeface,
      subTypefaceFilePath: subTypefaceFilePath != null
          ? subTypefaceFilePath()
          : this.subTypefaceFilePath,
      subEdgeType: subEdgeType ?? this.subEdgeType,
      subEdgeSize: subEdgeSize != null ? subEdgeSize() : this.subEdgeSize,
      subBackgroundRadius: subBackgroundRadius != null
          ? subBackgroundRadius()
          : this.subBackgroundRadius,
      subElevation: subElevation ?? this.subElevation,
      subRemoveBloat: subRemoveBloat ?? this.subRemoveBloat,
      subRemoveCaptions: subRemoveCaptions ?? this.subRemoveCaptions,
      subUpperCase: subUpperCase ?? this.subUpperCase,
      subBold: subBold ?? this.subBold,
      subItalic: subItalic ?? this.subItalic,
      subForegroundColor: subForegroundColor ?? this.subForegroundColor,
      subBackgroundColor: subBackgroundColor ?? this.subBackgroundColor,
      subEdgeColor: subEdgeColor ?? this.subEdgeColor,
      subBackgroundOpacity: subBackgroundOpacity ?? this.subBackgroundOpacity,
      subAlignment: subAlignment != null ? subAlignment() : this.subAlignment,
      showRemainingTime: showRemainingTime ?? this.showRemainingTime,
      defaultPlaybackSpeed: defaultPlaybackSpeed ?? this.defaultPlaybackSpeed,
      showPip: showPip ?? this.showPip,
      showResize: showResize ?? this.showResize,
      showRotate: showRotate ?? this.showRotate,
      showPlaybackSpeed: showPlaybackSpeed ?? this.showPlaybackSpeed,
      showEpisodes: showEpisodes ?? this.showEpisodes,
      showLock: showLock ?? this.showLock,
      showEpisodeNav: showEpisodeNav ?? this.showEpisodeNav,
      showSeekButtons: showSeekButtons ?? this.showSeekButtons,
      showAnime4kButton: showAnime4kButton ?? this.showAnime4kButton,
      showFullscreen: showFullscreen ?? this.showFullscreen,
      showKeyHints: showKeyHints ?? this.showKeyHints,
      skipSegmentsEnabled: skipSegmentsEnabled ?? this.skipSegmentsEnabled,
      fillerBehaviour: fillerBehaviour ?? this.fillerBehaviour,
      prefetchNextEpisode: prefetchNextEpisode ?? this.prefetchNextEpisode,
      upscalingEngine:
          upscalingEngine ??
          (anime4kEnabled == null
              ? this.upscalingEngine
              : anime4kEnabled
              ? UpscalingEngine.anime4k
              : UpscalingEngine.off),
      lastUpscalingEngine: lastUpscalingEngine,
      cunnyNvlPreset: cunnyNvlPreset ?? this.cunnyNvlPreset,
      anime4kMode: anime4kMode ?? this.anime4kMode,
      anime4kQuality: anime4kQuality ?? this.anime4kQuality,
      adaptiveLines: adaptiveLines ?? this.adaptiveLines,
      anime4kShaderDirectory:
          anime4kShaderDirectory ?? this.anime4kShaderDirectory,
      autoSkipIntro: autoSkipIntro ?? this.autoSkipIntro,
      autoSkipCredits: autoSkipCredits ?? this.autoSkipCredits,
    );
  }
}

@Riverpod(keepAlive: true)
class PlayerSettingsNotifier extends _$PlayerSettingsNotifier {
  static const _lastUpscalingEngineKey = 'player_last_upscaling_engine';

  SettingsRepository get _repository => ref.read(settingsRepositoryProvider);

  @override
  Future<PlayerSettings> build() async {
    final storage = _repository;
    final dur =
        storage.getPlayerSetting<int>(
          'player_seek_duration',
          defaultValue: 10,
        ) ??
        10;
    final resize =
        storage.getPlayerSetting<String>(
          'player_default_resize',
          defaultValue: 'Fit',
        ) ??
        'Fit';
    final subSize =
        (storage.getPlayerSetting('player_sub_size') as num?)?.toDouble() ??
        22.0;
    final subColor =
        storage.getPlayerSetting<int>(
          'player_sub_color',
          defaultValue: 0xFFFFFFFF,
        ) ??
        0xFFFFFFFF;
    final subBg =
        (storage.getPlayerSetting('player_sub_bg') as num?)?.toInt() ??
        0x00000000;
    final subBgOpacity =
        (storage.getPlayerSetting('player_sub_bg_opacity') as num?)
            ?.toDouble() ??
        0.5;
    final prefPlayer = storage.getPlayerSetting<String>('player_preferred');
    final hwDec =
        storage.getPlayerSetting<bool>('player_hw_dec', defaultValue: true) ??
        true;
    final rSecons =
        storage.getPlayerSetting<int>('player_readahead', defaultValue: 180) ??
        180;
    final subPos =
        (storage.getPlayerSetting('player_sub_pos') as num?)?.toDouble() ??
        100.0;
    final showRemaining =
        storage.getPlayerSetting<bool>(
          'player_show_remaining',
          defaultValue: false,
        ) ??
        false;
    final defaultSpeed =
        (storage.getPlayerSetting('player_default_speed') as num?)
            ?.toDouble() ??
        1.0;
    final subFixedTextSize = (storage.getPlayerSetting(
      'player_sub_fixed_text_size',
    ) as num?)?.toDouble();
    final subTypeface = storage.getPlayerSetting<int>('player_sub_typeface');
    final subTypefaceFilePath = storage.getPlayerSetting<String>(
      'player_sub_typeface_file_path',
    );
    final subEdgeType =
        storage.getPlayerSetting<int>(
          'player_sub_edge_type',
          defaultValue: 1,
        ) ??
        1;
    final subEdgeSize =
        (storage.getPlayerSetting('player_sub_edge_size') as num?)?.toDouble();
    final subBackgroundRadius =
        (storage.getPlayerSetting('player_sub_bg_radius') as num?)?.toDouble();
    final subElevation =
        storage.getPlayerSetting<int>(
          'player_sub_elevation',
          defaultValue: 20,
        ) ??
        20;
    final subRemoveBloat =
        storage.getPlayerSetting<bool>(
          'player_sub_remove_bloat',
          defaultValue: true,
        ) ??
        true;
    final subRemoveCaptions =
        storage.getPlayerSetting<bool>(
          'player_sub_remove_captions',
          defaultValue: false,
        ) ??
        false;
    final subUpperCase =
        storage.getPlayerSetting<bool>(
          'player_sub_uppercase',
          defaultValue: false,
        ) ??
        false;
    final subBold =
        storage.getPlayerSetting<bool>(
          'player_sub_bold',
          defaultValue: false,
        ) ??
        false;
    final subItalic =
        storage.getPlayerSetting<bool>(
          'player_sub_italic',
          defaultValue: false,
        ) ??
        false;
    final subForegroundColor =
        storage.getPlayerSetting<int>(
          'player_sub_foreground_color',
          defaultValue: 0xFFFFFFFF,
        ) ??
        0xFFFFFFFF;
    final subBackgroundColor =
        storage.getPlayerSetting<int>(
          'player_sub_background_color',
          defaultValue: 0x00000000,
        ) ??
        0x00000000;
    final subEdgeColor =
        storage.getPlayerSetting<int>(
          'player_sub_edge_color',
          defaultValue: 0xFF000000,
        ) ??
        0xFF000000;
    final subBackgroundOpacity =
        (storage.getPlayerSetting(
          'player_sub_background_opacity',
          defaultValue: 0.5,
        ) as num?)?.toDouble() ??
        0.5;
    final subAlignment = storage.getPlayerSetting<int>('player_sub_alignment');

    final showPip =
        storage.getPlayerSetting<bool>('player_show_pip', defaultValue: true) ??
        true;
    final showResize =
        storage.getPlayerSetting<bool>(
          'player_show_resize',
          defaultValue: true,
        ) ??
        true;
    final showLock =
        storage.getPlayerSetting<bool>(
          'player_show_lock',
          defaultValue: true,
        ) ??
        true;
    final showEpisodeNav =
        storage.getPlayerSetting<bool>(
          'player_show_episode_nav',
          defaultValue: true,
        ) ??
        true;
    final showSeekButtons =
        storage.getPlayerSetting<bool>(
          'player_show_seek_buttons',
          defaultValue: true,
        ) ??
        true;
    final showAnime4kButton =
        storage.getPlayerSetting<bool>(
          'player_show_anime4k_button',
          defaultValue: true,
        ) ??
        true;
    final showKeyHints =
        storage.getPlayerSetting<bool>(
          'player_show_key_hints',
          defaultValue: true,
        ) ??
        true;
    final showFullscreen =
        storage.getPlayerSetting<bool>(
          'player_show_fullscreen',
          defaultValue: true,
        ) ??
        true;
    final showRotate =
        storage.getPlayerSetting<bool>(
          'player_show_rotate',
          defaultValue: true,
        ) ??
        true;
    final showPlaybackSpeed =
        storage.getPlayerSetting<bool>(
          'player_show_playback_speed',
          defaultValue: true,
        ) ??
        true;
    final showEpisodes =
        storage.getPlayerSetting<bool>(
          'player_show_episodes',
          defaultValue: true,
        ) ??
        true;
    final skipSegmentsEnabled =
        storage.getPlayerSetting<bool>(
          'player_skip_segments',
          defaultValue: true,
        ) ??
        true;
    // Migration: the single auto-skip switch became two. Its old value
    // carries over to openings, never to credits — auto-skipping those is
    // what made episodes jump to the end.
    final legacyAutoSkip =
        storage.getPlayerSetting<bool>(
          'player_auto_skip_segments',
          defaultValue: false,
        ) ??
        false;
    final autoSkipIntro =
        storage.getPlayerSetting<bool>(
          'player_auto_skip_intro',
          defaultValue: legacyAutoSkip,
        ) ??
        legacyAutoSkip;
    final prefetchNextEpisode =
        storage.getPlayerSetting<bool>(
          'player_prefetch_next_episode',
          defaultValue: true,
        ) ??
        true;
    final fillerBehaviour = FillerBehaviour.fromName(
      storage.getPlayerSetting<String>(
        'player_filler_behaviour',
        defaultValue: FillerBehaviour.note.name,
      ),
    );
    final anime4kMode = Anime4kModeName.fromName(
      storage.getPlayerSetting<String>(
        'player_anime4k_mode',
        defaultValue: Anime4kMode.off.name,
      ),
    );
    final storedEngine = storage.getPlayerSetting<Object>(
      UpscalingEngine.storageKey,
    );
    final anime4kEnabled = anime4kEnabledFrom(
      stored: storage.getPlayerSetting<bool>('player_anime4k_enabled'),
      mode: anime4kMode,
    );
    final anime4kQuality = Anime4kQualitySuffix.fromName(
      storage.getPlayerSetting<String>(
        'player_anime4k_quality',
        defaultValue: Anime4kQuality.m.name,
      ),
    );
    final storedAnime4kShaderDirectory =
        storage.getPlayerSetting<String>(
          'player_anime4k_shader_dir',
          defaultValue: '',
        ) ??
        '';
    final anime4kShaderDirectory = await _currentAnime4kShaderDirectory(
      storedAnime4kShaderDirectory,
    );
    if (anime4kShaderDirectory != storedAnime4kShaderDirectory) {
      await storage.setPlayerSetting(
        'player_anime4k_shader_dir',
        anime4kShaderDirectory,
      );
    }
    final autoSkipCredits =
        storage.getPlayerSetting<bool>(
          'player_auto_skip_credits',
          defaultValue: false,
        ) ??
        false;

    return PlayerSettings(
      seekDuration: dur,
      defaultResizeMode: resize,
      subtitleSize: subSize,
      subtitleColor: subColor,
      subtitleBackgroundColor: subBg,
      subtitleBackgroundOpacity: subBgOpacity,
      hardwareDecoding: hwDec,
      preferredPlayer: prefPlayer,
      readaheadSeconds: rSecons,
      subtitlePosition: subPos,
      subFixedTextSize: subFixedTextSize,
      subTypeface: subTypeface,
      subTypefaceFilePath: subTypefaceFilePath,
      subEdgeType: subEdgeType,
      subEdgeSize: subEdgeSize,
      subBackgroundRadius: subBackgroundRadius,
      subElevation: subElevation,
      subRemoveBloat: subRemoveBloat,
      subRemoveCaptions: subRemoveCaptions,
      subUpperCase: subUpperCase,
      subBold: subBold,
      subItalic: subItalic,
      subForegroundColor: subForegroundColor,
      subBackgroundColor: subBackgroundColor,
      subEdgeColor: subEdgeColor,
      subBackgroundOpacity: subBackgroundOpacity,
      subAlignment: subAlignment,
      showRemainingTime: showRemaining,
      defaultPlaybackSpeed: defaultSpeed,
      showPip: showPip,
      showResize: showResize,
      showRotate: showRotate,
      showPlaybackSpeed: showPlaybackSpeed,
      showEpisodes: showEpisodes,
      showLock: showLock,
      showEpisodeNav: showEpisodeNav,
      showSeekButtons: showSeekButtons,
      showAnime4kButton: showAnime4kButton,
      showFullscreen: showFullscreen,
      showKeyHints: showKeyHints,
      skipSegmentsEnabled: skipSegmentsEnabled,
      autoSkipIntro: autoSkipIntro,
      fillerBehaviour: fillerBehaviour,
      prefetchNextEpisode: prefetchNextEpisode,
      autoSkipCredits: autoSkipCredits,
      upscalingEngine: UpscalingEngine.fromStored(
        storedEngine,
        legacyAnime4kEnabled: anime4kEnabled,
      ),
      lastUpscalingEngine: storedEngine == UpscalingEngine.off.name
          ? UpscalingEngine.fromStored(
              storage.getPlayerSetting<Object>(_lastUpscalingEngineKey),
              legacyAnime4kEnabled: false,
            )
          : null,
      cunnyNvlPreset: CunnyPreset.hybridFromStored(
        engine: storedEngine,
        nvl: storage.getPlayerSetting<Object>(CunnyPreset.nvlStorageKey),
        soft: storedEngine == 'cunny'
            ? storage.getPlayerSetting<Object>(CunnyPreset.storageKey)
            : null,
      ),
      anime4kMode: anime4kMode,
      anime4kQuality: anime4kQuality,
      adaptiveLines: AdaptiveLines.parse(storage.getPlayerSetting<Object>(AdaptiveLines.storageKey)),
      anime4kShaderDirectory: anime4kShaderDirectory,
    );
  }

  Future<void> setSubtitleAppearanceSettings(PlayerSettings newSettings) async {
    final storage = _repository;

    // Sync the legacy settings to match the new appearance settings
    final syncedSettings = newSettings.copyWith(
      subtitleSize: newSettings.subFixedTextSize ?? 22.0,
      subtitleColor: newSettings.subForegroundColor,
      subtitleBackgroundColor: newSettings.subBackgroundColor,
      subtitleBackgroundOpacity: newSettings.subBackgroundOpacity,
    );

    await storage.setPlayerSetting(
      'player_sub_fixed_text_size',
      syncedSettings.subFixedTextSize,
    );
    await storage.setPlayerSetting(
      'player_sub_typeface',
      syncedSettings.subTypeface,
    );
    await storage.setPlayerSetting(
      'player_sub_typeface_file_path',
      syncedSettings.subTypefaceFilePath,
    );
    await storage.setPlayerSetting(
      'player_sub_edge_type',
      syncedSettings.subEdgeType,
    );
    await storage.setPlayerSetting(
      'player_sub_edge_size',
      syncedSettings.subEdgeSize,
    );
    await storage.setPlayerSetting(
      'player_sub_bg_radius',
      syncedSettings.subBackgroundRadius,
    );
    await storage.setPlayerSetting(
      'player_sub_elevation',
      syncedSettings.subElevation,
    );
    await storage.setPlayerSetting(
      'player_sub_remove_bloat',
      syncedSettings.subRemoveBloat,
    );
    await storage.setPlayerSetting(
      'player_sub_remove_captions',
      syncedSettings.subRemoveCaptions,
    );
    await storage.setPlayerSetting(
      'player_sub_uppercase',
      syncedSettings.subUpperCase,
    );
    await storage.setPlayerSetting('player_sub_bold', syncedSettings.subBold);
    await storage.setPlayerSetting(
      'player_sub_italic',
      syncedSettings.subItalic,
    );
    await storage.setPlayerSetting(
      'player_sub_foreground_color',
      syncedSettings.subForegroundColor,
    );
    await storage.setPlayerSetting(
      'player_sub_background_color',
      syncedSettings.subBackgroundColor,
    );
    await storage.setPlayerSetting(
      'player_sub_edge_color',
      syncedSettings.subEdgeColor,
    );
    await storage.setPlayerSetting(
      'player_sub_background_opacity',
      syncedSettings.subBackgroundOpacity,
    );
    await storage.setPlayerSetting(
      'player_sub_alignment',
      syncedSettings.subAlignment,
    );

    // Persist legacy settings to database too
    await storage.setPlayerSetting(
      'player_sub_size',
      syncedSettings.subtitleSize,
    );
    await storage.setPlayerSetting(
      'player_sub_color',
      syncedSettings.subtitleColor,
    );
    await storage.setPlayerSetting(
      'player_sub_bg',
      syncedSettings.subtitleBackgroundColor,
    );
    await storage.setPlayerSetting(
      'player_sub_bg_opacity',
      syncedSettings.subtitleBackgroundOpacity,
    );

    state = AsyncData(syncedSettings);
  }

  Future<void> setSeekDuration(int seconds) async {
    await _repository.setPlayerSetting('player_seek_duration', seconds);
    state = AsyncData(state.requireValue.copyWith(seekDuration: seconds));
  }

  Future<void> setDefaultResizeMode(String mode) async {
    await _repository.setPlayerSetting('player_default_resize', mode);
    state = AsyncData(state.requireValue.copyWith(defaultResizeMode: mode));
  }

  Future<void> setHardwareDecoding(bool val) async {
    await _repository.setPlayerSetting('player_hw_dec', val);
    state = AsyncData(state.requireValue.copyWith(hardwareDecoding: val));
  }

  Future<void> setShowPip(bool val) async {
    await _repository.setPlayerSetting('player_show_pip', val);
    state = AsyncData(state.requireValue.copyWith(showPip: val));
  }

  Future<void> setShowResize(bool val) async {
    await _repository.setPlayerSetting('player_show_resize', val);
    state = AsyncData(state.requireValue.copyWith(showResize: val));
  }

  Future<void> setShowLock(bool val) async {
    await _repository.setPlayerSetting('player_show_lock', val);
    state = AsyncData(state.requireValue.copyWith(showLock: val));
  }

  Future<void> setShowEpisodeNav(bool val) async {
    await _repository.setPlayerSetting('player_show_episode_nav', val);
    state = AsyncData(state.requireValue.copyWith(showEpisodeNav: val));
  }

  Future<void> setShowSeekButtons(bool val) async {
    await _repository.setPlayerSetting('player_show_seek_buttons', val);
    state = AsyncData(state.requireValue.copyWith(showSeekButtons: val));
  }

  Future<void> setShowAnime4kButton(bool val) async {
    await _repository.setPlayerSetting('player_show_anime4k_button', val);
    state = AsyncData(state.requireValue.copyWith(showAnime4kButton: val));
  }

  Future<void> setShowKeyHints(bool val) async {
    await _repository.setPlayerSetting('player_show_key_hints', val);
    state = AsyncData(state.requireValue.copyWith(showKeyHints: val));
  }

  Future<void> setShowFullscreen(bool val) async {
    await _repository.setPlayerSetting('player_show_fullscreen', val);
    state = AsyncData(state.requireValue.copyWith(showFullscreen: val));
  }

  Future<void> setShowRotate(bool val) async {
    await _repository.setPlayerSetting('player_show_rotate', val);
    state = AsyncData(state.requireValue.copyWith(showRotate: val));
  }

  Future<void> setShowPlaybackSpeed(bool val) async {
    await _repository.setPlayerSetting('player_show_playback_speed', val);
    state = AsyncData(state.requireValue.copyWith(showPlaybackSpeed: val));
  }

  Future<void> setShowEpisodes(bool val) async {
    await _repository.setPlayerSetting('player_show_episodes', val);
    state = AsyncData(state.requireValue.copyWith(showEpisodes: val));
  }

  Future<void> setSkipSegmentsEnabled(bool val) async {
    await _repository.setPlayerSetting('player_skip_segments', val);
    state = AsyncData(state.requireValue.copyWith(skipSegmentsEnabled: val));
  }

  Future<void> setAutoSkipIntro(bool val) async {
    await _repository.setPlayerSetting('player_auto_skip_intro', val);
    state = AsyncData(state.requireValue.copyWith(autoSkipIntro: val));
  }

  Future<void> setPrefetchNextEpisode(bool val) async {
    await _repository.setPlayerSetting('player_prefetch_next_episode', val);
    state = AsyncData(state.requireValue.copyWith(prefetchNextEpisode: val));
  }

  /// Old setup screens and onboarding use this entry point. There is only
  /// one active engine; changing it does not erase Anime4K's saved pipeline.
  Future<void> setAnime4kEnabled(bool val) async {
    await _repository.setPlayerSetting('player_anime4k_enabled', val);
    if (!val && state.requireValue.upscalingEngine == UpscalingEngine.hybrid) {
      return;
    }
    await setUpscalingEngine(
      val ? UpscalingEngine.anime4k : UpscalingEngine.off,
    );
  }

  Future<void> setUpscalingEngine(UpscalingEngine engine) async {
    final storage = _repository;
    final previous = storage.getPlayerSetting<Object>(
      UpscalingEngine.storageKey,
    );
    if ((previous == 'cunny2' || previous == 'cunny') &&
        storage.getPlayerSetting<Object>(CunnyPreset.nvlStorageKey) == null) {
      // Only now, as the user actually saves a new choice, persist the legacy
      // tier that would otherwise be lost when we replace the old engine tag.
      await storage.setPlayerSetting(
        CunnyPreset.nvlStorageKey,
        state.requireValue.cunnyNvlPreset.name,
      );
    }
    final lastEngine = state.requireValue.lastUpscalingEngine;
    if (engine == UpscalingEngine.off &&
        lastEngine != null &&
        storage.getPlayerSetting<Object>(_lastUpscalingEngineKey) !=
            lastEngine.name) {
      await storage.setPlayerSetting(_lastUpscalingEngineKey, lastEngine.name);
    }
    await storage.setPlayerSetting(UpscalingEngine.storageKey, engine.name);
    state = AsyncData(state.requireValue.copyWith(upscalingEngine: engine));
  }

  Future<void> setCunnyNvlPreset(CunnyPreset preset) async {
    await _repository.setPlayerSetting(CunnyPreset.nvlStorageKey, preset.name);
    state = AsyncData(state.requireValue.copyWith(cunnyNvlPreset: preset));
  }

  Future<void> setAnime4kMode(Anime4kMode val) async {
    await _repository.setPlayerSetting('player_anime4k_mode', val.name);
    state = AsyncData(state.requireValue.copyWith(anime4kMode: val));
  }

  Future<void> setAdaptiveLines(AdaptiveLines value) async {
    await _repository.setPlayerSetting(AdaptiveLines.storageKey, value.name);
    state = AsyncData(state.requireValue.copyWith(adaptiveLines: value));
  }

  Future<void> setAnime4kQuality(Anime4kQuality val) async {
    await _repository.setPlayerSetting('player_anime4k_quality', val.name);
    state = AsyncData(state.requireValue.copyWith(anime4kQuality: val));
  }

  Future<void> setAnime4kShaderDirectory(String val) async {
    final trimmed = val.trim();
    await _repository.setPlayerSetting('player_anime4k_shader_dir', trimmed);
    state = AsyncData(
      state.requireValue.copyWith(anime4kShaderDirectory: trimmed),
    );
  }

  Future<void> setFillerBehaviour(FillerBehaviour val) async {
    await _repository.setPlayerSetting('player_filler_behaviour', val.name);
    state = AsyncData(state.requireValue.copyWith(fillerBehaviour: val));
  }

  Future<void> setAutoSkipCredits(bool val) async {
    await _repository.setPlayerSetting('player_auto_skip_credits', val);
    state = AsyncData(state.requireValue.copyWith(autoSkipCredits: val));
  }

  Future<void> setSubtitleSettings(
    double size,
    int color,
    int bg, [
    double? opacity,
  ]) async {
    await _repository.setPlayerSetting('player_sub_size', size);
    await _repository.setPlayerSetting('player_sub_color', color);
    await _repository.setPlayerSetting('player_sub_bg', bg);
    if (opacity != null) {
      await _repository.setPlayerSetting('player_sub_bg_opacity', opacity);
    }
    state = AsyncData(
      state.requireValue.copyWith(
        subtitleSize: size,
        subtitleColor: color,
        subtitleBackgroundColor: bg,
        subtitleBackgroundOpacity:
            opacity ?? state.requireValue.subtitleBackgroundOpacity,
      ),
    );
  }

  Future<void> setPreferredPlayer(String? playerId) async {
    if (playerId == null) {
      await _repository.setPlayerSetting('player_preferred', null);
      state = AsyncData(
        state.requireValue.copyWith(clearPreferredPlayer: true),
      );
    } else {
      await _repository.setPlayerSetting('player_preferred', playerId);
      state = AsyncData(state.requireValue.copyWith(preferredPlayer: playerId));
    }
  }

  Future<void> setReadaheadSeconds(int seconds) async {
    await _repository.setPlayerSetting('player_readahead', seconds);
    state = AsyncData(state.requireValue.copyWith(readaheadSeconds: seconds));
  }

  Future<void> setShowRemainingTime(bool val) async {
    await _repository.setPlayerSetting('player_show_remaining', val);
    state = AsyncData(state.requireValue.copyWith(showRemainingTime: val));
  }

  Future<void> setDefaultPlaybackSpeed(double speed) async {
    await _repository.setPlayerSetting('player_default_speed', speed);
    state = AsyncData(state.requireValue.copyWith(defaultPlaybackSpeed: speed));
  }
}
