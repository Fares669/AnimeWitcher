import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:collection/collection.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:video_view/video_view.dart'
    show VideoController, VideoControllerPlaybackState;

import '../../../core/account/account_providers.dart';
import '../../../core/logger/app_logger.dart';
import '../../../core/platform/platform_capabilities.dart';

import '../../../core/providers/anime_data_source_settings_provider.dart';

import '../../details/presentation/downloaded_file_provider.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/domain/stream_source_preferences.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../core/extensions/providers/animewitcher_episode_intro.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/extensions/provider_stream_exception.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/storage/history_repository.dart';
import '../../../core/storage/episode_watch_repository.dart';
import '../../library/presentation/history_provider.dart';
import '../../../core/providers/device_info_provider.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/utils/local_video_payload_probe.dart';
import '../../../core/utils/playback_log_redaction.dart';
import '../../../core/utils/episode_artwork_projection.dart';
import '../../../core/utils/episode_label.dart';
import 'episode_navigation.dart';
import '../../details/presentation/stream_source_prefetch.dart';
import '../../../core/utils/image_fallbacks.dart';
import '../../../core/utils/stream_response_validator.dart';
import '../../settings/presentation/general_settings_provider.dart';
import '../../settings/presentation/player_settings_provider.dart';
import '../../../core/services/local_proxy_service.dart';
import '../../skip/data/intro_db_service.dart';
import '../../skip/data/aniskip_service.dart';
import '../../skip/data/chapter_skip_source.dart';
import '../../skip/data/anime_id_mappings.dart';
import '../../skip/data/mal_id_resolver.dart';
import '../../skip/data/skip_segment_cache.dart';
import '../../skip/data/skip_service.dart';
import '../../skip/data/native_episode_opening.dart';
import '../../../core/storage/settings_repository.dart';
import 'playback_recovery_policy.dart';
import 'playback_resume.dart';
import 'player_platform_service.dart';
import 'player_display_text.dart';
import 'player_shortcuts.dart' show minPlaybackSpeed;
import 'skip_duration_wait.dart';
import '../data/anime4k.dart';
import '../data/anime4k_mpv_audit.dart';
import '../data/anime4k_color_signal.dart';
import '../data/adaptive_line_source.dart';
import '../data/adaptive_line_assets.dart';
import '../data/anime4k_shader_library.dart';
import '../data/anime4k_performance.dart';
import '../data/hls_master_rewriter.dart';
import '../data/playback_live_url.dart';
import '../data/mpv_playback_headers.dart';
import '../data/playback_headers.dart';
import '../data/playback_stream_format.dart';
import '../data/playback_native_subtitle_configs.dart';
import '../data/playback_subtitle_format.dart';
import '../data/anime4k_metal_bridge.dart';
import '../data/anime4k_metal_ffi.dart';

enum PlaybackUiPhaseKind {
  idle,
  bootstrapping,
  fetchingSources,
  checkingSources,
  openingSource,
  switchingEngine,
  bufferingInitial,
  bufferingRuntime,
  switchingSource,
  reconnectingLive,
  loadingNextEpisode,
  error,
}

enum SourceAttemptStatus { pending, trying, failed, selected, playing }

class SourceAttemptEntry {
  final int index;
  final SourceAttemptStatus status;

  const SourceAttemptEntry({
    required this.index,
    this.status = SourceAttemptStatus.pending,
  });

  SourceAttemptEntry copyWith({SourceAttemptStatus? status}) {
    return SourceAttemptEntry(index: index, status: status ?? this.status);
  }
}

/// Controller-owned catalogues have exactly one entry per index. The
/// read-only view protects that invariant between state publications.
final class _DenseSourceAttempts
    extends UnmodifiableListView<SourceAttemptEntry> {
  _DenseSourceAttempts(this._entries) : super(_entries);

  static const minLength = 8;
  final List<SourceAttemptEntry> _entries;

  _DenseSourceAttempts replace(int index, SourceAttemptEntry entry) {
    final copy = List<SourceAttemptEntry>.of(_entries, growable: false);
    copy[index] = entry;
    return _DenseSourceAttempts(copy);
  }

  _DenseSourceAttempts markTrying(Set<int> indices) {
    final copy = List<SourceAttemptEntry>.of(_entries, growable: false);
    // Dense entries are indexed by source. Copy the snapshot once, then
    // touch only the candidates being probed (normally two or three).
    for (final index in indices) {
      if (index >= 0 && index < copy.length) {
        copy[index] = copy[index].copyWith(status: SourceAttemptStatus.trying);
      }
    }
    return _DenseSourceAttempts(copy);
  }
}

class PlaybackUiPhase {
  final PlaybackUiPhaseKind kind;
  final bool fullscreenBlocking;

  const PlaybackUiPhase({required this.kind, this.fullscreenBlocking = false});

  const PlaybackUiPhase.idle() : this(kind: PlaybackUiPhaseKind.idle);

  bool get isIdle => kind == PlaybackUiPhaseKind.idle;
}

class PlayerState {
  final String? errorMessage;
  final String playerTitle;
  final List<StreamResult> streams;
  final int currentStreamIndex;
  final StreamResult? currentStream;
  final String? activeEpisodeUrl;
  final StreamResult? previousStream;
  final List<SubtitleFile> externalSubtitles;
  final bool showNextEpisodeOverlay;
  final String? nextEpisodeTitle;
  final String? nextEpisodeAniZipEnglishTitle;
  final String? nextEpisodePosterUrl;
  final double? nextEpisodeRating;
  final int? nextEpisodeNumber;
  final int? nextEpisodeSeason;
  final int? nextEpisodeRuntime;
  final String? nextEpisodeDescription;
  final bool nextEpisodeIsFinal;
  final String? nextEpisodeServerName;
  final bool isAdaptiveBufferingActive;
  final bool showEpisodeList;

  final double playbackSpeed;
  final bool isLive;
  final double subtitleDelay;
  final String? imdbId;
  final int? tmdbId;

  /// Whether the active engine is video_view (ExoPlayer/AVPlayer) instead of media_kit.
  final bool useExoPlayer;
  final bool isSeekable;
  final PlaybackUiPhase uiPhase;
  final List<SourceAttemptEntry> sourceAttempts;
  final int sourceSessionId;

  final List<SkipSegment> skipSegments;
  final List<Episode> episodes;

  /// An uncached episode catalogue is being loaded independently of playback.
  /// A normal background refresh never hides already saved episode rows.
  final bool isEpisodeCatalogLoading;

  const PlayerState({
    this.errorMessage,
    this.playerTitle = '',
    this.streams = const [],
    this.currentStreamIndex = 0,
    this.currentStream,
    this.activeEpisodeUrl,
    this.previousStream,
    this.externalSubtitles = const [],
    this.showNextEpisodeOverlay = false,
    this.nextEpisodeTitle,
    this.nextEpisodeAniZipEnglishTitle,
    this.nextEpisodePosterUrl,
    this.nextEpisodeRating,
    this.nextEpisodeNumber,
    this.nextEpisodeSeason,
    this.nextEpisodeRuntime,
    this.nextEpisodeDescription,
    this.nextEpisodeIsFinal = false,
    this.nextEpisodeServerName,
    this.isAdaptiveBufferingActive = false,
    this.showEpisodeList = false,
    this.playbackSpeed = 1.0,
    this.isLive = false,
    this.isSeekable = false,
    this.subtitleDelay = 0.0,
    this.imdbId,
    this.tmdbId,
    this.useExoPlayer = false,
    this.uiPhase = const PlaybackUiPhase(
      kind: PlaybackUiPhaseKind.bootstrapping,
      fullscreenBlocking: true,
    ),
    this.sourceAttempts = const [],
    this.sourceSessionId = 0,
    this.skipSegments = const [],
    this.episodes = const [],
    this.isEpisodeCatalogLoading = false,
  });

  // Derived from uiPhase — no separate field needed.
  bool get isLoading => const {
    PlaybackUiPhaseKind.bootstrapping,
    PlaybackUiPhaseKind.fetchingSources,
    PlaybackUiPhaseKind.checkingSources,
    PlaybackUiPhaseKind.openingSource,
    PlaybackUiPhaseKind.bufferingInitial,
  }.contains(uiPhase.kind);

  bool get isBuffering => uiPhase.kind == PlaybackUiPhaseKind.bufferingRuntime;

  bool get canSeek => !useExoPlayer || isSeekable;
  bool get supportsPlaybackSpeed => !isLive;
  double get minSupportedPlaybackSpeed => useExoPlayer ? 0.5 : minPlaybackSpeed;
  double get maxPlaybackSpeed => useExoPlayer ? 2.0 : 3.0;
  // Device media volume has the same 0–100% range on both engines.
  bool get supportsVolumeBoost => false;
  bool get supportsSubtitleDelay => !useExoPlayer;
  bool get supportsSubtitleStyling => !useExoPlayer;

  PlayerState copyWith({
    String? errorMessage,
    bool clearError = false,
    bool clearEpisodeSources = false,
    String? playerTitle,
    List<StreamResult>? streams,
    int? currentStreamIndex,
    StreamResult? currentStream,
    String? activeEpisodeUrl,
    StreamResult? previousStream,
    List<SubtitleFile>? externalSubtitles,
    bool? showNextEpisodeOverlay,
    String? nextEpisodeTitle,
    String? nextEpisodeAniZipEnglishTitle,
    String? nextEpisodePosterUrl,
    double? nextEpisodeRating,
    int? nextEpisodeNumber,
    int? nextEpisodeSeason,
    int? nextEpisodeRuntime,
    String? nextEpisodeDescription,
    bool? nextEpisodeIsFinal,
    String? nextEpisodeServerName,
    bool? isAdaptiveBufferingActive,
    bool? showEpisodeList,
    double? playbackSpeed,
    bool? isLive,
    bool? isSeekable,
    double? subtitleDelay,
    String? imdbId,
    int? tmdbId,
    bool? useExoPlayer,
    PlaybackUiPhase? uiPhase,
    List<SourceAttemptEntry>? sourceAttempts,
    int? sourceSessionId,
    List<SkipSegment>? skipSegments,
    List<Episode>? episodes,
    bool? isEpisodeCatalogLoading,
  }) {
    // Opening publishes a complete new Up Next card. Closing releases the
    // whole snapshot. Only normal (non-visibility) updates patch the current
    // card: an omitted field from a new episode is not previous metadata.
    final retainPrompt = showNextEpisodeOverlay == null;
    return PlayerState(
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
      playerTitle: playerTitle ?? this.playerTitle,
      streams: clearEpisodeSources ? const [] : streams ?? this.streams,
      currentStreamIndex: clearEpisodeSources
          ? 0
          : currentStreamIndex ?? this.currentStreamIndex,
      currentStream: clearEpisodeSources
          ? null
          : currentStream ?? this.currentStream,
      activeEpisodeUrl: activeEpisodeUrl ?? this.activeEpisodeUrl,
      previousStream: clearEpisodeSources
          ? null
          : previousStream ?? this.previousStream,
      externalSubtitles: clearEpisodeSources
          ? const []
          : externalSubtitles ?? this.externalSubtitles,
      showNextEpisodeOverlay:
          showNextEpisodeOverlay ?? this.showNextEpisodeOverlay,
      nextEpisodeTitle:
          nextEpisodeTitle ?? (retainPrompt ? this.nextEpisodeTitle : null),
      nextEpisodeAniZipEnglishTitle:
          nextEpisodeAniZipEnglishTitle ??
          (retainPrompt ? this.nextEpisodeAniZipEnglishTitle : null),
      nextEpisodePosterUrl:
          nextEpisodePosterUrl ??
          (retainPrompt ? this.nextEpisodePosterUrl : null),
      nextEpisodeRating:
          nextEpisodeRating ?? (retainPrompt ? this.nextEpisodeRating : null),
      nextEpisodeNumber:
          nextEpisodeNumber ?? (retainPrompt ? this.nextEpisodeNumber : null),
      nextEpisodeSeason:
          nextEpisodeSeason ?? (retainPrompt ? this.nextEpisodeSeason : null),
      nextEpisodeRuntime:
          nextEpisodeRuntime ?? (retainPrompt ? this.nextEpisodeRuntime : null),
      nextEpisodeDescription:
          nextEpisodeDescription ??
          (retainPrompt ? this.nextEpisodeDescription : null),
      nextEpisodeIsFinal:
          nextEpisodeIsFinal ??
          (retainPrompt ? this.nextEpisodeIsFinal : false),
      nextEpisodeServerName:
          nextEpisodeServerName ??
          (retainPrompt ? this.nextEpisodeServerName : null),
      isAdaptiveBufferingActive:
          isAdaptiveBufferingActive ?? this.isAdaptiveBufferingActive,
      showEpisodeList: showEpisodeList ?? this.showEpisodeList,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      isLive: isLive ?? this.isLive,
      isSeekable: isSeekable ?? this.isSeekable,
      subtitleDelay: subtitleDelay ?? this.subtitleDelay,
      imdbId: imdbId ?? this.imdbId,
      tmdbId: tmdbId ?? this.tmdbId,
      useExoPlayer: useExoPlayer ?? this.useExoPlayer,
      uiPhase: uiPhase ?? this.uiPhase,
      sourceAttempts: sourceAttempts ?? this.sourceAttempts,
      sourceSessionId: sourceSessionId ?? this.sourceSessionId,
      skipSegments: skipSegments ?? this.skipSegments,
      episodes: episodes ?? this.episodes,
      isEpisodeCatalogLoading:
          isEpisodeCatalogLoading ?? this.isEpisodeCatalogLoading,
    );
  }
}

typedef _ContinueCheckpoint = ({
  int position,
  int duration,
  String? streamUrl,
  String? episodeUrl,
  int accountRevision,
  ({int session, int opening})? liveOwner,
});

class _PendingContinueCheckpoint {
  _PendingContinueCheckpoint(this.item, this.episode, this.values);

  final MultimediaItem item;
  final Episode? episode;
  final _ContinueCheckpoint values;
  bool retryOnFailure = false;
}

// One engine write at a time. A picker choice followed by a temporary
// hold needs both values; intermediate slider positions never need a queue.
final class _PlaybackRateBatch {
  _PlaybackRateBatch(PlayerState state)
    : sourceSession = state.sourceSessionId,
      native = state.useExoPlayer,
      live = state.isLive;

  final int sourceSession;
  final bool native;
  final bool live;

  bool matches(PlayerState state) =>
      sourceSession == state.sourceSessionId &&
      native == state.useExoPlayer &&
      live == state.isLive;
  final settled = Completer<void>();
  double? choice;
  double? temporary;

  void request(double rate, bool persist) {
    if (persist) {
      choice = rate;
      temporary = null;
    } else {
      temporary = rate;
    }
  }
}

// Only the newest unsent scrub target matters. Relative skips must accumulate
// against it, since an asynchronous decoder may still expose an older clock.
final class _UserSeek {
  _UserSeek(this.target, PlayerState state, this.open)
    : session = state.sourceSessionId,
      stream = state.currentStream;

  Duration target;
  final int session;
  final int open;
  final StreamResult? stream;
  final settled = Completer<void>();

  bool matches(PlayerState state, int rendererOpen) =>
      session == state.sourceSessionId &&
      open == rendererOpen &&
      identical(stream, state.currentStream) &&
      !state.useExoPlayer;
}

// Only the auto selector retains untried inventory, and only until a source
// confirms playback, a better user intent wins, or the inventory is exhausted.
class _AutomaticEpisodeStartup {
  _AutomaticEpisodeStartup({
    required this.provider,
    required this.offered,
    required this.ranked,
    required this.session,
    required this.manualChoice,
    required this.episodeChoice,
  });

  final AnimeWitcherProvider provider;
  final List<StreamResult> offered;
  final List<StreamResult> ranked;
  int session;
  final int manualChoice;
  final int episodeChoice;
  int next = 0;
  bool retrying = false;
  bool failedOpen = false;
  bool openedRemoteVod = false;
  Timer? silenceDeadline;

  void cancelSilenceDeadline() {
    silenceDeadline?.cancel();
    silenceDeadline = null;
  }

  void retireOpen() {
    cancelSilenceDeadline();
    openedRemoteVod = false;
  }

  bool get hasRemaining => next < ranked.length;
}

class PlayerController extends Notifier<PlayerState> {
  PlaybackLogRedactor _logRedactor = PlaybackLogRedactor();

  void _debugPrint(String? message) {
    debugPrint(_logRedactor.redact(message ?? ''));
  }

  Player? _player;
  VideoController? _videoViewController;
  late MultimediaItem _item;
  late String _videoUrl;
  bool _isInPip = false;
  late String _progressUrl;
  Episode? _episode;
  bool _isInitialized = false;
  bool _isDisposed = false;
  int _sourceSessionSerial = 0;
  // Initial Auto Select can still be resolving while the viewer picks a
  // server. Keep that preparation tied to its source session until dispatch.
  int? _automaticPreparationSession;
  Set<VoidCallback>? _healthProbeBatches;
  Set<Completer<void>>? _hlsMasterAborts;
  Future<void>? _localPlaybackReady;

  bool _hasMarkedWatched = false;
  _PendingContinueCheckpoint? _pendingContinueCheckpoint;
  int _catalogGeneration = 0;

  Player get player => _player!;
  Player? get playerOrNull => _player;
  VideoController? get videoViewController => _videoViewController;
  bool get isDisposed => _isDisposed;
  bool get hasInitializedPlayer => _isInitialized;

  // The Files picker has no catalog identity. A downloaded series episode
  // still retains its ordinary catalogue history when played offline.
  bool get _isStandaloneLocalVideo =>
      _item.provider == 'Local' &&
      _item.url.isEmpty &&
      _item.contentType == MultimediaContentType.other;

  /// Optional enhanced-playback implementations use these ownership boundaries.
  /// The stock player adds no asynchronous work, listeners or property reads.
  @protected
  Future<void>? beforeUpscalingSourceChange() => null;
  @protected
  void upscalingPlaybackOpened() {}
  @protected
  void releaseOptionalUpscaling() {}
  @protected
  void disableActiveAnime4kMetal() => _disableAnime4kMetal();

  bool get hasConfirmedPlaybackFrame => _hasConfirmedPlaybackFrame;
  bool get isInPip => _isInPip;

  void setInPip(bool value) {
    _isInPip = value;
  }

  PlayerState get currentState => state;

  String? _episodeArtwork(Episode? episode) {
    return AppImageFallbacks.episode(
      episodeUrl: episode?.posterUrl,
      bannerUrl: _item.bannerUrl,
      posterUrl: _item.posterUrl,
    );
  }

  String _playerText({required String english, required String arabic}) =>
      playerDisplayText(ref, english: english, arabic: arabic);

  bool _streamRequiresNativeDrm(StreamResult stream) {
    return stream.drmKey != null ||
        stream.drmKid != null ||
        stream.licenseUrl != null;
  }

  bool _detectResolvedLiveState(String url) {
    return _item.contentType == MultimediaContentType.livestream ||
        _isLiveStream(url);
  }

  bool _canUseVideoViewForStream(
    String playUrl,
    StreamResult stream, {
    required bool isLive,
  }) {
    if (_videoViewController == null) {
      return false;
    }

    // Tizen uses video_player_tizen (AVPlay) for both live and VOD streams.
    if (PlatformCapabilities.current.supportsTizenVideoPlayer) {
      return true;
    }

    // Preserve the current product behavior: video_view is the native live path.
    if (Platform.isLinux || !isLive) {
      return false;
    }

    // AVPlayer/Windows native backends do not handle DASH playback reliably here.
    // Check both the resolved URL and the original stream URL to catch proxied
    // or query-param-based MPD streams that lack a .mpd extension in the resolved URL.
    if ((Platform.isMacOS || Platform.isIOS || Platform.isWindows) &&
        (isPlaybackDashStreamUrl(playUrl) ||
            (playUrl != stream.url && isPlaybackDashStreamUrl(stream.url)))) {
      return false;
    }

    // Only Android currently implements the video_view DRM path end-to-end.
    if (!Platform.isAndroid && _streamRequiresNativeDrm(stream)) {
      return false;
    }

    return true;
  }

  /// Build request-owned headers without changing the source's cookies or UA.
  Map<String, String> _buildPlaybackHeaders(StreamResult stream) =>
      copyPlaybackHeaders(stream.headers);

  bool get _videoViewSupportsMergedExternalSubtitles => Platform.isAndroid;

  // Track last saved position for threshold-based saving.
  Duration _lastSavedPosition = Duration.zero;
  static const double _saveThresholdPercent = 0.05; // 5% of video

  // Keep the last valid local/native engine timeline. Some engines clear
  // position/duration just before a file is closed; using these values prevents
  // the final save from being dropped when teardown briefly reports 0/0.
  int _lastKnownPlaybackPositionMs = 0;
  int _lastKnownPlaybackDurationMs = 0;

  // Subscriptions to prevent leaks
  StreamSubscription<dynamic>? _errorSub;
  StreamSubscription<dynamic>? _playingSub;
  StreamSubscription<dynamic>? _positionSub;
  StreamSubscription<dynamic>? _durationSub;
  StreamSubscription<dynamic>? _bufferingSub;
  StreamSubscription<dynamic>? _completedSub;
  StreamSubscription<dynamic>? _rateSub;
  _PlaybackRateBatch? _rateBatch;
  _UserSeek? _userSeek;
  double? _preferredVodSpeed;
  bool _rateSourceWasLive = false;
  double? _pendingSpeedPreference;
  bool _savingSpeedPreference = false;
  StreamSubscription<dynamic>? _logSub;
  StreamSubscription<dynamic>? _trackSub;
  VoidCallback? _autoSubtitleOnTrack;
  Timer? _autoSubtitleTimer;
  int _autoSubtitleGeneration = 0;

  // Stall Watchdog state
  Duration? _lastPosition;
  DateTime? _lastPositionUpdateTime;
  bool _isRecoveringFromStall = false;
  // Backstop timer for the stall-recovery flag. Primary path: clear the
  // flag in `_endStallRecovery()` immediately after `_changeStream(...)`
  // completes. Backstop fires only if changeStream hangs longer than 10 s.
  // Without this, the flag was solely time-based — chained errors firing
  // at 9-s intervals would silently skip every other reconnect attempt
  // because the guard at the call sites bailed without scheduling a new
  // recovery (H-PLAYER-2).
  Timer? _stallRecoveryGuardTimer;

  DateTime? _latestBufferDepletionTime;
  final _liveUrlClassifier = PlaybackLiveUrl();

  // Seek/buffer watchdog. The silent-stall watchdog below deliberately ignores
  // buffering, so a seek that lands outside the cache could sit on the
  // spinner forever. This one escalates: nudge the seek, re-open the same
  // source at the same position, then fail over to the next source.
  Timer? _bufferWatchdogTimer;
  DateTime? _bufferingSince;
  Duration? _bufferingStartPosition;
  int _bufferRecoveryStage = 0;

  Timer? _stallTimer;
  ({
    int source,
    int opening,
    bool buffering,
    bool videoView,
    bool confirmed,
  })? _lastBufferingReport;
  // Hide-debounce for the buffering overlay. Without this, a 250-350 ms
  // network blip would show the overlay (300 ms past the show-debounce)
  // then immediately hide it the moment buffering ends — visible flicker
  // (H-PLAYER-6). Keeping the overlay up for an extra ~200 ms after
  // buffering ends absorbs sub-second re-buffers without strobing.
  Timer? _bufferingHideTimer;

  /// Set [_isRecoveringFromStall] true, schedule a 10 s backstop clear,
  /// and run [perform]. If [perform] returns a Future, the flag clears as
  /// soon as the future completes (so a quick recovery doesn't block the
  /// next legitimate retry for 10 s). The backstop only fires if perform
  /// hangs (rare, but possible if changeStream gets wedged on a dead host).
  void _beginStallRecovery({Future<void>? perform}) {
    final sourceSessionId = state.sourceSessionId;
    _isRecoveringFromStall = true;
    _stallRecoveryGuardTimer?.cancel();
    _stallRecoveryGuardTimer = Timer(const Duration(seconds: 10), () {
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      _isRecoveringFromStall = false;
    });
    if (perform != null) {
      perform.whenComplete(() {
        if (!_isCurrentSourceSession(sourceSessionId)) return;
        _stallRecoveryGuardTimer?.cancel();
        _stallRecoveryGuardTimer = null;
        _isRecoveringFromStall = false;
      });
    }
  }

  int? _pendingResumeSeekPosition;
  bool _isApplyingPendingResumeSeek = false;
  Future<bool>? _pendingResumeSeekFuture;
  double _lastNonZeroVolumeLevel = 1.0;
  final _platformService = PlayerPlatformService();

  /// MyAnimeList id for the anime being played, resolved from the catalog or
  /// from the title. Needed to submit a viewer's marks back to AniSkip.
  int? _resolvedMalId;
  int _skipFetchGeneration = 0;
  SkipDurationWait _skipDuration = SkipDurationWait();
  Future<AnimeWitcherEpisodeIntro?>? _nativeIntroLookup;
  List<SkipSegment>? _skipBeforeNative;
  int? _skipSourceSession;
  bool _skipOpenDispatched = false;
  bool _skipLookupStarted = false;
  String? _skipVideoViewSource;
  bool _skipMediaKitReady = false;
  bool _skipMediaKitReset = false;
  int? _skipMediaKitEarlyDuration;
  bool _hasConfirmedPlaybackFrame = false;

  // RC1 — when a stream fails to start with a decode/codec error (common on
  // weak TV hardware decoders like FireTV's MediaCodec), we retry the same
  // source once with hardware decoding off. This flag forces `hwdec: no` in
  // _applyPlaybackProperties for the rest of the session. Reset only on a new
  // item (init), not per-source, because a broken HW decoder affects every
  // source equally.
  bool _forceSoftwareDecode = false;

  bool _suppressNextEpisodeDetection = false;
  bool _isNextEpisodeOverlayForced = false;
  final _completedEpisodeLookup = CompletedEpisodeLookup();
  final _externalSubtitleInventory = PlaybackExternalSubtitleInventory();
  bool _userDismissedOverlay = false;
  ({
    List<Episode>? episodes,
    Episode? episode,
    String videoUrl,
    Episode? next,
  })? _nextEpisodeOverlayLookup;
  ({
    int sourceSessionId,
    Episode next,
    String nextUrl,
    bool skipsFiller,
    List<Episode>? fillerEpisodes,
  })? _nextEpisodeWarmAttempt;
  bool _manualSelectionPending = false;
  int _manualChoice = 0;
  int _episodeChoice = 0;
  // Ignore events from the old media until the new episode or source opens.
  bool _awaitingEpisodeMedia = false;
  int _previousStreamIndex = -1;
  int? _manualOpenSession;
  _AutomaticEpisodeStartup? _automaticEpisodeStartup;
  ({
    int session,
    AnimeWitcherProvider provider,
    Map<String, Future<List<StreamResult>>> pending,
  })? _sourceExtractions;

  // A quality change must not turn a deliberate pause (including one
  // received during asynchronous extraction or seeking) into autoplay.
  bool get _keepSourcePaused =>
      _pausedAt != null || (_isAppBackgrounded && !_isInPip);

  // Audio tracks that have already failed with decode errors for the current
  // stream. When one track fails, we try the next one before source-switching.
  final Set<String> _failedAudioTrackIds = {};
  // Last real audio track that was actively playing (mpv resets state.track.audio
  // to "no" before the error event fires, so we track it here via stream.track).
  String? _lastKnownAudioTrackId;
  DateTime? _audioFailoverLastTime;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _isAppBackgrounded = false;
  int _midPlaybackRetryCount = 0;
  bool _isReconnectingCurrentStream = false;
  Timer? _midPlaybackRetryTimer;
  Timer? _midPlaybackErrorTimer;
  bool _wasNetworkOffline = false;
  bool _waitingForNetworkRecovery = false;
  int? _recoveryPositionMs;
  DateTime? _pausedAt;

  void _resetMidPlaybackReconnect() {
    _midPlaybackErrorTimer?.cancel();
    _midPlaybackErrorTimer = null;
    _midPlaybackRetryTimer?.cancel();
    _midPlaybackRetryTimer = null;
    _isReconnectingCurrentStream = false;
    _midPlaybackRetryCount = 0;
  }

  void _resetBufferWatchdog() {
    _bufferingSince = null;
    _bufferingStartPosition = null;
    _bufferRecoveryStage = 0;
    _bufferWatchdogTimer?.cancel();
    _bufferWatchdogTimer = null;
  }

  void setAppBackgrounded(bool backgrounded) {
    final changed = _isAppBackgrounded != backgrounded;
    _isAppBackgrounded = backgrounded;
    if (changed) _refreshAutomaticStartupSilenceWatch();
    if (backgrounded && !_isInPip) {
      _midPlaybackErrorTimer?.cancel();
      _midPlaybackErrorTimer = null;
      _resetBufferWatchdog();
    }
    if (kDebugMode) {
      _debugPrint('[Player] App backgrounded state: $backgrounded');
    }
    if (!backgrounded &&
        _isInitialized &&
        !_isDisposed &&
        _pausedAt == null &&
        _backendIsBuffering) {
      _onBufferingChanged(true);
    }
    if (!backgrounded &&
        _hasConfirmedPlaybackFrame &&
        _pausedAt == null &&
        (_midPlaybackRetryTimer != null || _recoveryPositionMs != null)) {
      // Resume an interrupted recovery, not an ordinary buffering overlay.
      // Returning to foreground while buffering/reconnecting — kick reconnect
      // through the same budget gate as the error paths.
      _requestMidPlaybackReconnect(preferImmediate: true);
    }
  }

  PlaybackUiPhase _composeUiPhase({
    required PlaybackUiPhaseKind kind,
    bool? fullscreenBlocking,
  }) {
    final effectiveFullscreenBlocking = kind == PlaybackUiPhaseKind.error
        ? true
        : _hasConfirmedPlaybackFrame
        ? false
        : (fullscreenBlocking ?? true);
    return PlaybackUiPhase(
      kind: kind,
      fullscreenBlocking: effectiveFullscreenBlocking,
    );
  }

  void _setUiPhase(PlaybackUiPhase phase) {
    final current = state.uiPhase;
    if (current.kind == phase.kind &&
        current.fullscreenBlocking == phase.fullscreenBlocking) {
      return;
    }
    state = state.copyWith(uiPhase: phase);
  }

  void _setIdlePhase() {
    if (!state.uiPhase.isIdle) {
      _setUiPhase(const PlaybackUiPhase.idle());
    }
  }

  void _enterStartupPhase({required PlaybackUiPhaseKind kind}) {
    _setUiPhase(_composeUiPhase(kind: kind, fullscreenBlocking: true));
  }

  void _enterRuntimePhase({required PlaybackUiPhaseKind kind}) {
    _setUiPhase(_composeUiPhase(kind: kind, fullscreenBlocking: false));
  }

  void _enterAllSourcesFailedPhase() {
    _automaticPreparationSession = null;
    _replaceAutomaticEpisodeStartup(null);
    _setUiPhase(
      _composeUiPhase(
        kind: PlaybackUiPhaseKind.error,
        fullscreenBlocking: true,
      ),
    );
  }

  int _beginSourceSession({
    bool resetAttempts = false,
    _AutomaticEpisodeStartup? automaticEpisode,
  }) {
    _cancelAutoSubtitleSelection();
    _openingVideoView = null;
    _cancelBufferOverlayTimers();
    _retireLiveCheckpoint();
    final nextSessionId = ++_sourceSessionSerial;
    // A replacement may open while the old renderer is still waiting for
    // duration or seek acknowledgement. It reads its own bookmark; it must
    // not inherit the previous source's paused startup or in-flight future.
    _pendingResumeSeekPosition = null;
    _isApplyingPendingResumeSeek = false;
    _pendingResumeSeekFuture = null;
    _automaticPreparationSession = null;
    _sourceExtractions = null;
    _replaceAutomaticEpisodeStartup(automaticEpisode);
    automaticEpisode?.session = nextSessionId;
    _retireHealthProbeBatches();
    _cancelHlsMasterRequests();
    if (_skipSourceSession != null) _resetSkipDuration();
    if (_skipLookupStarted) _skipSourceSession = nextSessionId;
    _userDismissedOverlay = false;
    state = state.copyWith(
      sourceSessionId: nextSessionId,
      sourceAttempts: resetAttempts ? const [] : state.sourceAttempts,
    );
    return nextSessionId;
  }

  bool _isCurrentSourceSession(int sessionId) =>
      !_isDisposed && _sourceSessionSerial == sessionId;

  void _setSourceAttemptsFromStreams(
    List<StreamResult> streams, {
    int? activeIndex,
    SourceAttemptStatus? activeStatus,
  }) {
    final attempts = <SourceAttemptEntry>[
      for (int i = 0; i < streams.length; i++)
        SourceAttemptEntry(
          index: i,
          status: i == activeIndex
              ? (activeStatus ?? SourceAttemptStatus.pending)
              : SourceAttemptStatus.pending,
        ),
    ];
    state = state.copyWith(
      sourceAttempts: attempts.length >= _DenseSourceAttempts.minLength
          ? _DenseSourceAttempts(attempts)
          : attempts,
    );
  }

  void _markSourceAttempt(int index, SourceAttemptStatus status) {
    final attempts = state.sourceAttempts;
    if (index < 0 || index >= attempts.length) return;
    final existing = attempts[index];
    // The health check and the immediate open can both mark it trying.
    // Avoid copying and broadcasting an identical ordered catalogue.
    if (existing.index == index && existing.status == status) return;
    final updated = attempts is _DenseSourceAttempts
        ? attempts.replace(index, existing.copyWith(status: status))
        : [
            for (final entry in attempts)
              if (entry.index == index)
                entry.copyWith(status: status)
              else
                entry,
          ];
    state = state.copyWith(sourceAttempts: updated);
  }

  void _markParallelSourceAttempts(Set<int> indices) {
    final attempts = state.sourceAttempts;
    final updated = attempts is _DenseSourceAttempts
        ? attempts.markTrying(indices)
        : attempts
              .map(
                (entry) => indices.contains(entry.index)
                    ? entry.copyWith(status: SourceAttemptStatus.trying)
                    : entry,
              )
              .toList();
    state = state.copyWith(sourceAttempts: updated);
  }

  SourceAttemptEntry? _sourceAttemptAt(int index) {
    final entries = state.sourceAttempts;
    if (index >= 0 && index < entries.length) {
      final entry = entries[index];
      // Source attempts are created in stream order.
      if (entry.index == index) return entry;
    }
    return entries.firstWhereOrNull((entry) => entry.index == index);
  }

  void _confirmPlaybackStarted() {
    // Position advancing confirms the timeline, not that a frame was rendered.
    _hasConfirmedPlaybackFrame = true;
    _replaceAutomaticEpisodeStartup(null);
    _manualSelectionPending = false; // source played — no longer pending
    // Do NOT reset _suppressNextEpisodeDetection here. At the moment position
    // first exceeds zero, _player.state.duration may still hold the previous
    // episode's value (mpv resets it asynchronously). Resetting here would
    // cause the next-episode detection to see remaining ≈ 0 and show the
    // overlay for the newly loaded episode. It is reset in _setupDurationListener
    // once a valid non-zero duration for the new episode arrives.
    _markSourceAttempt(state.currentStreamIndex, SourceAttemptStatus.playing);
    _setUiPhase(const PlaybackUiPhase.idle());
  }

  void _maybeConfirmPlaybackStarted(int positionMs) {
    if (_hasConfirmedPlaybackFrame) return;
    if (!PlaybackResume.canRevealVideo(
      pendingResumeMs: _pendingResumeSeekPosition,
      applyingResume: _isApplyingPendingResumeSeek,
      currentMs: positionMs,
    )) {
      return;
    }
    _confirmPlaybackStarted();
  }

  @override
  PlayerState build() {
    ref.keepAlive();
    // Safety net: if the provider is somehow disposed without
    // disposeController() being called, clean up subscriptions.
    ref.onDispose(() {
      _liveUrlClassifier.clear();
      _completedEpisodeLookup.clear();
      _externalSubtitleInventory.clear();
      _isDisposed = true;
      _sourceExtractions = null;
      releaseOptionalUpscaling();
      _clearVideoViewListeners();
      _skipDuration.cancel();
      _pendingContinueCheckpoint = null;
      _cancelAutoSubtitleSelection();
      _disableAnime4kMetal();
      ++_sourceSessionSerial;
      _replaceAutomaticEpisodeStartup(null);
      _retireHealthProbeBatches();
      _cancelHlsMasterRequests();
      _stallTimer?.cancel();
      _bufferWatchdogTimer?.cancel();
      _bufferingHideTimer?.cancel();
      _midPlaybackRetryTimer?.cancel();
      _midPlaybackErrorTimer?.cancel();
      _errorSub?.cancel();
      _playingSub?.cancel();
      _positionSub?.cancel();
      _durationSub?.cancel();
      _bufferingSub?.cancel();
      _completedSub?.cancel();
      _rateSub?.cancel();
      _logSub?.cancel();
      _trackSub?.cancel();
      _connectivitySub?.cancel();
    });
    return const PlayerState();
  }

  bool get isSeries =>
      _isInitialized &&
      (_item.contentType == MultimediaContentType.series ||
          _item.contentType == MultimediaContentType.anime);

  /// True when the episode picker has something to offer: a series, or a movie
  /// or special with several rows to switch between (مترجم / مدبلج). Those are
  /// not series, but their variants still belong in the picker.
  bool get hasEpisodePicker =>
      isSeries || (_isInitialized && (_item.episodes?.length ?? 0) > 1);
  MultimediaItem? get multimediaItem => _isInitialized ? _item : null;
  String? get currentEpisodeUrl => _episode?.url ?? _videoUrl;
  Episode? get currentEpisode => _episode ?? _resolveCurrentEpisode();

  /// An episode choice is newer even before its archive lookup hands off
  /// playback to a different source session.
  int get episodeChoiceGeneration => _episodeChoice;

  Episode? get nextEpisode {
    return _adjacentEpisode(1);
  }

  Episode? get previousEpisode {
    return _adjacentEpisode(-1);
  }

  /// The next episode the provider has not marked filler.
  ///
  /// Null when the rest of the list is filler, which the callers read as
  /// "nothing to jump to" and fall back to the plain next episode.
  Episode? get nextStoryEpisodeOrNull {
    if (!isSeries) return null;
    return nextStoryEpisode(
      episodes: _item.episodes,
      currentEpisode: currentEpisode,
      currentEpisodeUrl: _videoUrl,
    );
  }

  Episode? _adjacentEpisode(int offset) {
    if (!isSeries) return null;
    return adjacentEpisode(
      episodes: _item.episodes,
      currentEpisode: currentEpisode,
      currentEpisodeUrl: _videoUrl,
      offset: offset,
    );
  }

  Future<void> init({
    required Player? player,
    required MultimediaItem item,
    required String videoUrl,
    String? progressUrl,
    Episode? episode,
    StreamResult? selectedSource,
    Future<List<StreamResult>>? sourceResolution,
    bool autoSelectEpisodeSource = false,
    VideoController? videoViewController,
    Future<void>? localPlaybackReady,
  }) async {
    _liveUrlClassifier.clear();
    _completedEpisodeLookup.clear();
    _externalSubtitleInventory.clear();
    _localPlaybackReady = localPlaybackReady;
    _cancelAutoSubtitleSelection();
    if (_isInitialized && !_isDisposed) releaseOptionalUpscaling();
    _isDisposed = false;
    _awaitingEpisodeMedia = false;
    _openingVideoView = null;
    _cancelBufferOverlayTimers();
    _latestBufferDepletionTime = null;
    _preferredVodSpeed = null;
    _rateSourceWasLive = false;
    _rateBatch = null;
    _userSeek = null;
    // The provider survives routes. Never reuse a previous route's source ID.
    final initialSourceSessionId = ++_sourceSessionSerial;
    _automaticPreparationSession = null;
    _sourceExtractions = null;
    _replaceAutomaticEpisodeStartup(null);
    _retireHealthProbeBatches();
    _cancelHlsMasterRequests();
    state = PlayerState(sourceSessionId: initialSourceSessionId);
    unawaited(_logSub?.cancel());
    _logSub = null;
    _logRedactor = PlaybackLogRedactor();
    _hasConfirmedPlaybackFrame = false;
    _manualSelectionPending = false;
    _revertMessage = null;
    // New item — reset session-scoped recovery flags.
    _forceSoftwareDecode = false;
    _isAppBackgrounded = false;
    _midPlaybackRetryCount = 0;
    _isReconnectingCurrentStream = false;
    _isRecoveringFromStall = false;
    _stallRecoveryGuardTimer?.cancel();
    _stallRecoveryGuardTimer = null;
    _midPlaybackRetryTimer?.cancel();
    _midPlaybackRetryTimer = null;
    _pausedAt = null;
    _wasNetworkOffline = false;
    _waitingForNetworkRecovery = false;
    _recoveryPositionMs = null;
    _midPlaybackErrorTimer?.cancel();
    _midPlaybackErrorTimer = null;
    _resetBufferWatchdog();
    _nextEpisodeOverlayLookup = null;
    _nextEpisodeWarmAttempt = null;
    _player = player;
    _clearVideoViewListeners();
    _videoViewController = videoViewController;
    _videoUrl = videoUrl;
    _episode = episode;
    final requestedProgressUrl = progressUrl?.trim() ?? '';
    final episodeProgressUrl = episode?.url.trim() ?? '';
    _progressUrl = requestedProgressUrl.isNotEmpty
        ? requestedProgressUrl
        : (episodeProgressUrl.isNotEmpty ? episodeProgressUrl : videoUrl);
    _lastKnownPlaybackPositionMs = 0;
    _lastKnownPlaybackDurationMs = 0;
    _recoveryPositionMs = null;
    _lastSavedPosition = Duration.zero;
    _pendingResumeSeekPosition = null;
    _isApplyingPendingResumeSeek = false;
    _pendingResumeSeekFuture = null;
    _hasMarkedWatched = false;
    _pendingContinueCheckpoint = null;
    ++_catalogGeneration;
    _resetSkipDuration();
    _resolvedMalId = null;
    _item = item;

    final imdbId =
        item.imdbId ?? item.syncData?['imdbId'] ?? item.syncData?['imdb_id'];
    final tmdbId = item.tmdbId;

    state = state.copyWith(
      // The header shows the series title; controls show the episode beneath it.
      playerTitle: item.title,
      episodes: item.episodes ?? const [],
      activeEpisodeUrl: _progressUrl,
      imdbId: imdbId,
      tmdbId: tmdbId,
    );
    _enterStartupPhase(kind: PlaybackUiPhaseKind.bootstrapping);

    _setupEventDrivenProgressSaving();
    _setupErrorListener();
    _setupDurationListener();
    _setupBufferingMonitor();
    _setupRateListener();
    _setupVideoViewListeners();
    _setupConnectivityListener();

    state = state.copyWith(
      isLive:
          _item.contentType == MultimediaContentType.livestream ||
          _isLiveStream(_videoUrl),
    );

    _isInitialized = true;
    _refreshEpisodeCatalog();
    _maybeFetchSkipSegments();

    final int openSessionId;
    if (selectedSource != null && !selectedSource.requiresResolution) {
      openSessionId = _beginSourceSession(resetAttempts: true);
      await _openStartupSource(selectedSource, openSessionId);
    } else {
      // Some picker entries are intermediate provider URLs. Preserve the
      // user's exact selection and let the provider resolve that one entry
      // inside the player, matching the existing episode-switch behavior.
      if (selectedSource?.requiresResolution ?? false) {
        _videoUrl = selectedSource!.url;
      }
      openSessionId = _beginSourceSession(resetAttempts: true);
      await _initStream(
        forceNewSourceSession: false,
        sourceResolution: sourceResolution,
        autoSelectEpisodeSource: autoSelectEpisodeSource,
      );
    }
    await _applyStartupSettings(openSessionId, player);
  }

  Future<void> _openStartupSource(StreamResult source, int session) {
    final streams = [source];
    state = state.copyWith(
      streams: streams,
      currentStreamIndex: 0,
      clearError: true,
    );
    _setSourceAttemptsFromStreams(streams);
    return _loadStreamAtIndex(0, sourceSessionId: session);
  }

  Future<void> _applyStartupSettings(int openSessionId, Player? player) async {
    if (!_isCurrentSourceSession(openSessionId) ||
        _automaticPreparationSession == openSessionId ||
        state.errorMessage != null ||
        !identical(_player, player) ||
        state.uiPhase.kind == PlaybackUiPhaseKind.error) {
      return;
    }
    await applySubtitleSettings();
    if (!_isCurrentSourceSession(openSessionId) ||
        !identical(_player, player)) {
      return;
    }

    // Restore the persisted default playback speed for this session.
    // Skipped at 1.0× (engine default — no-op) and on live streams (rate
    // changes on a live source are usually ignored / fight back).
    final settings = ref.read(playerSettingsProvider).asData?.value;
    final defaultSpeed = settings?.defaultPlaybackSpeed ?? 1.0;
    if (_preferredVodSpeed == null && defaultSpeed.isFinite) {
      _preferredVodSpeed = defaultSpeed;
      if (defaultSpeed != 1.0 && !state.isLive) {
        await setPlaybackSpeed(defaultSpeed);
      }
    }
  }

  void _refreshEpisodeCatalog() {
    if (_item.url.trim().isEmpty ||
        _item.provider == 'Local' ||
        _item.provider == 'Remote' ||
        _item.contentType == MultimediaContentType.livestream ||
        _item.contentType == MultimediaContentType.manga) {
      return;
    }
    final provider = _resolveProvider();
    if (provider == null) return;
    final generation = _catalogGeneration;
    final url = _item.url;
    var episodes = _item.episodes ?? const <Episode>[];
    // Continue Watching can pass just a provisional row for the active episode.
    // It isn't a catalogue. Keep valid cached rows visible during refresh.
    if (isSeries && episodes.every((row) => row.isResumeHint)) {
      state = state.copyWith(isEpisodeCatalogLoading: true);
    }
    final artwork = <String, ({String poster, Episode episode})>{};
    bool isCurrent() => !_isDisposed && generation == _catalogGeneration;

    void publish({Episode? resolvedHint, bool catalogLoaded = false}) {
      if (!isCurrent()) return;
      var updated = episodes;
      if (artwork.isNotEmpty) {
        for (var i = 0; i < episodes.length; i++) {
          final episode = episodes[i];
          final metadata = artwork[episode.url];
          if (metadata == null) continue;
          final projected = projectEpisodeArtwork(
            episode,
            metadata.episode,
            metadata.poster,
          );
          if (identical(projected, episode)) continue;
          if (identical(updated, episodes)) {
            updated = List.of(episodes, growable: false);
          }
          updated[i] = projected;
        }
      }
      if (!identical(updated, _item.episodes)) {
        _completedEpisodeLookup.clear();
        _item = _item.copyWith(episodes: updated);
      }
      // Reconcile the episode that is active now, never the one that started
      // this request or a same-number entry from a different dub/server.
      final active = resolvedHint ?? _episode;
      if (active == null) {
        final progressUrl = _currentProgressUrl;
        _episode = updated.firstWhereOrNull((row) => row.url == progressUrl);
      } else {
        final activeUrl = active.url;
        Episode? replacement;
        for (final row in updated) {
          if (row.runtimeType != active.runtimeType ||
              row.season != active.season ||
              row.episode != active.episode ||
              row.url != activeUrl) {
            continue;
          }
          if (row.dubStatus == active.dubStatus) {
            replacement = row;
            break;
          }
          if (active.dubStatus == DubStatus.none) replacement ??= row;
        }
        _episode = replacement ?? active;
      }
      // Item/episode equality omits artwork; an actual new list notifies
      // the drawer, but an unchanged metadata response has nothing to publish.
      if (!identical(updated, state.episodes) ||
          (catalogLoaded && state.isEpisodeCatalogLoading)) {
        state = state.copyWith(
          episodes: updated,
          isEpisodeCatalogLoading: catalogLoaded ? false : null,
        );
      }
    }

    Future<void> loadCatalog() async {
      try {
        final fetched = await provider.getEpisodes(url);
        if (!isCurrent() || fetched.isEmpty) return;
        Map<String, Episode>? saved;
        // A verified alias from Details remains until the same episode's
        // existing artwork response supersedes it. The plain catalog fetch
        // does not carry titles and must not blank one mid-playback.
        Map<(Type, String, int, int, DubStatus), String?>? visibleAliases;
        for (final episode in episodes) {
          final title = episode.aniZipEnglishTitle;
          if (title == null || episode.isResumeHint) continue;
          final aliases = visibleAliases ??= {};
          final key = (
            episode.runtimeType,
            episode.url,
            episode.season,
            episode.episode,
            episode.dubStatus,
          );
          aliases[key] = aliases.containsKey(key) ? null : title;
        }
        // Keep Episode equality and the edition dimension, but cache the
        // fields so repeated hash lookups do not reread each URL.
        final merged = <(Type, String, int, int, DubStatus), Episode>{};
        for (final episode in fetched) {
          final episodeUrl = episode.url;
          String? fallback;
          if (episode.posterUrl == null) {
            // A complete artwork response does not need a second map of the
            // saved catalogue. Keep cold/offline fallback behavior unchanged.
            final savedByUrl = saved ??= {
              for (final previous in episodes) previous.url: previous,
            };
            fallback = savedByUrl[episodeUrl]?.posterUrl;
          }
          // The provider already supplies an immutable episode object.
          // Only a missing poster needs a replacement.
          final key = (
            episode.runtimeType,
            episodeUrl,
            episode.season,
            episode.episode,
            episode.dubStatus,
          );
          final retainedTitle =
              episode.aniZipEnglishTitle ?? visibleAliases?[key];
          merged[key] =
              fallback == null && retainedTitle == episode.aniZipEnglishTitle
              ? episode
              : episode.copyWith(
                  posterUrl: fallback,
                  aniZipEnglishTitle: retainedTitle,
                );
        }
        // Keep saved editions that the server no longer lists. An untagged
        // history hint for a fetched episode is replaced by its catalog entry.
        Set<(Type, String, int, int)>? fetchedIdentities;
        Episode? resolvedHint;
        for (final episode in episodes) {
          final episodeUrl = episode.url;
          final key = (
            episode.runtimeType,
            episodeUrl,
            episode.season,
            episode.episode,
            episode.dubStatus,
          );
          if (episode.isResumeHint) {
            final row = resolvePlaybackHint(fetched, episode);
            if (row != null) {
              // A background response must not reverse an in-place switch.
              if (_episode?.isResumeHint == true &&
                  samePlaybackEpisode(_episode, episode)) {
                resolvedHint = row;
              }
              continue;
            }
          }
          if (episode.dubStatus == DubStatus.none &&
              !merged.containsKey(key) &&
              (fetchedIdentities ??= {
                for (final row in fetched)
                  (row.runtimeType, row.url, row.season, row.episode),
              }).contains((
                episode.runtimeType,
                episodeUrl,
                episode.season,
                episode.episode,
              ))) {
            continue;
          }
          merged.putIfAbsent(key, () => episode);
        }
        episodes = merged.values.toList(growable: false);
        publish(resolvedHint: resolvedHint, catalogLoaded: true);
      } catch (error) {
        if (kDebugMode) _debugPrint('Player catalog refresh skipped: $error');
      } finally {
        // Empty and failed responses keep the playable history row as fallback.
        // A stale request must not clear the new route's loading state.
        if (isCurrent() && state.isEpisodeCatalogLoading) {
          state = state.copyWith(isEpisodeCatalogLoading: false);
        }
      }
    }

    Future<void> loadArtwork() async {
      try {
        final metadata = await provider.getEpisodeMetadata(url);
        if (!isCurrent()) return;
        for (final episode in metadata) {
          final poster = episode.posterUrl?.trim() ?? '';
          if (episode.url.isNotEmpty && poster.isNotEmpty) {
            artwork[episode.url] = (poster: poster, episode: episode);
          }
        }
        if (artwork.isNotEmpty) publish();
      } catch (error) {
        if (kDebugMode) _debugPrint('Player artwork refresh skipped: $error');
      }
    }

    unawaited(loadCatalog());
    if (ref.read(animeDataSourceSettingsProvider).episodeImagesFromAniZip) {
      unawaited(loadArtwork());
    }
  }

  void _resetSkipDuration() {
    // Source failover changes the encode, even when its episode id is the
    // same. Never carry the previous file's native overlay into the next one.
    final previous = _skipBeforeNative;
    if (previous != null && state.skipSegments.isNotEmpty) {
      state = state.copyWith(skipSegments: previous);
    }
    _skipBeforeNative = null;
    _nativeIntroLookup = null;
    _skipDuration.cancel();
    _skipDuration = SkipDurationWait();
    ++_skipFetchGeneration;
    _skipSourceSession = null;
    _skipOpenDispatched = false;
    _skipLookupStarted = false;
    _skipVideoViewSource = null;
    _skipMediaKitReady = false;
    _skipMediaKitReset = false;
    _skipMediaKitEarlyDuration = null;
  }

  SkipDurationWait _armSkipDuration(
    int sourceSessionId, {
    String? videoViewSource,
  }) {
    // Automatic failover and reconnect can open another file within the same
    // source session. Its duration must not inherit the failed file's.
    if (_skipOpenDispatched) _resetSkipDuration();
    _skipSourceSession = sourceSessionId;
    _skipOpenDispatched = true;
    _skipVideoViewSource = videoViewSource;
    if (!_skipLookupStarted) _maybeFetchSkipSegments();
    return _skipDuration;
  }

  void _maybeFetchSkipSegments({bool actualDurationRefresh = false}) {
    // Downloaded episodes also use the cache and the normal lookup, including
    // when the embedded chapter markers are the only online-independent data.
    _skipLookupStarted = true;
    unawaited(
      _fetchAndLogSkipSegments(actualDurationRefresh: actualDurationRefresh),
    );
  }

  void _reportSkipDuration(int durationSec) {
    if (!_skipDuration.report(durationSec)) return;
    // A fallback lookup may still be in flight. It cannot overwrite this pass.
    ++_skipFetchGeneration;
    _maybeFetchSkipSegments(actualDurationRefresh: true);
  }

  void _onMediaKitSkipDuration(Duration duration) {
    if (_skipVideoViewSource != null ||
        !_skipOpenDispatched ||
        !_isCurrentSourceSession(_skipSourceSession!)) {
      return;
    }
    // media_kit.open resets the duration stream before loading the new file.
    // Don't adopt queued values from the previous file or a failed open.
    if (duration == Duration.zero) {
      _skipMediaKitReset = true;
      _skipMediaKitEarlyDuration = null;
      return;
    }
    if (!_skipMediaKitReset || duration.inSeconds <= 0) return;
    if (_skipMediaKitReady) {
      _reportSkipDuration(duration.inSeconds);
    } else {
      _skipMediaKitEarlyDuration = duration.inSeconds;
    }
  }

  Future<AnimeWitcherEpisodeIntro?>? _lookupNativeIntro(Episode episode) {
    if (AppUtils.isLocalFile(_videoUrl)) return null;
    final source = _resolveProvider();
    if (source is! AnimeWitcherNativeProvider ||
        (_item.provider != source.packageName &&
            _item.provider != source.name)) {
      return null; // No local/remote fallback provider, no cross-catalog ids.
    }
    return _nativeIntroLookup ??= source
        .getEpisodeIntro(episode.url)
        .catchError((Object _) => null);
  }

  /// Cache keys for the episode playing, offline-safe key first.
  List<String> _skipCacheKeys() {
    final keys = <String>[];
    final episode = _episode;
    if (episode != null && episode.url.trim().isNotEmpty) {
      keys.add(SkipSegmentCache.keyForEpisodeUrl(episode.url));
    }
    final malId = _resolvedMalId;
    if (malId != null && episode != null) {
      keys.add(
        SkipSegmentCache.keyForMal(
          malId,
          episode.episode > 0 ? episode.episode : 1,
        ),
      );
    }
    return keys;
  }

  /// Episode runtime in seconds as published by the catalog (`awDuration` or
  /// `MultimediaItem.duration` in minutes), or null when it isn't known.
  int? _catalogRuntimeSeconds() {
    final raw = _item.syncData?['awDuration']?.trim();
    final minutes = (raw == null ? null : int.tryParse(raw)) ?? _item.duration;
    if (minutes == null || minutes <= 0) return null;
    return minutes * 60;
  }

  Future<void> _hydrateItemMetadataForSkip(int skipGen) async {
    if (_item.url.trim().isEmpty) return;
    final provider = _resolveProvider();
    if (provider == null) return;
    try {
      final details = await provider
          .getDetails(_item.url)
          .timeout(const Duration(seconds: 4));
      if (_isDisposed || skipGen != _skipFetchGeneration) return;
      final mergedSync = <String, String>{
        ...?details.syncData,
        ...?_item.syncData,
      };
      _item = _item.copyWith(
        duration: _item.duration ?? details.duration,
        imdbId: _item.imdbId ?? details.imdbId,
        tags: (_item.tags?.isNotEmpty == true) ? _item.tags : details.tags,
        syncData: mergedSync.isEmpty ? null : mergedSync,
      );
      if (state.imdbId == null && (_item.imdbId?.isNotEmpty == true)) {
        state = state.copyWith(imdbId: _item.imdbId);
      }
    } catch (_) {}
  }

  Future<void> _fetchAndLogSkipSegments({
    required bool actualDurationRefresh,
  }) async {
    final episode = _episode;
    if (episode == null) return;
    final skipGen = _skipFetchGeneration;
    final durationWait = _skipDuration;
    bool isSkipCurrent() => !_isDisposed && skipGen == _skipFetchGeneration;
    Future<int?> lookupDuration() async =>
        await durationWait.wait() ??
        (isSkipCurrent() ? _catalogRuntimeSeconds() : null);
    if (state.isLive || _item.contentType == MultimediaContentType.livestream) {
      if (kDebugMode) {
        _debugPrint(
          'Skip Segments: Bypassed lookup (livestreams are not supported)',
        );
      }
      return;
    }

    // A single master switch for the whole feature — AniSkip and the legacy
    // sources all feed the same skip button, so one "off" means no lookups.
    final skipEnabled =
        ref
            .read(settingsRepositoryProvider)
            .getPlayerSetting<bool>(
              'player_skip_segments',
              defaultValue: true,
            ) ??
        true;
    if (!skipEnabled) {
      if (kDebugMode) {
        _debugPrint('Skip Segments: Disabled in settings.');
      }
      return;
    }

    final nativeIntro = _lookupNativeIntro(episode);
    var malId = MalIdResolver.parsePositiveId(
      _item.syncData?['malId'] ??
          _item.syncData?['mal_id'] ??
          _item.syncData?['awMalId'],
    );
    var aniListId = MalIdResolver.parsePositiveId(
      _item.syncData?['anilist'] ??
          _item.syncData?['anilistId'] ??
          _item.syncData?['anilist_id'],
    );
    var aniDbId = MalIdResolver.parsePositiveId(
      _item.syncData?['anidbId'] ?? _item.syncData?['anidb_id'],
    );

    // Anything resolved on a previous play (or when the episode was
    // downloaded) is on disk, so show it straight away. This is the only
    // path that works with no connection.
    final cache = ref.read(skipSegmentCacheProvider);
    if (!actualDurationRefresh) {
      final cached = cache.readAny(_skipCacheKeys());
      if (cached.isNotEmpty) {
        state = state.copyWith(skipSegments: cached);
        if (kDebugMode) {
          _debugPrint('Skip Segments: ${cached.length} restored from cache');
        }
      }
    }

    if (malId == null && aniListId == null && aniDbId == null) {
      await _hydrateItemMetadataForSkip(skipGen);
      if (!isSkipCurrent()) return;
      malId = MalIdResolver.parsePositiveId(
        _item.syncData?['malId'] ??
            _item.syncData?['mal_id'] ??
            _item.syncData?['awMalId'],
      );
      aniListId = MalIdResolver.parsePositiveId(
        _item.syncData?['anilist'] ??
            _item.syncData?['anilistId'] ??
            _item.syncData?['anilist_id'],
      );
      aniDbId = MalIdResolver.parsePositiveId(
        _item.syncData?['anidbId'] ?? _item.syncData?['anidb_id'],
      );
    }

    final hasNoIds =
        state.tmdbId == null &&
        state.imdbId == null &&
        malId == null &&
        aniListId == null &&
        aniDbId == null;

    // A title alone is still workable: AniSkip is keyed by MyAnimeList id,
    // and the title resolves to one through AniList. The catalog provider
    // identifies most anime by title only, so bailing here would disable
    // intro/credits skipping for nearly everything.
    if (hasNoIds && _item.title.trim().isEmpty && nativeIntro == null) {
      if (kDebugMode) {
        _debugPrint(
          'Skip Segments: Bypassed lookup (no IDs and no title available)',
        );
      }
      return;
    }

    if (kDebugMode) {
      _debugPrint('=============================================');
      _debugPrint('SKIP SEGMENTS (AniSkip/IntroDB/chapters)');
      _debugPrint(
        'ids: mal=$malId anidb=$aniDbId tmdb=${state.tmdbId} '
        'imdb=${state.imdbId} anilist=$aniListId',
      );
      _debugPrint('syncData keys: ${_item.syncData?.keys.toList()}');
    }

    // Each source keeps its own list; they are merged by priority at the end
    // so a lower-priority one can fill the episodes a better one has no data
    // for, without ever contradicting it.
    var introDbSegments = const <SkipSegment>[];
    var aniSkipSegments = const <SkipSegment>[];
    var chapterSegments = const <SkipSegment>[];
    final int season = episode.season > 0 ? episode.season : 1;
    final int episodeNum = episode.episode > 0 ? episode.episode : 1;

    final isMovie = _item.contentType == MultimediaContentType.movie;

    // 1. Fetch from IntroDB (for both Anime and Western TV Shows/Movies).
    // Runs under the master toggle: its own legacy flag had no UI, so it
    // could never be switched on.
    if (state.tmdbId != null || state.imdbId != null) {
      try {
        final introDb = ref.read(introDbServiceProvider);
        final segments = await introDb.getSkipSegments(
          tmdbId: state.tmdbId,
          imdbId: state.imdbId,
          season: isMovie ? null : season,
          episode: isMovie ? null : episodeNum,
        );
        if (!isSkipCurrent()) return;
        introDbSegments = segments;
        if (kDebugMode) {
          _debugPrint('IntroDB returned ${segments.length} segments:');
          for (final s in segments) {
            _debugPrint('  - ${s.type.name}: ${s.startTime} -> ${s.endTime}');
          }
        }
      } catch (e) {
        if (kDebugMode) _debugPrint('IntroDB error: $e');
      }
    } else {
      if (kDebugMode) {
        _debugPrint('IntroDB: Bypassed lookup (no TMDB/IMDb id available)');
      }
    }

    if (!isSkipCurrent()) return;

    // 2. Check if the media is anime or animated to run AnimeSkip logic.
    // A MyAnimeList/AniList/AniDB id or anime catalog provider is proof of anime.
    final isAnime =
        _item.contentType == MultimediaContentType.anime ||
        _item.provider == Anime3rbProvider.id ||
        _item.provider == WitanimeProvider.id ||
        malId != null ||
        aniListId != null ||
        aniDbId != null ||
        (_item.tags != null &&
            _item.tags!.any(
              (t) =>
                  t.toLowerCase() == 'anime' || t.toLowerCase() == 'animation',
            ));

    if (isAnime) {
      // 2a. AniSkip (api.aniskip.com) — keyless and MAL-keyed, so it is the
      // primary anime source. Its data is anime-specific, so it replaces
      // whatever IntroDB returned for the same episode.
      // When no direct MAL id came with the item, fall back to external ids
      // (AniList/AniDB via ani.zip) or title search.
      final resolvedMalId =
          malId ??
          await ref
              .read(malIdResolverProvider)
              .resolveForItem(
                syncData: _item.syncData,
                title: _item.title,
                alternativeTitles: [?_item.syncData?['awEnglishTitle']],
              );
      if (!isSkipCurrent()) return;
      if (kDebugMode && malId == null) {
        _debugPrint(
          'AniSkip: resolved MAL id $resolvedMalId for "${_item.title}"',
        );
      }
      // Recorded after the fallback, not before it: the catalog hands us a
      // title and no ids for most anime, so an id assigned before this line
      // was null exactly when the lookup had just succeeded — which left the
      // MAL-keyed segment cache and the IntroDB lookup below switched off
      // for every episode whose id came from its title.
      _resolvedMalId = resolvedMalId;

      if (resolvedMalId != null) {
        try {
          final durationSec = await lookupDuration();
          if (!isSkipCurrent()) return;
          if (kDebugMode) {
            _debugPrint(
              'AniSkip: querying mal=$resolvedMalId season=$season '
              'episode=$episodeNum durationSec=$durationSec',
            );
          }
          final aniSkip = ref.read(aniSkipServiceProvider);
          final segments = await aniSkip.getSkipSegments(
            malId: resolvedMalId,
            season: season,
            episode: episodeNum,
            duration: durationSec,
          );
          if (!isSkipCurrent()) return;
          aniSkipSegments = segments;
          if (kDebugMode) {
            _debugPrint('AniSkip returned ${segments.length} segments:');
            for (final s in segments) {
              _debugPrint('  - ${s.type.name}: ${s.startTime} -> ${s.endTime}');
            }
          }
        } catch (e) {
          if (kDebugMode) _debugPrint('AniSkip error: $e');
        }
      } else {
        if (kDebugMode) {
          _debugPrint(
            'AniSkip: Bypassed lookup (no MyAnimeList id could be resolved)',
          );
        }
      }

      if (!isSkipCurrent()) return;

      // 2b. IntroDB, reached through exact local AniMap IDs or the ani.zip
      // fallback for the MyAnimeList work. It is separate from AniSkip — where
      // AniSkip waits for a viewer to submit an episode, this one carries
      // the licensed catalogue — and anime never reached it before, because
      // no anime source hands out a TMDB or IMDb id.
      if (introDbSegments.isEmpty && resolvedMalId != null) {
        try {
          final ids = await ref
              .read(animeIdMappingsProvider)
              .byMalId(
                resolvedMalId,
                aniListId: aniListId,
                isMovie: isMovie,
              );
          if (!isSkipCurrent()) return;
          if (ids != null && (ids.imdbId != null || ids.tmdbId != null)) {
            final durationSec = await lookupDuration();
            if (!isSkipCurrent()) return;
            introDbSegments = await ref
                .read(introDbServiceProvider)
                .getSkipSegments(
                  imdbId: ids.imdbId,
                  tmdbId: ids.tmdbId,
                  season: isMovie ? null : season,
                  episode: isMovie ? null : episodeNum,
                  duration: durationSec,
                );
            if (!isSkipCurrent()) return;
            if (kDebugMode) {
              _debugPrint(
                'IntroDB via catalog mapping ($ids) returned '
                '${introDbSegments.length} segments',
              );
            }
          }
        } catch (e) {
          if (kDebugMode) _debugPrint('IntroDB via catalog mapping error: $e');
        }
      }
    } else {
      if (kDebugMode) {
        _debugPrint('AniSkip: Bypassed lookup (media is not anime/animated)');
      }
    }
    // 3. The file's own chapter markers. Per-file data, so it covers the
    // episodes no crowd-sourced service has, and it costs no network call.
    final chapterBoundaries = nativeIntro == null ? null : <double>[];
    final durationSec = await lookupDuration();
    if (!isSkipCurrent()) return;
    try {
      // A pending open can still expose the previous file's chapter list.
      // After open returns, media_kit has unloaded that file, even if the new
      // file hasn't reported a duration.
      if (_skipMediaKitReady && _player != null) {
        chapterSegments = await ChapterSkipSource.read(
          _player!,
          durationSec: durationSec?.toDouble(),
          chapterBoundaries: chapterBoundaries,
        );
      }
      if (!isSkipCurrent()) return;
      if (kDebugMode) {
        _debugPrint('Chapters returned ${chapterSegments.length} segments:');
        for (final s in chapterSegments) {
          _debugPrint('  - ${s.type.name}: ${s.startTime} -> ${s.endTime}');
        }
      }
    } catch (e) {
      if (kDebugMode) _debugPrint('Chapters error: $e');
    }

    // Best source first. Anything overlapping a segment an earlier source
    // already supplied is dropped, so the later ones only fill gaps.
    // viewer's own marks outrank every database.
    final merged = SkipSegment.merge(<List<SkipSegment>>[
      aniSkipSegments,
      introDbSegments,
      chapterSegments,
    ], durationSec: durationSec?.toDouble());

    if (kDebugMode) {
      _debugPrint('Merged ${merged.length} skip segments:');
      for (final s in merged) {
        _debugPrint('  - ${s.type.name}: ${s.startTime} -> ${s.endTime}');
      }
      _debugPrint('=============================================');
    }

    if (!isSkipCurrent()) return;
    if (merged.isNotEmpty) {
      state = state.copyWith(skipSegments: merged);
      // Only portable sources go to the offline/MAL cache; a native
      // opening is scoped to the exact episode document and current file.
      unawaited(cache.write(_skipCacheKeys(), merged));
    }
    if (nativeIntro == null) return;
    final raw = await nativeIntro;
    if (!isSkipCurrent() || raw == null) return;
    // Unlike AniSkip's catalog fallback, only a measured duration for THIS
    // engine/open can certify a native range. SkipDurationWait already
    // invalidates stale reads on episode/engine/source changes.
    final fileDuration = await durationWait.wait();
    if (!isSkipCurrent() || fileDuration == null) return;
    final fallback = state.skipSegments;
    final withNative = withNativeEpisodeOpening(
      intro: raw,
      fileDurationSec: fileDuration,
      fallback: fallback,
      chapterBoundaries: chapterBoundaries ?? const [],
      freshOpenings: [...aniSkipSegments, ...chapterSegments],
    );
    if (!identical(withNative, fallback)) {
      _skipBeforeNative = fallback;
      state = state.copyWith(skipSegments: withNative);
    }
  }

  // A route keeps both decoders alive. Event authority switches at open
  // dispatch, not when the future returns: media_kit can publish its first
  // frame during open, while video_view can still send a delayed close.
  int _rendererOpen = 0;
  bool? _openingVideoView;
  bool get _videoViewOwnsEvents => _openingVideoView ?? state.useExoPlayer;

  bool _acceptMediaEvents(Player player) =>
      !_isDisposed &&
      !_awaitingEpisodeMedia &&
      identical(_player, player) &&
      !_videoViewOwnsEvents;

  final _videoViewListenerCancels = <VoidCallback>[];

  void _clearVideoViewListeners() {
    for (final cancel in _videoViewListenerCancels) {
      cancel();
    }
    _videoViewListenerCancels.clear();
  }

  void _setupVideoViewListeners() {
    final controller = _videoViewController;
    if (controller == null) return;

    void listen(Listenable source, VoidCallback callback) {
      final metadata = identical(source, controller.mediaInfo);
      void accepted() {
        if (_isDisposed ||
            _awaitingEpisodeMedia ||
            !identical(_videoViewController, controller) ||
            (!metadata && !_videoViewOwnsEvents)) {
          return;
        }
        callback();
      }

      source.addListener(accepted);
      _videoViewListenerCancels.add(() => source.removeListener(accepted));
    }

    listen(controller.mediaInfo, () {
      final info = controller.mediaInfo.value;
      if (info != null) {
        // A secondary renderer can confirm a provisional live URL as VOD,
        // but metadata for its previous channel has no authority here.
        if (!_videoViewOwnsEvents &&
            (info.source.isEmpty || info.source != state.currentStream?.url)) {
          return;
        }
        final detectedIsLive =
            _item.contentType == MultimediaContentType.livestream
            ? true
            : info.isLive;
        final changedKind = detectedIsLive != state.isLive;
        if (info.isSeekable != state.isSeekable || changedKind) {
          state = state.copyWith(
            isSeekable: info.isSeekable,
            isLive: detectedIsLive,
          );
          if (changedKind) {
            _syncPlaybackRate(rendererChanged: state.useExoPlayer);
          }
        }

        if (!_hasConfirmedPlaybackFrame &&
            (info.duration > 0 || info.isLive) &&
            state.uiPhase.kind == PlaybackUiPhaseKind.openingSource) {
          _enterStartupPhase(kind: PlaybackUiPhaseKind.bufferingInitial);
        }

        // Re-enable next-episode detection once ExoPlayer reports a confirmed
        // non-zero duration (mirrors the media_kit _setupDurationListener fix).
        if ((info.duration > 0 || info.isLive) &&
            _suppressNextEpisodeDetection) {
          _suppressNextEpisodeDetection = false;
        }
        if (_skipVideoViewSource == info.source &&
            _isCurrentSourceSession(_skipSourceSession!)) {
          _reportSkipDuration(info.duration ~/ 1000);
        }
      }
    });

    listen(controller.loading, () => _rendererBuffering(controller.loading.value));

    listen(controller.error, () {
      final error = controller.error.value;
      if (error != null) {
        if (_isReconnectingCurrentStream || _isRecoveringFromStall) return;
        if (kDebugMode) _debugPrint("VideoView Player Error: $error");
        if (_isAppBackgrounded) {
          if (kDebugMode) {
            _debugPrint(
              "VideoView: Ignoring transient error while backgrounded.",
            );
          }
          return;
        }
        if (!_hasConfirmedPlaybackFrame) {
          // Error before playback confirmed — try next source.
          _markSourceAttempt(
            state.currentStreamIndex,
            SourceAttemptStatus.failed,
          );
          if (_manualSelectionPending) {
            _manualSelectionPending = false;
            _revertToPreviousStream(
              _playerText(
                english: 'Source unavailable. Returning to the previous one.',
                arabic: 'تعذّر تشغيل المصدر. جارٍ الرجوع للسابق.',
              ),
            );
          } else {
            unawaited(_retryNextStream(sourceSessionId: state.sourceSessionId));
          }
        } else {
          // Error during active playback.
          if (state.isLive && state.currentStream != null) {
            if (_isRecoveringFromStall) return; // already reconnecting
            if (kDebugMode) {
              _debugPrint(
                "VideoView live stream error. Triggering reconnect...",
              );
            }
            _enterRuntimePhase(kind: PlaybackUiPhaseKind.reconnectingLive);
            _beginStallRecovery(
              perform: _changeStream(state.currentStream!, resetPosition: true),
            );
            return;
          }
          if (_isReconnectingCurrentStream) return;
          if (state.currentStream != null) {
            _observeMidPlaybackError();
            return;
          }
          _markSourceAttempt(
            state.currentStreamIndex,
            SourceAttemptStatus.failed,
          );
          _revertMessage = _playerText(
            english: 'Source stopped. Trying the next one…',
            arabic: 'توقف المصدر. جارٍ تجربة المصدر التالي…',
          );
          unawaited(_retryNextStream(sourceSessionId: state.sourceSessionId));
        }
      }
    });

    listen(controller.playbackState, () {
      if (controller.playbackState.value !=
          VideoControllerPlaybackState.playing) {
        _rendererPaused();
      }
    });

    listen(controller.finishedTimes, () {
      if (controller.finishedTimes.value > 0) _rendererFinished();
    });

    listen(controller.position, () {
      final posMs = controller.position.value;
      final durationMs = controller.mediaInfo.value?.duration ?? 0;
      if (posMs > 0) _lastKnownPlaybackPositionMs = posMs;
      if (durationMs >= 30000) _lastKnownPlaybackDurationMs = durationMs;

      _maybeConfirmPlaybackStarted(posMs);

      if ((_midPlaybackRetryCount > 0 ||
              _waitingForNetworkRecovery ||
              _recoveryPositionMs != null) &&
          !_isReconnectingCurrentStream &&
          posMs > (_recoveryPositionMs ?? 0) &&
          controller.playbackState.value ==
              VideoControllerPlaybackState.playing) {
        _midPlaybackRetryCount = 0;
        _recoveryPositionMs = null;
        _waitingForNetworkRecovery = false;
        _midPlaybackRetryTimer?.cancel();
        _midPlaybackRetryTimer = null;
      }

      if (durationMs == 0) return;

      final currentPct = posMs / durationMs;
      final lastPct = _lastSavedPosition.inMilliseconds / durationMs;

      if ((currentPct - lastPct).abs() >= _saveThresholdPercent) {
        saveProgress();
        _lastSavedPosition = Duration(milliseconds: posMs);
      }

      _updateNextEpisodeOverlay(durationMs - posMs);
    });
  }

  // Both playback engines trigger the same card in the final 15 seconds.
  void _updateNextEpisodeOverlay(int remainingMs) {
    if (_suppressNextEpisodeDetection ||
        (_item.contentType != MultimediaContentType.series &&
            _item.contentType != MultimediaContentType.anime)) {
      return;
    }
    if (remainingMs > 15000) {
      // A rewind can bring the viewer back to the end after the warm cache
      // expires. Re-arm outside the window, but ignore small clock jitter.
      if (remainingMs > 16000) _nextEpisodeWarmAttempt = null;
      if (state.showNextEpisodeOverlay && !_isNextEpisodeOverlayForced) {
        state = state.copyWith(showNextEpisodeOverlay: false);
      }
      return;
    }
    final next = _episodeAfterCurrentForOverlay();
    if (next == null) return;
    if (!_userDismissedOverlay && !state.showNextEpisodeOverlay) {
      _showNextEpisodeOverlay(next, description: next.description);
    }
    // Always warm after publishing the card, never before.
    _warmNextEpisodeSources(next);
    _isNextEpisodeOverlayForced = true;
  }

  Episode? _episodeAfterCurrentForOverlay() {
    final episodes = _item.episodes;
    final previous = _nextEpisodeOverlayLookup;
    if (previous != null &&
        identical(previous.episodes, episodes) &&
        identical(previous.episode, _episode) &&
        previous.videoUrl == _videoUrl) {
      return previous.next;
    }

    // Episode catalog updates replace the list. A normal clock tick does
    // not change the lookup, including when the current episode is last.
    final active = currentEpisode;
    final next = episodeAtOffsetInVariant(
      episodes,
      currentUrl: active?.url ?? _videoUrl,
      currentEpisode: active,
      variant: isSeries ? active?.dubStatus ?? DubStatus.none : DubStatus.none,
    );
    _nextEpisodeOverlayLookup = (
      episodes: episodes,
      episode: _episode,
      videoUrl: _videoUrl,
      next: next,
    );
    return next;
  }

  void _showNextEpisodeOverlay(Episode next, {String? description}) {
    state = state.copyWith(
      showNextEpisodeOverlay: true,
      nextEpisodeTitle: next.name,
      nextEpisodeAniZipEnglishTitle: next.aniZipEnglishTitle,
      nextEpisodePosterUrl: _episodeArtwork(next),
      nextEpisodeRating: next.rating,
      nextEpisodeNumber: next.episode,
      nextEpisodeSeason: next.season,
      nextEpisodeRuntime: next.runtime,
      nextEpisodeDescription: description,
      nextEpisodeIsFinal: next.isFinal,
      nextEpisodeServerName: next.serverName,
    );
  }

  void forceNextEpisodeOverlay() {
    if (_userDismissedOverlay ||
        (_item.contentType != MultimediaContentType.series &&
            _item.contentType != MultimediaContentType.anime)) {
      return;
    }
    final next = _episodeAfterCurrentForOverlay();
    if (next != null) {
      _isNextEpisodeOverlayForced = true;
      _showNextEpisodeOverlay(next);
    }
  }

  void _setupRateListener() {
    _rateSub?.cancel();
    final player = _player;
    if (player == null) {
      _rateSub = null;
      return;
    }
    _rateSub = player.stream.rate.listen(
      (rate) {
        if (_isDisposed ||
            !identical(_player, player) ||
            !state.supportsPlaybackSpeed ||
            state.useExoPlayer ||
            (_rateBatch?.matches(state) ?? false) ||
            !rate.isFinite ||
            rate < state.minSupportedPlaybackSpeed ||
            rate > state.maxPlaybackSpeed) {
          return;
        }
        _publishPlaybackSpeed(rate);
      },
      onError: (Object _) {
        // A missing telemetry event must not interrupt later speed updates.
      },
    );
  }

  void _publishPlaybackSpeed(double rate) {
    // The engine often echoes a user rate change before setRate completes.
    // Avoid publishing a second full state snapshot for the same speed.
    if (state.playbackSpeed != rate) {
      state = state.copyWith(playbackSpeed: rate);
    }
  }

  void _setupDurationListener() {
    _durationSub?.cancel();
    final player = _player;
    if (player == null) {
      _durationSub = null;
      return;
    }
    _durationSub = player.stream.duration.listen((duration) {
      if (!_acceptMediaEvents(player)) return;
      _onMediaKitSkipDuration(duration);
      if (duration.inMilliseconds >= 30000) {
        _lastKnownPlaybackDurationMs = duration.inMilliseconds;
      }
      if (duration > Duration.zero) {
        if (_pendingResumeSeekPosition != null) {
          unawaited(_flushPendingResumeSeek());
        }
        // Safe point to re-enable next-episode detection: the new episode's
        // duration is now confirmed, so remaining-time calculations are valid.
        if (_suppressNextEpisodeDetection) {
          _suppressNextEpisodeDetection = false;
        }
      }
    });
  }

  void _setupBufferingMonitor() {
    _bufferingSub?.cancel();
    final player = _player;
    if (player == null) {
      _bufferingSub = null;
      return;
    }
    _bufferingSub = player.stream.buffering.listen((buffering) {
      if (_acceptMediaEvents(player)) _rendererBuffering(buffering);
    });
  }

  void _cancelBufferOverlayTimers({bool clearReport = true}) {
    if (clearReport) _lastBufferingReport = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _bufferingHideTimer?.cancel();
    _bufferingHideTimer = null;
  }

  void _rendererBuffering(bool buffering) {
    // A resume/background transition can reset the watchdog independently
    // of decoder events. Keep its recovery bookkeeping authoritative even
    // when the overlay already handled this particular buffering signal.
    _onBufferingChanged(buffering);
    final confirmed = _hasConfirmedPlaybackFrame;
    final report = (
      source: state.sourceSessionId,
      opening: _rendererOpen,
      buffering: buffering,
      videoView: _videoViewOwnsEvents,
      confirmed: buffering && confirmed,
    );
    final repeated = _lastBufferingReport == report;
    if (repeated) {
      if (buffering) {
        final showing = confirmed
            ? PlaybackUiPhaseKind.bufferingRuntime
            : PlaybackUiPhaseKind.bufferingInitial;
        if (_stallTimer != null || state.uiPhase.kind == showing) return;
      } else if (_bufferingHideTimer != null ||
          !confirmed ||
          state.uiPhase.kind != PlaybackUiPhaseKind.bufferingRuntime) {
        return;
      }
    }
    _cancelBufferOverlayTimers();
    _lastBufferingReport = report;
    if (buffering) {
      // A repeated true flag is still one depletion, not another stall.
      // Counting it twice would double VOD demuxer buffering unnecessarily.
      if (!repeated) _handleBufferStall();
      // Ignore short stalls and debounce the end to avoid overlay flicker.
      _stallTimer = Timer(const Duration(milliseconds: 400), () {
        _stallTimer = null;
        if (_hasConfirmedPlaybackFrame) {
          _enterRuntimePhase(kind: PlaybackUiPhaseKind.bufferingRuntime);
        } else {
          _enterStartupPhase(kind: PlaybackUiPhaseKind.bufferingInitial);
        }
      });
    } else if (_hasConfirmedPlaybackFrame &&
        state.uiPhase.kind == PlaybackUiPhaseKind.bufferingRuntime) {
      _bufferingHideTimer = Timer(const Duration(milliseconds: 200), () {
        _bufferingHideTimer = null;
        if (state.uiPhase.kind == PlaybackUiPhaseKind.bufferingRuntime) {
          _setIdlePhase();
        }
      });
    }
  }

  void _rendererPaused() {
    saveProgress();
    // A deliberate pause is not a playback stall. The subsequent seek/play
    // can arm a new timer. Only a position/frame signal confirms startup.
    // Keep the last report so resuming while the same buffer remains empty
    // does not mistake the existing depletion for a second one.
    _cancelBufferOverlayTimers(clearReport: false);
    if (state.uiPhase.kind == PlaybackUiPhaseKind.bufferingRuntime) {
      _setIdlePhase();
    }
  }

  void _rendererFinished() {
    final live =
        _item.contentType == MultimediaContentType.livestream ||
        _isLiveStream(_videoUrl);
    final stream = state.currentStream;
    if (!live || stream == null) return;
    _enterRuntimePhase(kind: PlaybackUiPhaseKind.reconnectingLive);
    unawaited(_changeStream(stream, resetPosition: true));
  }

  /// Current playback position regardless of which backend is in use.
  Duration get _currentPosition => _videoViewOwnsEvents
      ? Duration(milliseconds: _videoViewController?.position.value ?? 0)
      : (_player?.state.position ?? Duration.zero);

  bool get _backendIsBuffering => _videoViewOwnsEvents
      ? (_videoViewController?.loading.value ?? false)
      : (_player?.state.buffering ?? false);

  /// Called whenever the backend flips its buffering flag.
  void _onBufferingChanged(bool isBuffering) {
    if (!isBuffering) {
      _resetBufferWatchdog();
      return;
    }
    // The catalogue's explicit live type cannot turn into VOD within this
    // item. Live reconnect already owns it, so do not schedule VOD recovery.
    // A URL/backend live guess can change mid-buffer; keep its original phase.
    if (_item.contentType == MultimediaContentType.livestream) return;
    _bufferingSince ??= DateTime.now();
    _bufferingStartPosition ??= _currentPosition;
    _bufferWatchdogTimer ??= Timer.periodic(
      const Duration(seconds: 3),
      (_) => _checkBufferWatchdog(),
    );
  }

  /// Escalating recovery for seeks that land outside the cache and spin.
  ///
  /// 12 s → re-issue the seek and kick play.
  /// 25 s → re-open the same source at the same position.
  /// 45 s → fail over to the next source.
  void _checkBufferWatchdog() {
    final since = _bufferingSince;
    if (since == null) return;
    if (!_hasConfirmedPlaybackFrame) return; // startup has its own handling
    if (state.isLive) return; // live reconnect is handled elsewhere
    if (_isRecoveringFromStall || _isReconnectingCurrentStream) return;
    if ((_isAppBackgrounded && !_isInPip) || _pausedAt != null) return;

    final position = _currentPosition;
    final startedAt = _bufferingStartPosition;
    if (startedAt != null &&
        (position - startedAt).abs() > const Duration(seconds: 1)) {
      // Playback moved on its own — treat this as a fresh buffering window.
      _bufferingSince = DateTime.now();
      _bufferingStartPosition = position;
      _bufferRecoveryStage = 0;
      return;
    }

    final stuckFor = DateTime.now().difference(since);
    if (_bufferRecoveryStage == 0 &&
        stuckFor >= PlaybackRecoveryPolicy.bufferNudgeAfter) {
      _bufferRecoveryStage = 1;
      if (kDebugMode) {
        _debugPrint('Watchdog: buffering 12s — re-issuing seek to $position');
      }
      final sourceSessionId = state.sourceSessionId;
      unawaited(() async {
        await _safeSeekTo(position.inMilliseconds);
        if (!_isCurrentSourceSession(sourceSessionId) ||
            _pausedAt != null ||
            (_isAppBackgrounded && !_isInPip)) {
          return;
        }
        await play(forRecovery: true);
      }());
      return;
    }

    if (_bufferRecoveryStage == 1 &&
        stuckFor >= PlaybackRecoveryPolicy.reopenSourceAfter) {
      _bufferRecoveryStage = 2;
      final current = state.currentStream;
      if (current == null) return;
      if (kDebugMode) {
        _debugPrint('Watchdog: buffering 25s — reopening source at $position');
      }
      _enterRuntimePhase(kind: PlaybackUiPhaseKind.bufferingRuntime);
      // Use the serialized reconnect path, including strict position restore.
      unawaited(_triggerMidPlaybackReconnect());
      return;
    }

    if (_bufferRecoveryStage == 2 &&
        stuckFor >= PlaybackRecoveryPolicy.failoverSourceAfter) {
      _bufferRecoveryStage = 3;
      if (kDebugMode) {
        _debugPrint('Watchdog: buffering 45s — moving to the next source');
      }
      _resetBufferWatchdog();
      _resetMidPlaybackReconnect();
      _revertMessage = _playerText(
        english: 'Source stalled after seeking. Trying the next one…',
        arabic: 'توقف المصدر بعد التقديم. جارٍ تجربة التالي…',
      );
      unawaited(_retryNextStream(sourceSessionId: state.sourceSessionId));
    }
  }

  void _handleBufferStall() {
    if (!_hasConfirmedPlaybackFrame) {
      return; // ignore stalls during source health check
    }
    if (_isLiveStream(_videoUrl)) return;

    final now = DateTime.now();
    final previous = _latestBufferDepletionTime;
    // We only need to know whether any earlier stall is in the window.
    // Keep the latest timestamp, including when the wall clock moved back.
    if (previous == null || now.isAfter(previous)) {
      _latestBufferDepletionTime = now;
    }

    if (!state.isAdaptiveBufferingActive &&
        previous != null &&
        now.difference(previous) <= const Duration(seconds: 60)) {
      if (kDebugMode) {
        _debugPrint(
          "Multiple buffer stalls detected. Activating adaptive buffering.",
        );
      }
      state = state.copyWith(isAdaptiveBufferingActive: true);

      // Re-apply properties with aggressive buffering
      final player = _player;
      if (player != null && player.platform is NativePlayer) {
        final settings = ref.read(playerSettingsProvider).asData?.value;
        final readahead = (settings?.readaheadSeconds ?? 180) * 2;
        final native = player.platform as NativePlayer;
        // Double the readahead and cache for VOD if stalled
        if (player.state.duration > Duration.zero) {
          native.setProperty('demuxer-readahead-secs', '$readahead');
          native.setProperty('cache-secs', '$readahead');
        }
      }
    }
  }

  void _setupErrorListener() {
    // Record the last real audio track so we know which one failed when the
    // error fires (mpv resets state.track.audio to "no" before the error
    // event propagates, making state.track.audio unreliable at error time).
    _trackSub?.cancel();
    _errorSub?.cancel();
    final player = _player;
    if (player == null) {
      _trackSub = null;
      _errorSub = null;
      return;
    }
    _trackSub = player.stream.track.listen((track) {
      if (!_acceptMediaEvents(player)) return;
      final id = track.audio.id;
      if (id != 'no' && id != 'auto') {
        _lastKnownAudioTrackId = id;
      }
      _autoSubtitleOnTrack?.call();
    });

    _errorSub = player.stream.error.listen((error) {
      if (!_acceptMediaEvents(player)) return;
      if (_isReconnectingCurrentStream || _isRecoveringFromStall) return;
      if (kDebugMode) _debugPrint("Player Error: $error");
      final errLower = error.toLowerCase();
      if (errLower.contains('abort')) return;

      final isAudioDecodeError = errLower.contains('decoding audio');

      // Video decode errors (h264 hardware-accelerator failures, PPS/SPS state
      // loss after an audio track switch) are transient during active playback:
      // the decoder self-heals on the next keyframe. Restarting the entire
      // source would be far worse than letting the stall watchdog handle a
      // truly broken stream (position stuck for 5 s → watchdog calls play()).
      final isVideoDecodeError = errLower.contains('decoding video');
      if (isVideoDecodeError &&
          !state.isLive &&
          _hasConfirmedPlaybackFrame &&
          player.state.position > Duration.zero) {
        if (kDebugMode) {
          _debugPrint(
            '[Player] Ignoring transient video decode error during confirmed playback.',
          );
        }
        return;
      }

      // HE-AAC (AAC+SBR) streams trigger "Error decoding audio" because
      // FFmpeg initializes the codec in AAC-LC mode and then encounters SBR
      // extension data. Rather than switching the whole source, try each
      // audio rendition in turn — the next track is typically stereo AAC-LC
      // and decodes correctly (matches what the user gets by manually
      // switching the audio track in the UI).
      //
      // mpv resets state.track.audio to the "no" sentinel before the error
      // event fires, so we use _lastKnownAudioTrackId (recorded via
      // stream.track above) to identify which track actually failed.
      if (isAudioDecodeError && !state.isLive) {
        // Debounce: ignore duplicate errors within 500 ms.
        final now = DateTime.now();
        if (_audioFailoverLastTime != null &&
            now.difference(_audioFailoverLastTime!) <
                const Duration(milliseconds: 500)) {
          return;
        }
        _audioFailoverLastTime = now;

        final lastFailed = _lastKnownAudioTrackId;
        if (lastFailed != null) _failedAudioTrackIds.add(lastFailed);
        // Before the first track event, assume the first real rendition failed.
        // In the same scan, remember the first Off entry for exhaustion and
        // stop at the earliest remaining rendition in backend order.
        var markFirstAsFailed = lastFailed == null;
        AudioTrack? nextTrack;
        AudioTrack? noTrack;
        for (final track in player.state.tracks.audio) {
          final id = track.id;
          if (id == 'no') {
            noTrack ??= track;
          } else if (id != 'auto') {
            if (markFirstAsFailed) {
              _failedAudioTrackIds.add(id);
              markFirstAsFailed = false;
            } else if (!_failedAudioTrackIds.contains(id)) {
              nextTrack = track;
              break;
            }
          }
        }
        if (nextTrack != null) {
          if (kDebugMode) {
            _debugPrint(
              '[Player] Audio decode error on track $_lastKnownAudioTrackId'
              ' — trying next: ${nextTrack.id} (${nextTrack.language})',
            );
          }
          _lastKnownAudioTrackId = nextTrack.id;
          player.setAudioTrack(nextTrack).catchError((_) {});
          return;
        }
        // All audio tracks exhausted. Disable audio rather than restarting
        // the entire source — video was playing correctly and a restart would
        // lose the playback position and show a spinner for no benefit.
        if (kDebugMode) {
          _debugPrint(
            '[Player] All audio tracks failed — disabling audio to preserve video playback.',
          );
        }
        if (noTrack != null) {
          player.setAudioTrack(noTrack).catchError((_) {});
        }
        return;
      }

      if (!_hasConfirmedPlaybackFrame) {
        // RC1: a source that fails to produce its first frame with a
        // decode/codec/hardware error is usually the hardware decoder
        // choking (FireTV MediaCodec rejecting a profile the phone
        // accepts). Before burning through every source, flip to software
        // decoding once and retry the SAME source. If it still fails,
        // _forceSoftwareDecode is already set so we fall through to the
        // next source.
        final looksLikeDecodeFailure =
            errLower.contains('decod') ||
            errLower.contains('codec') ||
            errLower.contains('hwdec') ||
            errLower.contains('hardware') ||
            errLower.contains('mediacodec') ||
            errLower.contains('vo ') ||
            errLower.contains('video output');
        if (looksLikeDecodeFailure &&
            !_forceSoftwareDecode &&
            state.currentStream != null) {
          _forceSoftwareDecode = true;
          if (kDebugMode) {
            _debugPrint(
              '[Player] Decode/HW error before first frame — retrying '
              'current source with software decoding.',
            );
          }
          unawaited(_changeStream(state.currentStream!, resetPosition: true));
          return;
        }

        // Error before playback confirmed — try next source.
        _markSourceAttempt(
          state.currentStreamIndex,
          SourceAttemptStatus.failed,
        );
        if (_manualSelectionPending) {
          _manualSelectionPending = false;
          _revertToPreviousStream(
            _playerText(
              english: 'Selected source failed. Reverting...',
              arabic: 'فشل المصدر المحدد. جارٍ الرجوع...',
            ),
          );
        } else {
          _retryNextStream(sourceSessionId: state.sourceSessionId);
        }
      } else {
        // Error during active playback.
        if (_isAppBackgrounded) {
          if (kDebugMode) {
            _debugPrint(
              '[Player] Ignoring transient error while backgrounded.',
            );
          }
          return;
        }
        if (state.isLive && state.currentStream != null) {
          if (_isRecoveringFromStall) return; // watchdog already reconnecting
          if (kDebugMode) {
            _debugPrint("Live stream error. Triggering reconnect...");
          }
          _enterRuntimePhase(kind: PlaybackUiPhaseKind.reconnectingLive);
          _beginStallRecovery(
            perform: _changeStream(state.currentStream!, resetPosition: true),
          );
          return;
        }
        // During active playback, seamlessly reconnect/refresh the same source
        // up to 3 times before considering failover to a different source.
        if (_isReconnectingCurrentStream) return;
        if (state.currentStream != null) {
          if (kDebugMode) {
            _debugPrint(
              '[Player] Mid-playback error — requesting seamless reconnect '
              '($_midPlaybackRetryCount/${PlaybackRecoveryPolicy.maxMidPlaybackRetries}).',
            );
          }
          _observeMidPlaybackError();
          return;
        }

        _markSourceAttempt(
          state.currentStreamIndex,
          SourceAttemptStatus.failed,
        );
        _revertMessage = _playerText(
          english: 'Source stopped. Trying the next one…',
          arabic: 'توقف المصدر. جارٍ تجربة المصدر التالي…',
        );
        _retryNextStream(sourceSessionId: state.sourceSessionId);
      }
    });
  }

  // Native error events include recoverable log messages, not only terminal
  // source failures. Give the engine a chance to keep moving before reopening.
  void _observeMidPlaybackError() {
    if (_isDisposed ||
        _isReconnectingCurrentStream ||
        (_isAppBackgrounded && !_isInPip) ||
        _pausedAt != null ||
        _midPlaybackErrorTimer != null) {
      return;
    }
    final session = state.sourceSessionId;
    final stream = state.currentStream;
    final position = _currentPosition;
    _midPlaybackErrorTimer = Timer(const Duration(seconds: 2), () {
      _midPlaybackErrorTimer = null;
      if (!_isCurrentSourceSession(session) ||
          !identical(stream, state.currentStream) ||
          (_isAppBackgrounded && !_isInPip) ||
          _pausedAt != null ||
          (_currentPosition > Duration.zero && _currentPosition != position)) {
        return;
      }
      _requestMidPlaybackReconnect();
    });
  }

  void _setupConnectivityListener() {
    _connectivitySub?.cancel();
    // connectivity_plus_tizen is omitted because it reports unreliable status.
    if (PlatformCapabilities.current.isTizen) {
      _connectivitySub = null;
      return;
    }
    try {
      _connectivitySub = Connectivity().onConnectivityChanged.listen(
        (results) {
          final isConnected = results.any((r) => r != ConnectivityResult.none);
          final wasOffline = _wasNetworkOffline;
          final restored = wasOffline && isConnected;
          _wasNetworkOffline = !isConnected;
          if (wasOffline != _wasNetworkOffline) {
            _refreshAutomaticStartupSilenceWatch();
          }
          // A Wi-Fi/mobile notification is not evidence of a broken media request.
          // Only accelerate an existing retry after an actual offline transition.
          if (restored &&
              _hasConfirmedPlaybackFrame &&
              (_midPlaybackRetryTimer != null || _waitingForNetworkRecovery) &&
              _pausedAt == null &&
              (!_isAppBackgrounded || _isInPip)) {
            _requestMidPlaybackReconnect(preferImmediate: true);
          }
        },
        onError: (Object error) {
          if (kDebugMode) {
            _debugPrint('[Player] Connectivity listener unavailable: $error');
          }
        },
      );
    } catch (error) {
      if (kDebugMode) {
        _debugPrint('[Player] Connectivity listener unavailable: $error');
      }
      _connectivitySub = null;
    }
  }

  void _requestMidPlaybackReconnect({bool preferImmediate = false}) {
    if (_isDisposed || state.currentStream == null) return;
    if (AppUtils.isLocalFile(state.currentStream!.url)) return;
    if (state.isLive) return;
    if (_isReconnectingCurrentStream ||
        _pausedAt != null ||
        (_isAppBackgrounded && !_isInPip)) {
      return;
    }
    if (preferImmediate) {
      _midPlaybackRetryTimer?.cancel();
      _midPlaybackRetryTimer = null;
    } else if (_midPlaybackRetryTimer != null) {
      return;
    }
    if (!PlaybackRecoveryPolicy.canReconnect(_midPlaybackRetryCount)) {
      _failoverAfterReconnectBudget();
      return;
    }
    unawaited(_triggerMidPlaybackReconnect());
  }

  void _failoverAfterReconnectBudget() {
    _resetMidPlaybackReconnect();
    _resetBufferWatchdog();
    if (state.currentStream == null) return;
    _markSourceAttempt(state.currentStreamIndex, SourceAttemptStatus.failed);
    _revertMessage = _playerText(
      english: 'Source stopped. Trying the next one…',
      arabic: 'توقف المصدر. جارٍ تجربة المصدر التالي…',
    );
    unawaited(_retryNextStream(sourceSessionId: state.sourceSessionId));
  }

  Future<void> _triggerMidPlaybackReconnect({
    bool consumeRetryBudget = true,
  }) async {
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId) ||
        state.currentStream == null ||
        AppUtils.isLocalFile(state.currentStream!.url)) {
      return;
    }
    if (_isReconnectingCurrentStream ||
        _pausedAt != null ||
        (_isAppBackgrounded && !_isInPip)) {
      return;
    }

    if (consumeRetryBudget &&
        !PlaybackRecoveryPolicy.canReconnect(_midPlaybackRetryCount)) {
      _failoverAfterReconnectBudget();
      return;
    }

    bool canContinue() {
      final current = _isCurrentSourceSession(sourceSessionId);
      final allowed =
          current && _pausedAt == null && (!_isAppBackgrounded || _isInPip);
      if (!allowed && current) _isReconnectingCurrentStream = false;
      return allowed;
    }

    _isReconnectingCurrentStream = true;
    _midPlaybackErrorTimer?.cancel();
    _midPlaybackErrorTimer = null;
    final currentPosition = _currentPosition;
    _recoveryPositionMs ??= currentPosition > Duration.zero
        ? currentPosition.inMilliseconds
        : _lastKnownPlaybackPositionMs;
    final oldPos = Duration(milliseconds: _recoveryPositionMs!);

    if (consumeRetryBudget) {
      _midPlaybackRetryCount++;
    }

    // Check connectivity first
    bool hasConnection = true;
    if (!PlatformCapabilities.current.isTizen) {
      try {
        final results = await Connectivity().checkConnectivity();
        hasConnection = results.any((r) => r != ConnectivityResult.none);
      } catch (_) {
        hasConnection = true;
      }
    }

    if (!canContinue()) {
      return;
    }
    if (!hasConnection) {
      _wasNetworkOffline = true;
      _waitingForNetworkRecovery = true;
      if (kDebugMode) {
        _debugPrint(
          '[Player] Device is offline — waiting for network reconnection.',
        );
      }
      if (consumeRetryBudget && _midPlaybackRetryCount > 0) {
        _midPlaybackRetryCount--;
      }
      _isReconnectingCurrentStream = false;
      _enterRuntimePhase(kind: PlaybackUiPhaseKind.bufferingRuntime);
      return;
    }

    _waitingForNetworkRecovery = false;
    _enterRuntimePhase(kind: PlaybackUiPhaseKind.bufferingRuntime);

    try {
      final stream = state.currentStream!;
      final playUrl = await _resolveStreamUrl(stream, forceRefresh: true);
      if (playUrl == null) throw Exception("Failed to re-resolve stream URL");
      if (!canContinue()) return;

      final current = state.currentStream ?? stream;
      final headers = _buildPlaybackHeaders(current);
      final resolvedIsLive = _detectResolvedLiveState(playUrl);
      final useVideoView = _canUseVideoViewForStream(
        playUrl,
        current,
        isLive: resolvedIsLive,
      );

      await _checkLocalVideoPayload(playUrl);
      if (!canContinue()) return;
      await _applyPlaybackProperties(
        headers,
        current,
        useVideoView: useVideoView,
      );
      if (!canContinue()) return;

      final holdPosition = oldPos > Duration.zero;
      await _openResolvedStream(
        playUrl,
        current,
        headers,
        useVideoView: useVideoView,
        sourceSessionId: sourceSessionId,
        play: !holdPosition,
      );
      if (!canContinue()) return;

      if (holdPosition) {
        await _seekThenPlay(oldPos.inMilliseconds, requireRestore: true);
      }
      if (!canContinue()) return;
      _recoveryPositionMs = null;
      if (kDebugMode) {
        _debugPrint(
          '[Player] Reconnect successful at position ${oldPos.inSeconds}s.',
        );
      }
      _isReconnectingCurrentStream = false;
    } catch (e) {
      if (!canContinue()) {
        return;
      }
      if (e is LocalVideoPayloadProblem) {
        _showLocalVideoPayloadError(e);
        return;
      }
      if (kDebugMode) {
        _debugPrint(
          '[Player] Reconnect attempt $_midPlaybackRetryCount failed: $e',
        );
      }
      _isReconnectingCurrentStream = false;
      // An explicit resume refresh still needs bounded recovery if it fails;
      // do not leave the player held forever or fall through to playing zero.
      if (!consumeRetryBudget) _midPlaybackRetryCount++;
      if (PlaybackRecoveryPolicy.isPermanentPlaybackError(e) ||
          !PlaybackRecoveryPolicy.canReconnect(_midPlaybackRetryCount)) {
        _failoverAfterReconnectBudget();
        return;
      }
      final delay = PlaybackRecoveryPolicy.reconnectBackoff(
        _midPlaybackRetryCount,
      );
      if (delay == null) {
        _failoverAfterReconnectBudget();
        return;
      }
      _midPlaybackRetryTimer?.cancel();
      _midPlaybackRetryTimer = Timer(delay, () {
        _midPlaybackRetryTimer = null;
        if (_isCurrentSourceSession(sourceSessionId) &&
            state.currentStream != null) {
          unawaited(_triggerMidPlaybackReconnect());
        }
      });
    }
  }

  void _setupEventDrivenProgressSaving() {
    _playingSub?.cancel();
    _completedSub?.cancel();
    _positionSub?.cancel();
    final player = _player;
    if (player == null) {
      _playingSub = null;
      _completedSub = null;
      _positionSub = null;
      return;
    }
    _playingSub = player.stream.playing.listen((playing) {
      if (!playing && _acceptMediaEvents(player)) _rendererPaused();
    });

    _completedSub = player.stream.completed.listen((completed) {
      if (completed && _acceptMediaEvents(player)) _rendererFinished();
    });

    _positionSub = player.stream.position.listen((pos) {
      if (!_acceptMediaEvents(player)) return;
      _maybeConfirmPlaybackStarted(pos.inMilliseconds);

      final now = DateTime.now();
      var playback = player.state;
      // A buffering overlay may outlive actual playback progress. Do not let
      // that stale UI phase retain an obsolete offline recovery checkpoint.
      if ((_midPlaybackRetryCount > 0 ||
              _waitingForNetworkRecovery ||
              _recoveryPositionMs != null) &&
          !_isReconnectingCurrentStream &&
          playback.playing &&
          pos.inMilliseconds > (_recoveryPositionMs ?? 0)) {
        _midPlaybackRetryCount = 0;
        _recoveryPositionMs = null;
        _waitingForNetworkRecovery = false;
        _midPlaybackRetryTimer?.cancel();
        _midPlaybackRetryTimer = null;
      }

      // --- Stall Watchdog Logic ---
      if (playback.playing && !state.isBuffering && !state.isLoading) {
        if (_lastPosition != null && _lastPosition == pos) {
          final stallDuration = _lastPositionUpdateTime != null
              ? now.difference(_lastPositionUpdateTime!)
              : Duration.zero;

          if (stallDuration.inSeconds >= 5 && !_isRecoveringFromStall) {
            if (kDebugMode) {
              _debugPrint(
                "Watchdog: Silent stall detected (5s). Kicking engine...",
              );
            }

            // Recovery: reconnect live streams from scratch; kick VOD.
            // For live we hand changeStream to the recovery helper so the
            // flag clears the instant the reconnect resolves. For VOD,
            // _player.play() is sync — fall back to the time-based backstop.
            if (state.isLive && state.currentStream != null) {
              _beginStallRecovery(
                perform: _changeStream(
                  state.currentStream!,
                  resetPosition: true,
                ),
              );
            } else {
              _beginStallRecovery();
              player.play();
            }
            // Recovery may reset the engine snapshot synchronously. Read its
            // duration after that transition, as the normal clock path did.
            playback = player.state;
          }
        } else {
          _lastPosition = pos;
          _lastPositionUpdateTime = now;
        }
      } else {
        _lastPosition = pos;
        _lastPositionUpdateTime = now;
      }
      // -----------------------------

      if (pos.inMilliseconds > 0) {
        _lastKnownPlaybackPositionMs = pos.inMilliseconds;
      }
      final duration = playback.duration;
      if (duration.inMilliseconds >= 30000) {
        _lastKnownPlaybackDurationMs = duration.inMilliseconds;
      }
      if (duration == Duration.zero) return;

      final currentPct = pos.inMilliseconds / duration.inMilliseconds;
      final lastPct =
          _lastSavedPosition.inMilliseconds / duration.inMilliseconds;

      if ((currentPct - lastPct).abs() >= _saveThresholdPercent) {
        saveProgress();
        _lastSavedPosition = pos;
      }

      _updateNextEpisodeOverlay(duration.inMilliseconds - pos.inMilliseconds);
    });
  }

  Future<void> _initStream({
    PlaybackUiPhaseKind requestedPhaseKind =
        PlaybackUiPhaseKind.fetchingSources,
    bool forceNewSourceSession = true,
    Future<List<StreamResult>>? sourceResolution,
    bool autoSelectEpisodeSource = false,
  }) async {
    // Any stream-level transition (new episode, source retry, manual
    // quality switch) should re-arm the next-episode overlay. Without
    // this, a dismiss near end-of-episode followed by a source retry
    // (which preserves position) leaves the overlay suppressed for the
    // remainder of that episode — the user has no way to advance until
    // playback naturally completes (H-PLAYER-7). The position listener
    // self-heals once `remainingSecs > 15`, but inside the narrow
    // last-15s window during a retry it would otherwise stay stuck.

    final sourceSessionId = forceNewSourceSession
        ? _beginSourceSession(resetAttempts: true)
        : state.sourceSessionId;

    switch (requestedPhaseKind) {
      case PlaybackUiPhaseKind.loadingNextEpisode:
        // Enhancement: Use startup (blocking) phase so the screen goes dark
        // instead of showing controls over the previous episode's frame.
        _enterStartupPhase(kind: PlaybackUiPhaseKind.loadingNextEpisode);
        break;
      case PlaybackUiPhaseKind.switchingSource:
        _enterRuntimePhase(kind: PlaybackUiPhaseKind.switchingSource);
        break;
      case PlaybackUiPhaseKind.reconnectingLive:
        _enterRuntimePhase(kind: PlaybackUiPhaseKind.reconnectingLive);
        break;
      default:
        _enterStartupPhase(kind: requestedPhaseKind);
    }

    if (await _handleSpecialProviders()) return;
    if (!_isCurrentSourceSession(sourceSessionId)) return;

    final activeProvider = _resolveProvider();
    if (activeProvider == null) {
      state = state.copyWith(
        errorMessage: _playerText(
          english: 'No provider selected.',
          arabic: 'لم يتم اختيار مزوّد.',
        ),
      );
      return;
    }

    final manualChoice = _manualChoice;
    if (autoSelectEpisodeSource) _automaticPreparationSession = sourceSessionId;
    bool ownsDiscovery() =>
        _isCurrentSourceSession(sourceSessionId) &&
        (!autoSelectEpisodeSource || _manualChoice == manualChoice);

    try {
      if (_videoUrl.isNotEmpty) {
        final rawStreams = autoSelectEpisodeSource
            ? await _preferredEpisodeStreams(
                activeProvider,
                sourceSessionId,
                isCurrent: ownsDiscovery,
              )
            : await (sourceResolution ?? activeProvider.loadStreams(_videoUrl));
        if (!ownsDiscovery()) return;
        if (rawStreams.isNotEmpty) {
          // A source explicitly chosen in AnimeWitcher's picker must not be
          // replaced by saved-source or network quality preferences.
          final explicitSelection = activeProvider.isExplicitStreamSelection(
            _videoUrl,
          );
          final streams = rawStreams;

          final initialIndex = explicitSelection
              ? 0
              : _findSavedStreamIndex(streams);
          state = state.copyWith(
            streams: streams,
            currentStreamIndex: initialIndex,
          );
          final checkCount = explicitSelection
              ? 1
              : (streams.length > 3 ? 3 : streams.length);

          // Issue 1: Mark ALL batch candidates as `trying` before parallel check,
          // so the UI shows the correct status for each source being checked.
          _setSourceAttemptsFromStreams(streams);
          if (checkCount > 1) {
            final batchIndices = {
              for (int i = 0; i < checkCount; i++)
                (initialIndex + i) % streams.length,
            };
            _markParallelSourceAttempts(batchIndices);
          } else {
            _markSourceAttempt(initialIndex, SourceAttemptStatus.trying);
          }

          _enterStartupPhase(kind: PlaybackUiPhaseKind.checkingSources);

          // PERFORMANCE: Parallel check the first few streams (health check)
          // This avoids waiting for a timeout on a dead stream if a working one is available
          final workingIndex = await _findFirstWorkingStream(
            streams,
            startIndex: initialIndex,
            limit: checkCount,
            sourceSessionId: sourceSessionId,
          );
          if (!ownsDiscovery()) return;

          if (_automaticPreparationSession == sourceSessionId) {
            _automaticPreparationSession = null;
          }
          await _loadStreamAtIndex(
            workingIndex,
            sourceSessionId: sourceSessionId,
          );
          return;
        }
      }
    } catch (e) {
      if (!ownsDiscovery()) return;
      if (e is ProviderStreamException) {
        state = state.copyWith(errorMessage: e.toString());
        return;
      }
      if (kDebugMode) _debugPrint("Error loading streams: $e");
    } finally {
      if (ownsDiscovery() && _automaticPreparationSession == sourceSessionId) {
        _automaticPreparationSession = null;
      }
    }

    if (!ownsDiscovery()) return;
    state = state.copyWith(
      errorMessage: _playerText(
        english: 'No streams found.',
        arabic: 'لم يتم العثور على مصادر تشغيل.',
      ),
    );
  }

  Future<bool> _handleSpecialProviders() async {
    if (_item.provider == 'Remote' ||
        _item.provider == 'Local' ||
        AppUtils.isLocalFile(_videoUrl)) {
      final stream = StreamResult(
        url: _videoUrl,
        source: 'Video',
        headers: const <String, String>{},
      );
      state = state.copyWith(
        streams: <StreamResult>[stream],
        currentStreamIndex: 0,
      );
      _setSourceAttemptsFromStreams(<StreamResult>[stream], activeIndex: 0);
      await _loadStreamAtIndex(0, sourceSessionId: state.sourceSessionId);
      return true;
    }
    return false;
  }

  Future<List<StreamResult>> _preferredEpisodeStreams(
    AnimeWitcherProvider provider,
    int session, {
    required bool Function() isCurrent,
  }) async {
    final settings = ref.read(generalSettingsProvider);
    final manualChoice = _manualChoice;
    final episodeChoice = _episodeChoice;
    final choices = await provider.loadStreamSources(_currentProgressUrl);
    if (!isCurrent()) return const [];
    final startup = _AutomaticEpisodeStartup(
      provider: provider,
      offered: choices,
      ranked: orderStreamSourcesByPreference(
        choices,
        qualityPriority: settings.streamQualityPriority,
        serverPriority: settings.streamServerPriority,
      ),
      session: session,
      manualChoice: manualChoice,
      episodeChoice: episodeChoice,
    );
    _replaceAutomaticEpisodeStartup(startup);
    StreamResult? selected;
    try {
      selected = await _nextAutomaticEpisodeSource(
        startup,
        isCurrent: isCurrent,
      );
      return selected == null ? const [] : [selected];
    } finally {
      // Preserve the offered choices while a manual selection is resolving.
      if (selected == null &&
          isCurrent() &&
          identical(_automaticEpisodeStartup, startup)) {
        _replaceAutomaticEpisodeStartup(null);
      }
    }
  }

  void _replaceAutomaticEpisodeStartup(_AutomaticEpisodeStartup? startup) {
    _automaticEpisodeStartup?.retireOpen();
    _automaticEpisodeStartup = startup;
  }

  void _refreshAutomaticStartupSilenceWatch() {
    final startup = _automaticEpisodeStartup;
    if (startup == null) return;
    startup.cancelSilenceDeadline();
    final session = startup.session;
    bool stillWaiting() =>
        identical(_automaticEpisodeStartup, startup) &&
        _isCurrentSourceSession(session) &&
        startup.openedRemoteVod &&
        startup.hasRemaining &&
        startup.manualChoice == _manualChoice &&
        startup.episodeChoice == _episodeChoice &&
        !_hasConfirmedPlaybackFrame &&
        !_isAppBackgrounded &&
        !_wasNetworkOffline &&
        _pausedAt == null &&
        !state.isLive &&
        state.errorMessage == null;
    if (!stillWaiting()) return;

    // Opening the renderer only dispatches the media. Give the same automatic
    // candidate time to produce playback or grow its demuxer buffer. Sampling
    // only at the deadline avoids a new per-frame/buffering subscription.
    final player = _player;
    if (player == null) return;
    final bufferedThrough = player.state.buffer;
    startup.silenceDeadline = Timer(
      PlaybackRecoveryPolicy.startupResponseWindow,
      () {
        startup.silenceDeadline = null;
        if (!stillWaiting()) return;
        if (player.state.buffer > bufferedThrough) {
          _refreshAutomaticStartupSilenceWatch();
          return;
        }
        _markSourceAttempt(
          state.currentStreamIndex,
          SourceAttemptStatus.failed,
        );
        unawaited(_retryNextStream(sourceSessionId: session));
      },
    );
  }

  Future<StreamResult?> _nextAutomaticEpisodeSource(
    _AutomaticEpisodeStartup startup, {
    required bool Function() isCurrent,
  }) async {
    final session = startup.session;
    while (isCurrent() && startup.hasRemaining) {
      final candidate = startup.ranked[startup.next++];
      if (candidate.url.trim().isEmpty) continue;
      if (!candidate.requiresResolution) return candidate;
      try {
        final resolved = await _extractSource(
          startup.provider,
          candidate.url,
          session,
        );
        if (!isCurrent()) return null;
        final playable = resolved.firstWhereOrNull(
          (row) => !row.requiresResolution && row.url.trim().isNotEmpty,
        );
        if (playable == null) continue;
        return (playable.refreshUrl?.trim().isNotEmpty ?? false)
            ? playable
            : playable.copyWith(refreshUrl: candidate.url);
      } catch (error) {
        if (!isCurrent()) return null;
        if (error is ProviderRateLimitException && !error.canTryNextSource) {
          rethrow;
        }
      }
    }
    return null;
  }

  Future<void> _retryAutomaticEpisodeStartup(
    _AutomaticEpisodeStartup startup,
  ) async {
    if (startup.retrying) return;
    startup.failedOpen = true;
    // While an explicit choice resolves, another automatic candidate must not
    // open, even though the controller has not yet changed the source session.
    if (startup.manualChoice != _manualChoice ||
        startup.episodeChoice != _episodeChoice) {
      return;
    }
    bool canContinue() =>
        !_wasNetworkOffline && !(_isAppBackgrounded && !_isInPip);
    if (!startup.hasRemaining || state.isLive || !canContinue()) {
      _enterAllSourcesFailedPhase();
      return;
    }

    startup.retrying = true;
    _awaitingEpisodeMedia = true;
    // Retire the rejected backend operation. Keep the same episode, offered
    // servers and cursor, but give its replacement a fresh transport ID.
    final session = _beginSourceSession(
      resetAttempts: true,
      automaticEpisode: startup,
    );
    _enterStartupPhase(kind: PlaybackUiPhaseKind.fetchingSources);
    bool owns() =>
        _isCurrentSourceSession(session) &&
        identical(_automaticEpisodeStartup, startup) &&
        startup.manualChoice == _manualChoice &&
        startup.episodeChoice == _episodeChoice;
    StreamResult? source;
    try {
      source = await _nextAutomaticEpisodeSource(
        startup,
        isCurrent: () => owns() && canContinue(),
      );
    } on ProviderRateLimitException catch (error) {
      if (owns()) {
        state = state.copyWith(errorMessage: error.toString());
        _enterAllSourcesFailedPhase();
      }
      return;
    } finally {
      startup.retrying = false;
    }
    if (!owns()) return;
    if (source == null || !canContinue()) {
      _enterAllSourcesFailedPhase();
      return;
    }
    final player = _player;
    await _openStartupSource(source, session);
    await _applyStartupSettings(session, player);
  }

  AnimeWitcherProvider? get _episodeSourceProvider {
    if (!_hasTransport ||
        _item.provider == 'Remote' ||
        _item.provider == 'Local' ||
        AppUtils.isLocalFile(_videoUrl) ||
        _currentProgressUrl.trim().isEmpty) {
      return null;
    }
    return _resolveProvider();
  }

  bool get canChooseEpisodeSource => _episodeSourceProvider != null;

  /// Server choices belong to the episode, not the current server token.
  /// During recovery a previous empty response must not block Retry for the
  /// lifetime of a warm cache entry. Normal playback keeps its cached list.
  Future<List<StreamResult>> episodeSources() async {
    final provider = _episodeSourceProvider;
    if (provider == null) return const [];
    final url = _currentProgressUrl;
    final pending = _automaticEpisodeStartup?.offered;
    if (pending != null && pending.isNotEmpty) return pending;
    if (!_hasConfirmedPlaybackFrame ||
        state.errorMessage != null ||
        state.uiPhase.kind == PlaybackUiPhaseKind.error) {
      return provider.loadStreamSources(url);
    }
    return ref.read(streamSourcePrefetchProvider).sources(provider, url);
  }

  Future<List<StreamResult>> _extractSource(
    AnimeWitcherProvider provider,
    String link,
    int session,
  ) async {
    if (!_isCurrentSourceSession(session)) return const [];
    final owner = _sourceExtractions;
    final pending = owner != null &&
            owner.session == session &&
            identical(owner.provider, provider)
        ? owner.pending
        : <String, Future<List<StreamResult>>>{};
    final existing = pending[link];
    if (existing != null) return existing;

    // Keep only exact pending work for this provider/source session.
    // Each caller still owns its choice generation and decides what opens.
    if (!identical(owner?.pending, pending)) {
      _sourceExtractions = (session: session, provider: provider, pending: pending);
    }
    // Register before the provider can synchronously publish another choice.
    final completion = Completer<List<StreamResult>>();
    final request = completion.future;
    pending[link] = request;
    try {
      try {
        completion.complete(provider.loadStreams(link));
      } catch (error, stack) {
        completion.completeError(error, stack);
      }
      return await request;
    } finally {
      if (identical(pending[link], request)) pending.remove(link);
      if (pending.isEmpty && identical(_sourceExtractions?.pending, pending)) {
        _sourceExtractions = null;
      }
    }
  }

  /// Switches playback to [source] from the quality menu, keeping the
  /// position. A source that is only a server link is resolved to a playable
  /// stream first, the same way the picker does when one is chosen.
  Future<bool> switchToSource(StreamResult source) async {
    if (!_hasTransport) return false;
    var sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return false;
    if (source.url.trim().isEmpty) return false;
    final choice = ++_manualChoice;
    final episodeChoice = _episodeChoice;
    _automaticEpisodeStartup?.cancelSilenceDeadline();
    // The viewer may already have picked another episode while the current
    // session is still waiting for that episode's file lookup.
    bool ownsChoice() =>
        _isCurrentSourceSession(sourceSessionId) &&
        choice == _manualChoice &&
        episodeChoice == _episodeChoice;

    bool rejectChoice() {
      // A deliberately selected but unusable server must not leave the
      // abandoned automatic retry looking as if it were still in progress.
      if (ownsChoice() &&
          (_automaticPreparationSession == sourceSessionId ||
              (_automaticEpisodeStartup?.failedOpen ?? false))) {
        _enterAllSourcesFailedPhase();
      }
      return false;
    }

    var playable = source;
    if (source.requiresResolution) {
      final provider = _resolveProvider();
      if (provider == null) return rejectChoice();
      final List<StreamResult> streams;
      try {
        streams = await _extractSource(provider, source.url, sourceSessionId);
      } catch (error) {
        if (kDebugMode) _debugPrint('Error switching streams: $error');
        return rejectChoice();
      }
      if (!ownsChoice()) return false;
      // A server link or empty row is not a playable media URL. Do not feed
      // either into the backend or change the current position on failure.
      final candidate = streams.firstWhereOrNull(
        (row) => !row.requiresResolution && row.url.trim().isNotEmpty,
      );
      if (candidate == null) return rejectChoice();
      playable = candidate;
    }
    // A failed or pending first open has no playing stream to revert to.
    // Replace its attempts and use the normal startup/resume path, including
    // the settings skipped by the now-superseded init().
    if (!_hasConfirmedPlaybackFrame) {
      final player = _player;
      sourceSessionId = _beginSourceSession(resetAttempts: true);
      await _openStartupSource(playable, sourceSessionId);
      await _applyStartupSettings(sourceSessionId, player);
      return ownsChoice() &&
          state.errorMessage == null &&
          state.uiPhase.kind != PlaybackUiPhaseKind.error;
    }
    // Supersede recovery probes or a second choice while opening. Normal
    // confirmed switches retain their existing session.
    if (_manualOpenSession == sourceSessionId ||
        (_healthProbeBatches?.isNotEmpty ?? false)) {
      sourceSessionId = _beginSourceSession();
    }
    _manualOpenSession = sourceSessionId;
    try {
      await _changeStream(playable, manualSelection: true);
      return ownsChoice();
    } finally {
      if (_manualOpenSession == sourceSessionId) _manualOpenSession = null;
    }
  }

  AnimeWitcherProvider? _resolveProvider() =>
      ref.read(itemSourceProvider(_item.provider));

  int _findSavedStreamIndex(List<StreamResult> streams) {
    try {
      final historyRepo = ref.read(historyRepositoryProvider);
      final isSeries =
          (_item.contentType == MultimediaContentType.series ||
          _item.contentType == MultimediaContentType.anime);

      String? lastUrl;
      if (isSeries) {
        lastUrl = historyRepo.getLastStreamUrl(_item.url);
      }

      if (lastUrl == null) {
        final continueList = ref.read(continueWatchingProvider);
        lastUrl = continueList
            .firstWhereOrNull((h) => h.item.url == _item.url)
            ?.lastStreamUrl;
      }

      if (lastUrl != null) {
        final foundIndex = streams.indexWhere((s) => s.url == lastUrl);
        if (foundIndex != -1) return foundIndex;
      }
    } catch (e) {
      if (kDebugMode) _debugPrint("Error checking saved stream quality: $e");
    }
    return 0;
  }

  Episode? _resolveCurrentEpisode() {
    if (_episode != null) return _episode;
    // Movies with مترجم / مدبلج variants are not series but still play one of
    // several rows, so resolve those too.
    if (!hasEpisodePicker) return null;
    return _item.episodes?.firstWhereOrNull((e) => e.url == _videoUrl);
  }

  String get _currentProgressUrl {
    final episodeUrl = _episode?.url.trim() ?? '';
    if (episodeUrl.isNotEmpty) return episodeUrl;
    final canonical = _progressUrl.trim();
    return canonical.isNotEmpty ? canonical : _videoUrl;
  }

  Future<void> _checkLocalVideoPayload(String url) async {
    if (!AppUtils.isLocalFile(url)) return;

    final file = url.startsWith('file:')
        ? File.fromUri(Uri.parse(url))
        : File(url);
    final problem = await probeLocalVideoPayload(file);
    if (problem != null) throw problem;
  }

  void _showLocalVideoPayloadError(LocalVideoPayloadProblem problem) {
    _manualSelectionPending = false;
    _pendingResumeSeekPosition = null;
    _resetBufferWatchdog();
    _resetMidPlaybackReconnect();
    state = state.copyWith(
      errorMessage: _playerText(
        english: _isStandaloneLocalVideo
            ? 'Choose a video file, not a playlist or web page.'
            : problem.message,
        arabic: _isStandaloneLocalVideo
            ? 'اختر ملف فيديو، وليس قائمة تشغيل أو صفحة ويب.'
            : 'الملف قائمة تشغيل أو صفحة ويب، وليس فيديو. '
                  'للمشاهدة دون إنترنت، أعد تنزيل الحلقة من مصدر فيديو مباشر.',
      ),
    );
    _enterAllSourcesFailedPhase();
  }

  Future<bool> _waitForNativePlayerReady(
    Player player,
    int sourceSessionId,
  ) async {
    bool isActive() =>
        _isCurrentSourceSession(sourceSessionId) && identical(_player, player);
    if (!isActive()) return false;
    final native = player.platform;
    if (native is NativePlayer) {
      // Native public operations wait for the renderer inside a shared lock.

      await native.waitForPlayerInitialization;
      if (!isActive()) {
        return false;
      }

      await native.waitForVideoControllerInitializationIfAttached;
    }
    return isActive();
  }

  bool _shouldPauseLocalStartup(String url) =>
      !_hasConfirmedPlaybackFrame &&
      AppUtils.isLocalFile(url) &&
      _isAppBackgrounded &&
      !_isInPip;

  Future<void> _openResolvedStream(
    String playUrl,
    StreamResult stream,
    Map<String, String> headers, {
    required bool useVideoView,
    required int sourceSessionId,
    bool play = true,
    bool preservePause = false,
  }) async {
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    _cancelAutoSubtitleSelection();
    final automatic = _automaticEpisodeStartup;
    automatic?.retireOpen();
    final retiring = beforeUpscalingSourceChange();
    if (retiring != null) {
      await retiring;
      if (!_isCurrentSourceSession(sourceSessionId)) return;
    }

    _awaitingEpisodeMedia = false;
    final opening = ++_rendererOpen;
    _retireLiveCheckpoint();
    _userSeek = null;
    _cancelBufferOverlayTimers();
    if (state.useExoPlayer != useVideoView) _resetBufferWatchdog();
    _openingVideoView = useVideoView;
    try {
      await _openRenderer(
        playUrl, stream, headers,
        useVideoView: useVideoView,
        sourceSessionId: sourceSessionId,
        play: play,
        preservePause: preservePause,
      );
      if (automatic != null &&
          identical(_automaticEpisodeStartup, automatic) &&
          _rendererOpen == opening &&
          _isCurrentSourceSession(sourceSessionId) &&
          !useVideoView &&
          !state.isLive) {
        final scheme = Uri.tryParse(playUrl)?.scheme;
        automatic.openedRemoteVod = scheme == 'https' || scheme == 'http';
        _refreshAutomaticStartupSilenceWatch();
      }
    } finally {
      if (_rendererOpen == opening) _openingVideoView = null;
    }
  }

  Future<void> _openRenderer(
    String playUrl,
    StreamResult stream,
    Map<String, String> headers, {
    required bool useVideoView,
    required int sourceSessionId,
    required bool play,
    required bool preservePause,
  }) async {
    final player = _player;
    final rendererChanged = state.useExoPlayer != useVideoView;
    bool shouldPlay() =>
        play &&
        !_shouldPauseLocalStartup(playUrl) &&
        !(preservePause && _keepSourcePaused);
    if (useVideoView) {
      // Pause media_kit so it stops consuming bandwidth while video_view plays.
      // (media_kit.open() will replace it if the user switches back.)
      if (!state.useExoPlayer && player != null) {
        if (!await _waitForNativePlayerReady(player, sourceSessionId)) return;
        await player.pause();
        if (!_isCurrentSourceSession(sourceSessionId)) return;
      }
      String finalUrl = playUrl;
      if (finalUrl.contains('play.php') || finalUrl.contains('index.php')) {
        if (PlatformCapabilities.current.supportsTizenVideoPlayer) {
          await LocalProxyService.instance.startServer();
          if (!_isCurrentSourceSession(sourceSessionId)) return;
        }
        finalUrl = LocalProxyService.instance.getProxyUrl(
          finalUrl,
          headers: headers,
          forceM3u8Extension: true,
        );
        if (kDebugMode) {
          _debugPrint("[PLAYER] Proxied non-standard HLS: $finalUrl");
        }
      }

      if (Platform.isWindows) {
        final scheme = Uri.tryParse(finalUrl)?.scheme ?? '';
        final lowerUrl = finalUrl.toLowerCase();
        final hasAdaptiveExtension =
            lowerUrl.contains('.m3u8') ||
            lowerUrl.contains('.mpd') ||
            lowerUrl.contains('.ism/manifest');
        if (hasAdaptiveExtension &&
            scheme != 'http' &&
            scheme != 'https' &&
            scheme != 'file') {
          throw Exception(
            'Unsupported URL scheme "$scheme" for native adaptive player on Windows',
          );
        }
      }

      if (AppUtils.isLocalFile(playUrl)) {
        await _localPlaybackReady;
        if (!_isCurrentSourceSession(sourceSessionId)) return;
      }
      _videoViewController?.setAutoPlay(shouldPlay());
      final subs = state.externalSubtitles;
      _armSkipDuration(sourceSessionId, videoViewSource: finalUrl);
      final openHeaders =
          PlatformCapabilities.current.supportsTizenVideoPlayer &&
              finalUrl != playUrl
          ? const <String, String>{}
          : headers;

      if (subs.isNotEmpty && _videoViewSupportsMergedExternalSubtitles) {
        _videoViewController!.openWithSubtitles(
          finalUrl,
          headers: openHeaders,
          subtitles: buildNativeSubtitleConfigs(subs),
          drmKey: stream.drmKey,
          drmKid: stream.drmKid,
        );
      } else {
        _videoViewController!.open(
          finalUrl,
          headers: openHeaders,
          drmKey: stream.drmKey,
          drmKid: stream.drmKid,
        );
      }
      // This backend dispatches open; position is the later readiness signal.
      final isLivePlayback = state.isLive || _detectResolvedLiveState(playUrl);
      state = state.copyWith(useExoPlayer: true, isSeekable: !isLivePlayback);
      _syncPlaybackRate(rendererChanged: rendererChanged);
      upscalingPlaybackOpened();
      _scheduleAutoSubtitleSelection();
      return;
    }

    if (player == null) {
      throw StateError('MediaKit backend is unavailable on this platform');
    }

    // Close video_view before handing off to media_kit so ExoPlayer/AVPlayer
    // stops buffering and releases its surface while media_kit plays.
    if (state.useExoPlayer) {
      _videoViewController?.close();
    }

    _failedAudioTrackIds.clear();
    _lastKnownAudioTrackId = null;
    _audioFailoverLastTime = null;

    // FFmpeg's HLS demuxer opens audio rendition playlists as separate
    // AVFormatContext instances that do NOT inherit parent HTTP headers on any
    // platform. For HLS with cookie-auth audio renditions, we pre-process the
    // master playlist to keep only the DEFAULT audio track and proxy all URLs
    // through localhost (so the proxy injects cookies for every sub-request).
    // Keeping 1 audio track instead of 11 reduces probe time from ~27s to ~3s.
    String mediaKitUrl = playUrl;
    final lowerPlayUrl = playUrl.toLowerCase();
    final isHlsUrl =
        lowerPlayUrl.contains('.m3u8') ||
        (lowerPlayUrl.contains('/hls/') && !lowerPlayUrl.startsWith('file'));
    final lowerHdrs = isHlsUrl
        ? headers.map((k, v) => MapEntry(k.toLowerCase(), v))
        : null;
    if (lowerHdrs?['cookie'] case final cookie?) {
      final cookieNames = hlsProxyCookieNames(cookie);
      final proxyOptions = ProxyOptions(
        mirrorHosts: const [],
        keepCookies: cookieNames,
      );
      final simplified = await _buildSimplifiedMasterPlaylist(
        playUrl,
        headers,
        proxyOptions,
        sourceSessionId: sourceSessionId,
      );
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      if (simplified != null) {
        mediaKitUrl = LocalProxyService.instance.serveM3u8(simplified);
        if (kDebugMode) {
          _debugPrint(
            '[PLAYER] Serving simplified HLS master (1 audio track): $mediaKitUrl',
          );
        }
      } else {
        // Fallback: full proxy if pre-fetch failed (e.g. network error)
        mediaKitUrl = LocalProxyService.instance.getProxyUrl(
          playUrl,
          headers: headers,
          options: proxyOptions,
        );
        if (kDebugMode) {
          _debugPrint(
            '[PLAYER] Proxying HLS through localhost (master pre-fetch failed): $mediaKitUrl',
          );
        }
      }
    }

    if (!_isCurrentSourceSession(sourceSessionId)) return;
    if (!await _waitForNativePlayerReady(player, sourceSessionId)) return;
    if (AppUtils.isLocalFile(playUrl)) {
      await _localPlaybackReady;
      if (!_isCurrentSourceSession(sourceSessionId)) return;
    }

    final skipDuration = _armSkipDuration(sourceSessionId);
    // The reset event is distinct, so an already-zero duration might not emit.
    _skipMediaKitReset = player.state.duration == Duration.zero;
    await player.open(
      Media(mediaKitUrl, httpHeaders: headers),
      play: shouldPlay(),
    );
    if (!_isCurrentSourceSession(sourceSessionId)) {
      return;
    }
    if (identical(_skipDuration, skipDuration)) {
      _skipMediaKitReady = true;
      if (_skipMediaKitEarlyDuration case final duration?) {
        _reportSkipDuration(duration);
        _skipMediaKitEarlyDuration = null;
      }
    }
    state = state.copyWith(useExoPlayer: false, isSeekable: true);
    _syncPlaybackRate(rendererChanged: rendererChanged);
    upscalingPlaybackOpened();
    unawaited(applyAnime4kShaders());
    _scheduleAutoSubtitleSelection();
  }

  /// What mpv reported after applying a nonempty `glsl-shaders` chain.
  /// Clearing it has no acceptance probe; its awaited write still runs.
  String _anime4kApplied = '';
  Anime4kMetalBridge? _anime4kMetalBridge;
  int? _anime4kMetalHandle;
  Anime4kProcessingDimensions? _anime4kProcessingDimensions;

  void _disableAnime4kMetal({Future<void>? after}) {
    final bridge = _anime4kMetalBridge;
    final handle = _anime4kMetalHandle;
    if (bridge != null && handle != null) {
      // Disabling Metal requests a redraw even for paused media. Defer
      // only this handle, never the one a later session may install.
      if (after == null) {
        bridge.disable(handle: handle);
      } else {
        unawaited(after.then((_) => bridge.disable(handle: handle)));
      }
    }
    _anime4kMetalHandle = null;
    _anime4kProcessingDimensions = null;
  }

  /// Overridden by the presentation owner. mpv dwidth/dheight report video
  /// display geometry (SAR), NOT the Flutter drawable. Missing or unsupported
  /// geometry must leave source sampling under mpv's control.
  @protected
  ({Anime4kProcessingDimensions source, Anime4kProcessingDimensions output})?
  get classicMetalGeometry => null;

  Anime4kMetalBridge? _appleAnime4kMetalBridge() {
    if (!Platform.isIOS && !Platform.isMacOS) return null;
    final existing = _anime4kMetalBridge;
    if (existing != null) return existing;
    final bindings = Anime4kMetalFfiBindings.tryCreate();
    if (bindings == null) return null;
    final bridge = Anime4kMetalBridge(bindings: bindings);
    _anime4kMetalBridge = bridge;
    return bridge;
  }

  /// Called when a file opens and again when the setting changes, so turning
  /// a mode on takes effect on what is already playing.
  Future<void> applyAnime4kShaders() async {
    if (_isDisposed) return;
    final player = _player;
    if (player == null ||
        !PlatformCapabilities.current.supportsAnime4k ||
        !anime4kAvailableOn(
          isNativePlatform:
              Platform.isWindows ||
              Platform.isMacOS ||
              Platform.isLinux ||
              Platform.isAndroid ||
              Platform.isIOS,
          usingAdaptiveBackend: state.useExoPlayer,
        )) {
      _disableAnime4kMetal();
      return;
    }
    final platform = player.platform;
    if (platform is! NativePlayer) {
      _disableAnime4kMetal();
      return;
    }

    final sourceOwner = _sourceSessionSerial;
    bool ownsRenderer() => !_isDisposed &&
        _sourceSessionSerial == sourceOwner &&
        identical(_player?.platform, platform);
    try {
      final settings = ref.read(playerSettingsProvider).asData?.value;
      final anime4kEnabled = settings?.anime4kEnabled ?? false;
      final shaderDirectory = settings?.anime4kShaderDirectory.trim() ?? '';
      final pipeline = await ref
          .read(anime4kShaderLibraryProvider)
          .pipeline(
            mode: anime4kEnabled
                ? (settings?.anime4kMode ?? Anime4kMode.off)
                : Anime4kMode.off,
            quality: settings?.anime4kQuality ?? Anime4kQuality.m,
            directory: shaderDirectory,
          );
      if (!ownsRenderer()) return;

      final chosenLines = settings?.adaptiveLines ?? AdaptiveLines.off;
      String? linePath;
      if (chosenLines != AdaptiveLines.off) {
        final signal = await probeAnime4kColorSignal((name) async {
          try { return await platform.getProperty(name); } catch (_) { return null; }
        });
        if (!ownsRenderer()) return;
        // Never reinterpret PQ/HLG or unknown luma as a normalized SDR intensity.
        if (signal == Anime4kColorSignal.sdr) linePath = await adaptiveLinePath(chosenLines);
        if (!ownsRenderer()) return;
      }

      final hasEffect = !pipeline.isEmpty || linePath != null;
      final isApple = Platform.isIOS || Platform.isMacOS;
      var metalState = Anime4kNativeMetalState.unavailable;
      Anime4kMetalBridge? metalBridge;
      int? metalHandle;
      if (isApple && hasEffect) {
        metalBridge = _appleAnime4kMetalBridge();
        if (metalBridge != null) {
          metalHandle = await platform.handle;
          final dimensions = classicMetalGeometry;
          if (!ownsRenderer()) return;
          if (dimensions != null && (shaderDirectory.isNotEmpty || linePath != null) &&
              anime4kHasHardwareSurface(metalHandle)) {
            final shaderPaths = insertAdaptiveLine(pipeline.sourcePaths, pipeline.files, linePath);
            // A GLSL fallback from the preceding source may still own mpv's
            // pre-FBO stage. Clear it before Metal is allowed to see frames.
            if ((await platform.getProperty('glsl-shaders')).trim().isNotEmpty) {
              if (!ownsRenderer()) return;
              await platform.setProperty('glsl-shaders', '');
              if (!ownsRenderer()) return;
              if ((await platform.getProperty('glsl-shaders')).trim().isNotEmpty) {
                return;
              }
            }
            if (!ownsRenderer()) return;
            metalState = await compute(configureClassicMetalWorker, (
              handle: metalHandle,
              shaderPaths: shaderPaths,
              pipelineHash: adaptivePipelineIdentity(pipeline.pipelineHash, linePath == null ? AdaptiveLines.off : chosenLines),
              source: dimensions.source,
              output: dimensions.output,
            ));
            // The async compile may outlive playback or a source switch.
            if (!ownsRenderer()) {
              metalBridge.disable(handle: metalHandle);
              return;
            }
            _anime4kProcessingDimensions = dimensions.output;
          }
        }
      }

      final route = resolveAnime4kBackendRoute(
        isApplePlatform: isApple,
        anime4kEnabled: anime4kEnabled || linePath != null,
        hasResolvedPipeline: hasEffect,
        metalState: metalState,
      );

      if (route.enableMetal && metalBridge != null && metalHandle != null) {
        // The mpv slot was verified empty before native admission.
        _anime4kApplied = '';
        _anime4kMetalHandle = metalHandle;
        if (kDebugMode) {
          _debugPrint(
            'Anime4K: Metal ready for ${pipeline.files.length} shaders '
            'at ${_anime4kProcessingDimensions?.width}x'
            '${_anime4kProcessingDimensions?.height}',
          );
        }
        return;
      }

      // Metal is optional. A failed/unavailable setup must relinquish the
      // player before the exact same resolved pipeline is handed to mpv. This
      // also disables a runtime that was already active when the user turns
      // Anime4K off; simply forgetting its Dart handle would leave native work
      // running for every frame.
      final previouslyActiveMetalHandle = _anime4kMetalHandle;
      if (previouslyActiveMetalHandle != null) {
        _disableAnime4kMetal();
      }
      if (metalBridge != null &&
          metalHandle != null &&
          metalHandle != previouslyActiveMetalHandle) {
        metalBridge.disable(handle: metalHandle);
      }
      _anime4kMetalHandle = null;
      _anime4kProcessingDimensions = null;

      String currentVo = '';
      if (route.enableMpvShaders && hasEffect) {
        currentVo = (await platform.getProperty('current-vo')).trim();
        if (!ownsRenderer()) return;
        if (!anime4kGpuRendererSupportsShaders(currentVo)) {
          await platform.setProperty('glsl-shaders', '');
          _anime4kApplied = '';
          if (kDebugMode) {
            _debugPrint(
              'Anime4K: GPU shader stage unavailable (vo="$currentVo")',
            );
          }
          return;
        }
      }

      final glslValue = !route.enableMpvShaders
          ? ''
          : linePath == null
               ? await pipeline.valueForMpv()
               : anime4kGlslShadersValue(
                   insertAdaptiveLine(await pipeline.pathsForMpv(), pipeline.files, linePath),
                   onWindows: Platform.isWindows,
                 );
      if (!ownsRenderer()) return;
      await platform.setProperty('glsl-shaders', glslValue);
      _anime4kApplied = glslValue.isEmpty
          ? ''
          : (await platform.getProperty('glsl-shaders')).trim();
      if (glslValue.isNotEmpty && _anime4kApplied.isEmpty) {
        if (kDebugMode) {
          _debugPrint('Anime4K: mpv did not accept the shader chain');
        }
        return;
      }

      if (route.enableMpvShaders && hasEffect) {
        final gpuDumbMode = (await platform.getProperty('gpu-dumb-mode'))
            .trim()
            .toLowerCase();
        if (gpuDumbMode == 'yes') {
          await platform.setProperty('glsl-shaders', '');
          _anime4kApplied = '';
          if (kDebugMode) {
            _debugPrint(
              'Anime4K: GPU shader stage unavailable '
              '(vo="$currentVo", gpu-dumb-mode="$gpuDumbMode")',
            );
          }
          return;
        }
      }
      auditClassicMpvShader(
        player: platform,
        vo: currentVo,
        requestedShaders: _anime4kApplied,
        files: pipeline.files,
        withAdaptive: linePath != null,
        isCurrent: ownsRenderer,
      );
      if (kDebugMode) {
        _debugPrint(
          'Anime4K: backend=${route.backend.name}, asked for '
          '${pipeline.files.length} shaders, mpv holds "$_anime4kApplied"'
          '${pipeline.missing.isEmpty ? '' : ', missing '
                    '${pipeline.missing.join(", ")}'}',
        );
      }
    } catch (e) {
      // Metal/GLSL setup is optional and must never take playback down.
      if (ownsRenderer()) _disableAnime4kMetal();
      if (kDebugMode) _debugPrint('Anime4K shaders not applied: $e');
    }
  }

  bool get _hasTransport => _isInitialized && !_isDisposed;

  Future<void> seekTo(Duration position, {bool fast = false}) =>
      _requestSeek(position, relative: false, fast: fast);

  Future<void> seekRelative(Duration amount, {bool fast = false}) =>
      _requestSeek(amount, relative: true, fast: fast);

  Future<void> _requestSeek(
    Duration amount, {
    required bool relative,
    required bool fast,
  }) {
    if (!_hasTransport ||
        !state.canSeek ||
        state.useExoPlayer != _videoViewOwnsEvents ||
        (relative && amount == Duration.zero)) {
      return Future.value();
    }

    _isNextEpisodeOverlayForced = false;
    if (state.useExoPlayer) {
      // video_view owns its range check and dispatches synchronously.
      final view = _videoViewController;
      if (view != null) {
        final start = relative ? view.position.value : 0;
        final target = (Duration(milliseconds: start) + amount).inMilliseconds;
        view.seekTo(target < 0 ? 0 : target, fast: fast);
      }
      return Future.value();
    }

    final player = _player;
    if (player == null) return Future.value();
    final playback = player.state;
    final current = _userSeek;
    final pending = current != null && current.matches(state, _rendererOpen)
        ? current
        : null;
    final start = relative
        ? (pending?.target ?? playback.position)
        : Duration.zero;
    final target = _boundSeek(start + amount, playback.duration);
    if (pending != null) {
      pending.target = target;
      return pending.settled.future;
    }
    final request = _userSeek = _UserSeek(target, state, _rendererOpen);
    unawaited(_dispatchSeeks(request, player));
    return request.settled.future;
  }

  Duration _boundSeek(Duration target, Duration duration) {
    if (target.isNegative) return Duration.zero;
    // Live DVR duration is a moving window, not an absolute end time.
    if (!state.isLive && duration > Duration.zero && target > duration) {
      return duration;
    }
    return target;
  }

  Future<void> _dispatchSeeks(_UserSeek request, Player player) async {
    bool ownsTarget() =>
        identical(_userSeek, request) &&
        _isCurrentSourceSession(request.session) &&
        request.matches(state, _rendererOpen);
    try {
      // NativePlayer.seek waits on renderer attachment inside a shared lock.
      // Wait outside it so a different episode can still initialize and play.
      if (player.platform is NativePlayer &&
          !await _waitForNativePlayerReady(player, request.session)) {
        return;
      }
      while (ownsTarget()) {
        final target = _boundSeek(request.target, player.state.duration);
        request.target = target;
        try {
          await player.seek(target);
        } catch (error) {
          // User controls launch unawaited seeks. A rejected jump must not
          // discard a newer target or escape into Flutter's event loop.
          if (kDebugMode && ownsTarget()) {
            _debugPrint('User seek failed: ${error.runtimeType}');
          }
        }
        if (request.target == target) break;
      }
    } catch (error) {
      if (kDebugMode && ownsTarget()) {
        _debugPrint('Seek readiness failed: ${error.runtimeType}');
      }
    } finally {
      if (identical(_userSeek, request)) _userSeek = null;
      request.settled.complete();
    }
  }

  Future<void> play({bool forRecovery = false}) async {
    if (!_hasTransport) return;
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    final player = _player;
    if (!forRecovery &&
        (_shouldRefreshSignedUrl() || _recoveryPositionMs != null) &&
        !_isReconnectingCurrentStream) {
      _pausedAt = null;
      await _triggerMidPlaybackReconnect(consumeRetryBudget: false);
      // A failed restore must stay paused, not fall through to play at zero.
      return;
    }
    final wasPaused = _pausedAt != null;
    _pausedAt = null;
    if (state.useExoPlayer && _videoViewController != null) {
      _videoViewController!.play();
    } else if (player != null) {
      if (!await _waitForNativePlayerReady(player, sourceSessionId)) return;
      await player.play();
    } else {
      return;
    }
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    if (wasPaused) _refreshAutomaticStartupSilenceWatch();
    if (_backendIsBuffering) _onBufferingChanged(true);
  }

  Future<void> pause({
    bool onlyWhileBackgrounded = false,
    bool forRecovery = false,
  }) async {
    if (!_hasTransport) return;
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId) ||
        (onlyWhileBackgrounded && !_isAppBackgrounded)) {
      return;
    }
    _resetBufferWatchdog();
    _midPlaybackErrorTimer?.cancel();
    _midPlaybackErrorTimer = null;
    final player = _player;
    // The backend may already be paused for a recovery seek. A lifecycle
    // pause must not turn that temporary hold into an explicit user pause.
    final recordPause =
        !forRecovery &&
        !(onlyWhileBackgrounded &&
            _recoveryPositionMs != null &&
            _pausedAt == null);
    void recordExplicitPause() {
      if (!recordPause) return;
      _pausedAt = DateTime.now();
      _automaticEpisodeStartup?.cancelSilenceDeadline();
    }
    if (state.useExoPlayer && _videoViewController != null) {
      recordExplicitPause();
      _videoViewController!.pause();
    } else if (player != null) {
      if (!await _waitForNativePlayerReady(player, sourceSessionId)) return;
      if (onlyWhileBackgrounded && !_isAppBackgrounded) return;
      recordExplicitPause();
      await player.pause();
    }
  }

  bool _shouldRefreshSignedUrl() {
    final stream = state.currentStream;
    if (stream == null) return false;
    if (AppUtils.isLocalFile(stream.url)) return false;
    final token = stream.refreshUrl;
    if (token == null || token.isEmpty) return false;
    final pausedAt = _pausedAt;
    if (pausedAt == null) return false;
    return DateTime.now().difference(pausedAt) >=
        PlaybackRecoveryPolicy.signedUrlRefreshAfter;
  }

  bool get isPlaying {
    if (!_hasTransport) return false;
    if (state.useExoPlayer && _videoViewController != null) {
      return _videoViewController!.playbackState.value ==
          VideoControllerPlaybackState.playing;
    }

    return _player?.state.playing ?? false;
  }

  Future<void> togglePlayPause() async {
    if (isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> _selectSubtitleTrack(String? id, Player? player) async {
    if (_isDisposed || !identical(_player, player)) return;
    if (state.useExoPlayer && _videoViewController != null) {
      if (id == null) {
        _videoViewController!.setShowSubtitle(false);
        if (_videoViewController!.overrideSubtitle.value != null) {
          _videoViewController!.setOverrideSubtitle(null);
        }
        return;
      }

      _videoViewController!.setShowSubtitle(true);
      _videoViewController!.setOverrideSubtitle(id);
      return;
    }
    if (player == null) return;

    if (id == null) {
      await player.setSubtitleTrack(SubtitleTrack.no());
      return;
    }

    if (id.startsWith('external:')) {
      final url = id.substring('external:'.length);
      final subtitle = state.externalSubtitles.firstWhereOrNull(
        (sub) => sub.url == url,
      );
      if (subtitle != null) {
        await _setMediaKitExternalSubtitle(player, subtitle);
      }
      return;
    }

    final embeddedKey = id.startsWith('embedded:')
        ? id.substring('embedded:'.length)
        : id;
    final track = _findEmbeddedSubtitleTrack(embeddedKey, player);
    if (track != null) {
      await player.setSubtitleTrack(track);
    }
  }

  Future<void> _setMediaKitExternalSubtitle(Player player, SubtitleFile subtitle) {
    return player.setSubtitleTrack(
      SubtitleTrack.uri(
        subtitle.url,
        title: subtitle.label,
        language: subtitle.lang,
      ),
    );
  }

  SubtitleTrack? _findEmbeddedSubtitleTrack(String key, Player player) {
    final tracks = player.state.tracks.subtitle;
    if (tracks.isEmpty) return null;
    final byId = tracks.firstWhereOrNull((t) => t.id == key);
    if (byId != null) return byId;
    final lowerKey = key.toLowerCase();
    return tracks.firstWhereOrNull((t) {
      final lang = (t.language ?? '').toLowerCase();
      final title = (t.title ?? '').toLowerCase();
      return lang == lowerKey || title == lowerKey || title.contains(lowerKey);
    });
  }

  void _cancelAutoSubtitleSelection() {
    ++_autoSubtitleGeneration;
    _autoSubtitleTimer?.cancel();
    _autoSubtitleTimer = null;
    _autoSubtitleOnTrack = null;
  }

  void _scheduleAutoSubtitleSelection() {
    _cancelAutoSubtitleSelection();
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    final generation = _autoSubtitleGeneration;
    final player = _player;
    bool isActive() =>
        _isCurrentSourceSession(sourceSessionId) &&
        identical(_player, player) &&
        generation == _autoSubtitleGeneration;

    void select() {
      if (!isActive()) return;
      _autoSubtitleTimer?.cancel();
      _autoSubtitleTimer = null;
      _autoSubtitleOnTrack = null;
      unawaited(_autoSelectFirstSubtitleIfNeeded(player, isActive: isActive));
    }

    if (state.useExoPlayer) {
      _autoSubtitleTimer = Timer(const Duration(milliseconds: 800), select);
      return;
    }
    // Reuse the playback route's existing track listener.
    _autoSubtitleOnTrack = select;
    _autoSubtitleTimer = Timer(const Duration(seconds: 2), select);
  }

  Future<void> _autoSelectFirstSubtitleIfNeeded(
    Player? player, {
    required bool Function() isActive,
  }) async {
    if (!isActive()) return;
    try {
      final adaptive = state.useExoPlayer;
      final mediaKitState = adaptive ? null : player?.state;
      final currentId = adaptive
          ? _videoViewController?.overrideSubtitle.value
          : mediaKitState?.track.subtitle.id;
      final hasSelection =
          currentId != null && currentId != 'no' && currentId != 'auto';
      if (hasSelection) return;

      final external = state.externalSubtitles;
      if (external.isNotEmpty) {
        final subtitle = external.first;
        if (adaptive) {
          await _selectSubtitleTrack('external:${subtitle.url}', player);
        } else if (player != null) {
          // The first track is already known. Avoid encoding and looking it up
          // again as a synthetic selector ID.
          await _setMediaKitExternalSubtitle(player, subtitle);
        }
        return;
      }

      if (mediaKitState != null && player != null) {
        final embedded = mediaKitState.tracks.subtitle;
        if (embedded.isNotEmpty) {
          final first = embedded.first;
          final id = first.id;
          // Native IDs already identify this track. Keep the existing selector
          // rules for synthetic or prefixed IDs.
          if (id.startsWith('embedded:') || id.startsWith('external:')) {
            await _selectSubtitleTrack(id, player);
          } else {
            await player.setSubtitleTrack(first);
          }
        }
      }
    } catch (error) {
      // A native selection already in flight can finish after teardown.
      if (!isActive()) return;
      if (kDebugMode) _debugPrint('Auto subtitle selection failed: $error');
    }
  }

  Future<bool> _isStreamCandidateHealthy(
    StreamResult stream,
    http.Client client,
    bool Function() isAbandoned,
  ) async {
    if (AppUtils.isLocalFile(stream.url)) {
      return true;
    }

    final uri = Uri.parse(stream.url);
    final headers = <String, String>{...?stream.headers};

    try {
      final resp = await client
          .head(uri, headers: headers)
          .timeout(const Duration(seconds: 3));
      final contentType = resp.headers['content-type'];
      if (contentType != null &&
          contentType.trim().isNotEmpty &&
          isLikelyPlayableHttpResponse(
            uri: uri,
            statusCode: resp.statusCode,
            contentType: contentType,
          )) {
        return true;
      }
    } catch (_) {
      // Fall back to a ranged GET below.
    }

    if (isAbandoned()) return false;
    try {
      final request = http.Request('GET', uri);
      request.headers.addAll(headers);
      request.headers.putIfAbsent('Range', () => 'bytes=0-511');
      final resp = await client
          .send(request)
          .timeout(const Duration(seconds: 3));
      if (!isPlayableHttpProbeStatus(resp.statusCode)) {
        // The rejected status cannot become playable. Release this response
        // without waiting for a body or delaying the other candidates.
        resp.stream.listen(null, onError: (Object _) {}).cancel().ignore();
        return false;
      }
      final prefix = <int>[];
      await for (final chunk in resp.stream) {
        final remaining = 512 - prefix.length;
        if (remaining > 0) {
          prefix.addAll(chunk.take(remaining));
        }
        break;
      }
      return isLikelyPlayableHttpResponse(
        uri: uri,
        statusCode: resp.statusCode,
        contentType: resp.headers['content-type'],
        bodyPrefix: prefix,
      );
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadStreamAtIndex(
    int index, {
    int? sourceSessionId,
    bool manualSelection = false,
  }) async {
    sourceSessionId ??= state.sourceSessionId;
    if (_isDisposed) return;
    if (index < 0 || index >= state.streams.length) return;
    if (!_isCurrentSourceSession(sourceSessionId)) {
      return;
    }
    _cancelAutoSubtitleSelection();

    final stream = state.streams[index];
    // Ordinary source startup should not pay the cost of a repeat cache.
    _externalSubtitleInventory.clear();
    final subtitles = deduplicateExternalSubtitles(stream.subtitles);
    _markSourceAttempt(
      index,
      manualSelection
          ? SourceAttemptStatus.selected
          : SourceAttemptStatus.trying,
    );
    _manualSelectionPending = manualSelection;

    state = state.copyWith(
      currentStreamIndex: index,
      currentStream: stream,
      externalSubtitles: subtitles,
      isLive:
          _item.contentType == MultimediaContentType.livestream ||
          _isLiveStream(stream.url),
    );

    // Issue 1: Manual source selection after playback is confirmed should not
    // block the screen — use a non-blocking runtime phase so the current frame
    // stays visible while the new source opens.
    if (manualSelection && _hasConfirmedPlaybackFrame) {
      _enterRuntimePhase(kind: PlaybackUiPhaseKind.switchingSource);
    } else {
      _enterStartupPhase(kind: PlaybackUiPhaseKind.openingSource);
    }

    try {
      final playUrl = await _resolveStreamUrl(stream);
      if (playUrl == null) throw Exception("Failed to resolve stream URL");
      if (!_isCurrentSourceSession(sourceSessionId)) {
        return;
      }

      final resolvedIsLive = _detectResolvedLiveState(playUrl);
      final useVideoView = _canUseVideoViewForStream(
        playUrl,
        stream,
        isLive: resolvedIsLive,
      );
      if (!_isCurrentSourceSession(sourceSessionId)) {
        return;
      }
      state = state.copyWith(isLive: resolvedIsLive, isSeekable: !useVideoView);
      if (state.useExoPlayer != useVideoView && _hasConfirmedPlaybackFrame) {
        _enterRuntimePhase(kind: PlaybackUiPhaseKind.switchingEngine);
      }

      final headers = _buildPlaybackHeaders(stream);
      await _checkLocalVideoPayload(playUrl);
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      await _applyPlaybackProperties(
        headers,
        stream,
        useVideoView: useVideoView,
      );
      if (!_isCurrentSourceSession(sourceSessionId)) {
        return;
      }

      var holdForResume = false;
      final opened = await PlaybackResume.openWhenReady(
        isActive: () => _isCurrentSourceSession(sourceSessionId!),
        resolvePosition: () async =>
            !resolvedIsLive && _recoveryPositionMs != null
            ? _recoveryPositionMs!
            : await _resolveResumePosition(isLive: resolvedIsLive),
        open: (savedPos) async {
          holdForResume = PlaybackResume.shouldHoldUntilSeeked(savedPos);
          if (holdForResume) _pendingResumeSeekPosition = savedPos;
          await _openResolvedStream(
            playUrl,
            stream,
            headers,
            useVideoView: useVideoView,
            sourceSessionId: sourceSessionId!,
            play: !holdForResume,
          );
        },
      );
      if (!opened) return;
      if (!_hasConfirmedPlaybackFrame) {
        _enterStartupPhase(kind: PlaybackUiPhaseKind.bufferingInitial);
      }
      if (holdForResume) {
        final restored = await _flushPendingResumeSeek();
        if (!restored &&
            _isCurrentSourceSession(sourceSessionId) &&
            _recoveryPositionMs != null) {
          if (_pausedAt != null || (_isAppBackgrounded && !_isInPip)) {
            // Suspension is not a source failure. Resume the retained
            // checkpoint on this same source when playback is requested.
            return;
          }
          throw StateError('Playback recovery could not restore its position');
        }
      }
    } catch (e) {
      if (!_isCurrentSourceSession(sourceSessionId)) {
        return;
      }
      if (kDebugMode) _debugPrint("Stream $index failed: $e");
      _markSourceAttempt(index, SourceAttemptStatus.failed);
      if (e is LocalVideoPayloadProblem) {
        _showLocalVideoPayloadError(e);
        return;
      }
      if (manualSelection) {
        // Issue 2: Don't show "all sources failed" for a manual pick — revert
        // silently to the previously playing source instead.
        _revertToPreviousStream(
          _playerText(
            english: 'Source unavailable. Returning to the previous one.',
            arabic: 'تعذّر تشغيل المصدر. جارٍ الرجوع للسابق.',
          ),
        );
        return;
      }
      unawaited(_retryNextStream(sourceSessionId: sourceSessionId));
    }
  }

  // The chosen object matters: the same transport can advertise several
  // renditions or track headers. Keep the cheap common path for retry.
  int _sourceIndex(StreamResult target) {
    final rows = state.streams;
    final active = state.currentStreamIndex;
    if (active >= 0 && active < rows.length && identical(rows[active], target)) {
      return active;
    }
    int? sameServer;
    int? sameRendition;
    late final url = target.url;
    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      if (identical(row, target)) return index;
      if (row.url != url || row.source != target.source) continue;
      sameServer ??= index;
      if (row.quality != target.quality) continue;
      sameRendition ??= index;
      if (row.requiresResolution == target.requiresResolution &&
          identical(row.headers, target.headers) &&
          identical(row.subtitles, target.subtitles) &&
          row.refreshUrl == target.refreshUrl) {
        return index;
      }
    }
    return sameRendition ?? sameServer ?? active;
  }

  Future<void> _changeStream(
    StreamResult stream, {
    bool isRevert = false,
    bool resetPosition = false,
    bool manualSelection = false,
  }) async {
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    _cancelAutoSubtitleSelection();
    final restoreIndex = _previousStreamIndex;
    if (!isRevert) {
      _previousStreamIndex = state.currentStreamIndex;
      state = state.copyWith(
        previousStream: state.currentStream,
        currentStreamIndex: _sourceIndex(stream),
      );
    }

    // Track that this is a user-initiated switch so the error listeners can
    // revert to the previous source instead of falling through to retryNextStream.
    if (manualSelection && !isRevert) {
      _manualSelectionPending = true;
    }

    // Capture current position before we switch engines/streams.
    // Read from whichever engine is currently active.
    final oldPos = state.useExoPlayer
        ? Duration(milliseconds: _videoViewController?.position.value ?? 0)
        : (_player?.state.position ?? Duration.zero);
    final holdPosition = oldPos > Duration.zero && !resetPosition;

    _enterRuntimePhase(kind: PlaybackUiPhaseKind.switchingSource);

    try {
      final playUrl = await _resolveStreamUrl(stream);
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      if (playUrl == null) throw Exception("Failed to resolve stream URL");
      final subtitles = _externalSubtitleInventory.project(stream.subtitles);

      final resolvedIsLive = _detectResolvedLiveState(playUrl);
      final useVideoView = _canUseVideoViewForStream(
        playUrl,
        stream,
        isLive: resolvedIsLive,
      );
      if (state.useExoPlayer != useVideoView && _hasConfirmedPlaybackFrame) {
        _enterRuntimePhase(kind: PlaybackUiPhaseKind.switchingEngine);
      }
      state = state.copyWith(
        currentStream: stream,
        externalSubtitles: subtitles,
        isLive: resolvedIsLive,
        isSeekable: !useVideoView,
      );

      final headers = _buildPlaybackHeaders(stream);
      await _checkLocalVideoPayload(playUrl);
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      await _applyPlaybackProperties(
        headers,
        stream,
        useVideoView: useVideoView,
      );
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      await _openResolvedStream(
        playUrl,
        stream,
        headers,
        useVideoView: useVideoView,
        sourceSessionId: sourceSessionId,
        play: !holdPosition,
        preservePause: manualSelection || isRevert,
      );

      if (!_isCurrentSourceSession(sourceSessionId)) return;
      if (holdPosition) {
        await _seekThenPlay(
          oldPos.inMilliseconds,
          preservePause: manualSelection || isRevert,
        );
      } else if (resetPosition && state.canSeek) {
        // Internal recovery is not user scrubbing. Propagate seek failures
        // into the existing source retry path rather than consuming them.
        _isNextEpisodeOverlayForced = false;
        if (state.useExoPlayer) {
          _videoViewController?.seekTo(0, fast: true);
        } else if (_player != null) {
          await _player!.seek(Duration.zero);
        }
      }
      // Restore the cursor only once the previous source actually reopened.
      // No catalogue rescan, and no pointing into a reordered/replaced list.
      if (isRevert &&
          _isCurrentSourceSession(sourceSessionId) &&
          identical(state.currentStream, stream) &&
          restoreIndex != state.currentStreamIndex &&
          restoreIndex >= 0 &&
          restoreIndex < state.streams.length &&
          identical(state.streams[restoreIndex], stream)) {
        state = state.copyWith(currentStreamIndex: restoreIndex);
      }
    } catch (e) {
      if (!_isCurrentSourceSession(sourceSessionId)) return;
      if (e is LocalVideoPayloadProblem) {
        _showLocalVideoPayloadError(e);
        return;
      }
      _manualSelectionPending = false;
      if (kDebugMode) _debugPrint("Change stream failed: $e");
      if (isRevert) {
        state = state.copyWith(
          errorMessage: _playerText(
            english: 'Could not restore the previous source.',
            arabic: 'فشل الرجوع: $e',
          ),
        );
      } else {
        _revertToPreviousStream(
          _playerText(
            english: 'Could not switch sources. Returning to the previous one.',
            arabic: 'تعذّر تبديل المصدر. جارٍ الرجوع للسابق.',
          ),
        );
      }
    }
  }

  Future<void> _retryNextStream({int? sourceSessionId}) async {
    if (sourceSessionId != null && !_isCurrentSourceSession(sourceSessionId)) {
      return;
    }
    if (_hasConfirmedPlaybackFrame && !state.isLive) {
      _recoveryPositionMs ??= _currentPosition > Duration.zero
          ? _currentPosition.inMilliseconds
          : _lastKnownPlaybackPositionMs;
    }
    _resetBufferWatchdog();
    _resetMidPlaybackReconnect();

    final startup = _automaticEpisodeStartup;
    if (startup != null &&
        !_hasConfirmedPlaybackFrame &&
        startup.session == state.sourceSessionId &&
        state.currentStream != null) {
      await _retryAutomaticEpisodeStartup(startup);
      return;
    }

    // Find the next index that isn't already failed
    int nextIndex = state.currentStreamIndex + 1;
    SourceAttemptEntry? nextAttempt;
    while (nextIndex < state.streams.length) {
      nextAttempt = _sourceAttemptAt(nextIndex);
      if (nextAttempt?.status != SourceAttemptStatus.failed) break;
      nextIndex++;
    }

    if (nextIndex < state.streams.length) {
      // If nextIndex already passed the health check in a prior batch (status=trying),
      // reuse it directly — no need to re-check.
      final alreadyHealthChecked =
          nextAttempt?.status == SourceAttemptStatus.trying;

      int targetIndex = nextIndex;

      if (alreadyHealthChecked) {
        // Fast path: nextIndex was already confirmed healthy in the previous batch.
        _enterStartupPhase(kind: PlaybackUiPhaseKind.checkingSources);
      } else if (state.streams.length > nextIndex + 1 &&
          !state.sourceAttempts.any(
            (e) =>
                e.index > nextIndex && e.status != SourceAttemptStatus.pending,
          )) {
        // Batch path: entering a new, unchecked window — run parallel health check.
        final checkCount = (state.streams.length - nextIndex) > 3
            ? 3
            : (state.streams.length - nextIndex);

        // Mark all batch candidates as `trying` BEFORE the parallel check so the
        // source list shows the correct status, and enter a counter-free phase so
        // "Source X of N" doesn't linger from the previous failed source.
        final batchIndices = {
          for (int i = 0; i < checkCount; i++)
            (nextIndex + i) % state.streams.length,
        };
        _markParallelSourceAttempts(batchIndices);
        _enterStartupPhase(kind: PlaybackUiPhaseKind.checkingSources);

        targetIndex = await _findFirstWorkingStream(
          state.streams,
          startIndex: nextIndex,
          limit: checkCount,
          sourceSessionId: sourceSessionId,
        );
        if (sourceSessionId != null &&
            !_isCurrentSourceSession(sourceSessionId)) {
          return;
        }
      } else {
        // Single next source (last in list, or all others already checked).
        _enterStartupPhase(kind: PlaybackUiPhaseKind.checkingSources);
      }

      _markSourceAttempt(targetIndex, SourceAttemptStatus.trying);
      unawaited(
        _loadStreamAtIndex(targetIndex, sourceSessionId: sourceSessionId),
      );
    } else {
      // All sources exhausted — always show the blocking error overlay regardless
      // of whether playback had started. The overlay has a "Go Back" button.
      _enterAllSourcesFailedPhase();
    }
  }

  void _revertToPreviousStream(String message) {
    if (state.previousStream == null) {
      // No previous stream to revert to — skip to the next available source.
      _retryNextStream(sourceSessionId: state.sourceSessionId);
      return;
    }
    _revertMessage = message;
    _changeStream(state.previousStream!, isRevert: true);
  }

  /// Consumed by the UI to show a one-time snackbar/toast. Null after read.
  String? _revertMessage;
  String? consumeRevertMessage() {
    final msg = _revertMessage;
    _revertMessage = null;
    return msg;
  }

  /// Reset per-episode playback state before an in-place episode swap.
  /// This prevents the previous episode's resume position and skip segments
  /// from leaking into the newly selected episode.
  void _resetPerEpisodeState() {
    _resetMidPlaybackReconnect();
    _resetBufferWatchdog();
    _pausedAt = null;
    _waitingForNetworkRecovery = false;
    _wasNetworkOffline = false;
    _hasMarkedWatched = false;
    _pendingContinueCheckpoint = null;
    _lastKnownPlaybackPositionMs = 0;
    _lastKnownPlaybackDurationMs = 0;
    _recoveryPositionMs = null;
    _lastSavedPosition = Duration.zero;
    _resetSkipDuration();
    if (state.skipSegments.isNotEmpty) {
      state = state.copyWith(skipSegments: const []);
    }
    unawaited(setSubtitleDelay(0.0));
  }

  Future<void> _recordEpisodeOpened(Episode episode) async {
    await ref
        .read(watchHistoryProvider.notifier)
        .recordOpened(
          _item,
          lastEpisodeUrl: episode.url,
          season: episode.season,
          episode: episode.episode,
          episodeTitle: episodeTitleForStorage(
            episode: episode.episode,
            title: episode.name,
            isFinal: episode.isFinal,
            serverName: episode.serverName,
          ),
          episodeServerName: episode.serverName,
          episodeServerNumber: episode.serverNumber,
          episodePosterUrl: _episodeArtwork(episode),
        );
  }

  /// Asks the provider for the next episode's sources while this one is
  /// still playing, so choosing "next" does not begin with a wait.
  ///
  /// The episode the viewer actually reaches depends on the filler setting,
  /// so warm that one rather than the one merely adjacent.
  void _warmNextEpisodeSources(Episode next) {
    if (_isDisposed) return;
    // Nothing here is worth an exception reaching the caller: this is work
    // done ahead of a request nobody has made yet, and the real request
    // reports its own failures.
    try {
      final settings = ref.read(playerSettingsProvider).asData?.value;
      if (settings != null && !settings.prefetchNextEpisode) return;

      final skipsFiller =
          settings?.fillerBehaviour == FillerBehaviour.skip && next.isFiller;
      final fillerEpisodes = skipsFiller ? _item.episodes : null;
      final previous = _nextEpisodeWarmAttempt;
      late final nextUrl = next.url;
      if (previous != null &&
          previous.sourceSessionId == state.sourceSessionId &&
          previous.skipsFiller == skipsFiller &&
          identical(previous.fillerEpisodes, fillerEpisodes) &&
          (identical(previous.next, next) || previous.nextUrl == nextUrl)) {
        return;
      }

      final target = skipsFiller ? (nextStoryEpisodeOrNull ?? next) : next;
      final targetUrl = identical(target, next) ? nextUrl : target.url;
      if (targetUrl.trim().isEmpty) return;

      final provider = _resolveProvider();
      if (provider == null) return;
      // The source cache deliberately forgets failures so an explicit fetch
      // can retry. A clock tick is not an explicit request: don't start that
      // work again on every tick when the viewer is offline or a server fails.
      _nextEpisodeWarmAttempt = (
        sourceSessionId: state.sourceSessionId,
        next: next,
        nextUrl: nextUrl,
        skipsFiller: skipsFiller,
        fillerEpisodes: fillerEpisodes,
      );
      ref.read(streamSourcePrefetchProvider).warm(provider, targetUrl);
    } catch (e) {
      if (kDebugMode) _debugPrint('Next-episode prefetch skipped: $e');
    }
  }

  Future<void> playNextEpisode({StreamResult? selectedSource}) async {
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    // Filler is stepped over only when the viewer asked for that, and only
    // when a story episode actually follows — a season that ends in filler
    // still plays on rather than stopping dead.
    final behaviour =
        ref.read(playerSettingsProvider).asData?.value.fillerBehaviour ??
        FillerBehaviour.note;
    final adjacent = this.nextEpisode;
    if (adjacent == null) return;
    final nextEpisode =
        behaviour == FillerBehaviour.skip && adjacent.isFiller
        ? nextStoryEpisodeOrNull ?? adjacent
        : adjacent;

    // A source chosen for the episode we were about to play does not apply
    // to the one filler-skipping landed on.
    if (nextEpisode.url != adjacent.url) selectedSource = null;

    await _loadEpisode(
      nextEpisode,
      selectedSource: selectedSource,
      replacePending: true,
    );
  }

  Future<List<StreamResult>>? _startDeferredSourceResolution(String url) {
    final provider = _resolveProvider();
    if (provider == null || !provider.isExplicitStreamSelection(url)) {
      return null;
    }
    final request = provider.loadStreams(url);
    request.ignore();
    return request;
  }

  void dismissNextEpisodeOverlay() {
    _userDismissedOverlay = true;
    state = state.copyWith(showNextEpisodeOverlay: false);
  }

  void openEpisodeList() {
    state = state.copyWith(showEpisodeList: true);
  }

  void closeEpisodeList() {
    if (!state.showEpisodeList) return;
    state = state.copyWith(showEpisodeList: false);
  }

  Future<void> loadEpisode(
    Episode episode, {
    StreamResult? selectedSource,
  }) => _loadEpisode(episode, selectedSource: selectedSource);

  Future<void> replaceEpisode(Episode episode, StreamResult selectedSource) =>
      _loadEpisode(episode, selectedSource: selectedSource, replacePending: true);

  /// Start automatic discovery inside this route, after the usual local-file
  /// check. Settings and newer episode choices can supersede that discovery.
  Future<void> replaceEpisodeAutomatically(Episode episode) => _loadEpisode(
    episode,
    replacePending: true,
    autoSelectEpisodeSource: true,
  );

  Future<void> _loadEpisode(
    Episode episode, {
    StreamResult? selectedSource,
    bool replacePending = false,
    bool autoSelectEpisodeSource = false,
  }) async {
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId) ||
        (state.isLoading && !replacePending)) {
      return;
    }
    final choice = ++_episodeChoice;
    bool ownsChoice() =>
        choice == _episodeChoice && _isCurrentSourceSession(sourceSessionId);
    state = state.copyWith(showEpisodeList: false);

    saveProgress();

    final localFile = await ref
        .read(downloadedFilesProvider.notifier)
        .resolveEpisodeFileForPlayback(_item, episode: episode);

    if (!ownsChoice()) return;
    if (selectedSource is SavedEpisodePlaybackSource && localFile == null) {
      // The exact file was removed or failed integrity after the chooser.
      // Do not open its old path or replace the current episode with a source
      // the viewer did not choose.
      ref
          .read(notificationServiceProvider)
          .showError(
            _playerText(
              english: 'Could not open the saved file. Try again.',
              arabic: 'تعذّر فتح الملف المحفوظ. حاول مجددًا.',
            ),
          );
      return;
    }
    final bool isLocal = localFile != null;
    final automatic = autoSelectEpisodeSource && !isLocal;
    final bool useDirectSelectedSource =
        !isLocal &&
        selectedSource != null &&
        !selectedSource.requiresResolution;
    final String finalUrl =
        localFile?.path ??
        ((selectedSource?.requiresResolution ?? false)
            ? selectedSource!.url
            : episode.url);
    final sourceResolution = automatic || isLocal
        ? null
        : _startDeferredSourceResolution(finalUrl);

    await pause();
    if (!ownsChoice()) return;

    final episodeSession = _beginSourceSession(resetAttempts: true);
    _awaitingEpisodeMedia = automatic;
    _episode = episode;
    _videoUrl = finalUrl;
    _progressUrl = episode.url;
    _hasConfirmedPlaybackFrame = false;
    _suppressNextEpisodeDetection = true;
    _resetPerEpisodeState();
    _maybeFetchSkipSegments();

    state = state.copyWith(
      playerTitle: _item.title,
      activeEpisodeUrl: episode.url,
      clearEpisodeSources: automatic,
      showNextEpisodeOverlay: false,
      clearError: true,
      uiPhase: const PlaybackUiPhase(
        kind: PlaybackUiPhaseKind.loadingNextEpisode,
        fullscreenBlocking: true,
      ),
    );
    // A playable source should not wait for the local history write, just
    // as when opening the player. A failed write must not strand loading.
    _recordEpisodeOpened(episode).ignore();
    if (!_isCurrentSourceSession(episodeSession)) return;

    if (useDirectSelectedSource) {
      // `selectedSource` is already promoted to non-null by the
      // `useDirectSelectedSource` guard computed above, so no `!` is needed.
      state = state.copyWith(
        streams: <StreamResult>[selectedSource],
        currentStreamIndex: 0,
      );
      _setSourceAttemptsFromStreams(<StreamResult>[selectedSource]);
      await _loadStreamAtIndex(0, sourceSessionId: episodeSession);
      return;
    }

    await _initStream(
      requestedPhaseKind: PlaybackUiPhaseKind.loadingNextEpisode,
      forceNewSourceSession: false,
      sourceResolution: sourceResolution,
      autoSelectEpisodeSource: automatic,
    );
    if (automatic) await _applyStartupSettings(episodeSession, _player);
  }

  void saveProgress() {
    if (!_isInitialized || _awaitingEpisodeMedia || _isStandaloneLocalVideo) {
      return;
    }
    try {
      // Read position/duration from whichever engine is currently active.
      int pos;
      int dur;
      if (_videoViewOwnsEvents && _videoViewController != null) {
        pos = _videoViewController!.position.value;
        dur = _videoViewController!.mediaInfo.value?.duration ?? 0;
      } else if (_player != null) {
        final playback = _player!.state;
        pos = playback.position.inMilliseconds;
        dur = playback.duration.inMilliseconds;
      } else {
        return;
      }

      // Closing a downloaded/local file can clear the engine timeline before
      // the final pause/dispose callback. Fall back only when the current
      // duration is invalid, so an intentional seek to 0 is still respected.
      if (dur < 30000 && _lastKnownPlaybackDurationMs >= 30000) {
        dur = _lastKnownPlaybackDurationMs;
        if (pos <= 0 && _lastKnownPlaybackPositionMs > 0) {
          pos = _lastKnownPlaybackPositionMs;
        }
      }
      // An opening renderer can report a real duration alongside its
      // initial clock reset. Do not replace a bookmark before its seek lands.
      final pendingResume = _pendingResumeSeekPosition;
      if (pendingResume != null &&
          !PlaybackResume.confirmsResumePosition(
            currentMs: pos,
            targetMs: pendingResume,
          )) {
        return;
      }
      if (pos > 0) _lastKnownPlaybackPositionMs = pos;
      if (dur >= 30000) _lastKnownPlaybackDurationMs = dur;
      final isLivestream =
          _item.contentType == MultimediaContentType.livestream;

      // Livestreams: save to history without progress (position=0, duration=0)
      if (isLivestream) {
        // Reuse the ordinary pending-write gate for overlapping pause/Back.
        // Do not save temporary live URLs or any episode metadata.
        _writeContinueCheckpoint(position: 0, duration: 0);
        return;
      }

      if (dur < 30000) return;

      final double progressPercent = (pos / dur) * 100;
      final bool isSeries =
          (_item.contentType == MultimediaContentType.series ||
          _item.contentType == MultimediaContentType.anime);
      final currentEpisode = _resolveCurrentEpisode();
      // Mark watched locally once playback reaches 90%.
      if (progressPercent >= 90) {
        if (!_hasMarkedWatched) {
          if (isSeries && currentEpisode != null) {
            unawaited(
              setEpisodeWatchedFor(
                ref.read(episodeWatchRepositoryProvider),
                _item,
                currentEpisode,
                true,
              ).catchError((Object error) {
                talker.error('Failed to save local watched state', error);
              }),
            );
          }
          _hasMarkedWatched = true;
        }

        if (!isSeries) {
          _pendingContinueCheckpoint = null;
          unawaited(
            ref.read(continueWatchingProvider.notifier).removeForItem(_item),
          );
          return;
        } else if (currentEpisode != null) {
          final nextEpisode = _completedEpisodeLookup.next(
            _item.episodes,
            currentEpisode,
          );
          if (nextEpisode != null) {
            // The final clock checkpoint, pause and exit can all request
            // this same next-episode bookmark while its write is in flight.
            _writeContinueCheckpoint(
              position: 0,
              duration: 0,
              episodeUrl: nextEpisode.url,
              episode: nextEpisode,
            );
            return;
          } else {
            // Last episode of the series completed.
            _pendingContinueCheckpoint = null;
            unawaited(
              ref.read(continueWatchingProvider.notifier).removeForItem(_item),
            );
            return;
          }
        }
        _pendingContinueCheckpoint = null;
      }

      // 3. Normal local progress saving.
      if (progressPercent > 5 || isSeries) {
        _writeContinueCheckpoint(
          position: pos,
          duration: dur,
          streamUrl: state.currentStream?.url,
          episodeUrl: currentEpisode?.url ?? _currentProgressUrl,
          episode: currentEpisode,
        );
      }
    } catch (e) {
      if (kDebugMode) _debugPrint("History save failed: $e");
    }
  }

  void _writeContinueCheckpoint({
    required int position,
    required int duration,
    String? streamUrl,
    String? episodeUrl,
    Episode? episode,
  }) {
    final item = _item;
    final live = item.contentType == MultimediaContentType.livestream;
    final values = (
      position: position,
      duration: duration,
      streamUrl: streamUrl,
      episodeUrl: episodeUrl,
      accountRevision: ref.read(accountDataRevisionProvider),
      liveOwner: live
          ? (session: state.sourceSessionId, opening: _rendererOpen)
          : null,
    );
    final pending = _pendingContinueCheckpoint;
    // Pause, progress thresholds and Back can meet while Hive is still
    // writing the same bookmark. Don't queue another local write and sync
    // for that same intent. A newer/different checkpoint always goes through.
    if (pending != null &&
        identical(pending.item, item) &&
        identical(pending.episode, episode) &&
        pending.values == values) {
      pending.retryOnFailure = true;
      return;
    }

    final notifier = ref.read(continueWatchingProvider.notifier);
    final checkpoint = _PendingContinueCheckpoint(item, episode, values);
    final artwork = live ? null : _episodeArtwork(episode);
    final title = episode == null
        ? null
        : episodeTitleForStorage(
            episode: episode.episode,
            title: episode.name,
            isFinal: episode.isFinal,
            serverName: episode.serverName,
          );

    Future<void> write() => notifier.saveProgress(
      item,
      position,
      duration,
      lastStreamUrl: streamUrl,
      lastEpisodeUrl: episodeUrl,
      season: episode?.season,
      episode: episode?.episode,
      episodeTitle: title,
      episodeServerName: episode?.serverName,
      episodeServerNumber: episode?.serverNumber,
      episodePosterUrl: artwork,
    );
    _pendingContinueCheckpoint = checkpoint;
    unawaited(() async {
      try {
        try {
          await write();
        } catch (_) {
          // Preserve one retry if an overlapping save was suppressed, but
          // never replay an old checkpoint over a newer intent or account.
          if (!checkpoint.retryOnFailure ||
              !identical(_pendingContinueCheckpoint, checkpoint) ||
              !ref.mounted ||
              ref.read(accountDataRevisionProvider) != values.accountRevision) {
            rethrow;
          }
          await write();
        }
      } catch (error) {
        if (kDebugMode) _debugPrint('History save failed: $error');
      } finally {
        if (identical(_pendingContinueCheckpoint, checkpoint)) {
          _pendingContinueCheckpoint = null;
        }
      }
    }());
  }

  void _retireLiveCheckpoint() {
    // Live checkpoints deliberately omit temporary stream URLs. A source
    // replacement (even a same-session quality change) must not share an
    // older open's pending write or retry its failed history intent.
    if (_pendingContinueCheckpoint?.values.liveOwner != null) {
      _pendingContinueCheckpoint = null;
    }
  }

  void disposeController({
    Player? player,
    Future<void>? retainPresentationUntil,
  }) {
    // A departing route can finish its animation after another player opens.
    if (player != null && _isInitialized && !identical(_player, player)) return;
    if (_isDisposed) return;
    _liveUrlClassifier.clear();
    _completedEpisodeLookup.clear();
    _externalSubtitleInventory.clear();
    _isDisposed = true;
    releaseOptionalUpscaling();
    _clearVideoViewListeners();
    _skipDuration.cancel();
    _cancelAutoSubtitleSelection();
    _disableAnime4kMetal(after: retainPresentationUntil);
    _userSeek = null;
    final closingSession = ++_sourceSessionSerial;
    _sourceExtractions = null;
    _replaceAutomaticEpisodeStartup(null);
    _retireHealthProbeBatches();
    _cancelHlsMasterRequests();
    _nextEpisodeOverlayLookup = null;
    _nextEpisodeWarmAttempt = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _bufferWatchdogTimer?.cancel();
    _bufferWatchdogTimer = null;
    _bufferingHideTimer?.cancel();
    _bufferingHideTimer = null;
    _stallRecoveryGuardTimer?.cancel();
    _stallRecoveryGuardTimer = null;

    _errorSub?.cancel();
    _playingSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _bufferingSub?.cancel();
    _completedSub?.cancel();
    _rateSub?.cancel();
    _logSub?.cancel();
    // _trackSub was previously only cancelled in the ref.onDispose safety
    // net (line ~661). If the controller is disposed via this explicit path
    // it would leak the subscription — fixes audit finding H3.
    _trackSub?.cancel();
    _connectivitySub?.cancel();
    _connectivitySub = null;
    _midPlaybackRetryTimer?.cancel();
    _midPlaybackRetryTimer = null;
    _midPlaybackErrorTimer?.cancel();
    _midPlaybackErrorTimer = null;

    // Keep the pending bookmark through the final checkpoint decision.
    if (_isInitialized) saveProgress();
    _pendingResumeSeekPosition = null;
    // PlayerState() is a blocking startup screen. Publishing it at pop
    // would cover the video with episode art while the route is reversing.
    Future.microtask(() async {
      if (retainPresentationUntil != null) await retainPresentationUntil;
      if (ref.mounted &&
          _isDisposed &&
          _sourceSessionSerial == closingSession) {
        state = const PlayerState();
      }
    });
  }

  void _retireHealthProbeBatches() {
    final batches = _healthProbeBatches;
    _healthProbeBatches = null;
    if (batches == null) return;
    for (final retire in batches) {
      retire();
    }
  }

  Future<int> _findFirstWorkingStream(
    List<StreamResult> streams, {
    required int startIndex,
    required int limit,
    int? sourceSessionId,
  }) async {
    if (streams.isEmpty) return 0;

    // Safety check for start index
    final int start = startIndex.clamp(0, streams.length - 1);

    // Extract candidates (circular if needed, though usually not)
    final candidates = <int>[];
    for (int i = 0; i < limit; i++) {
      final idx = (start + i) % streams.length;
      if (!candidates.contains(idx)) candidates.add(idx);
    }

    if (candidates.length <= 1) return start;

    Set<VoidCallback>? owner;
    VoidCallback? closeBatch;
    var abandoned = false;
    bool isAbandoned() => abandoned;
    try {
      if (sourceSessionId != null &&
          !_isCurrentSourceSession(sourceSessionId)) {
        return start;
      }
      if (kDebugMode) {
        _debugPrint(
          "Starting parallel health check for ${candidates.length} streams",
        );
      }
      // Early-exit parallel check: all candidates start simultaneously, but we
      // resolve as soon as the highest-priority healthy result is available.
      // Example with [0,1,2]: if 0 passes → done immediately (don't wait for 1,2).
      // If 0 fails and 1 passes → done (don't wait for 2).
      // If 0 and 2 have results but 1 is still in flight → wait (1 outranks 2).
      final client = http.Client();
      final completer = Completer<int>();
      final results = <int, bool>{}; // idx → isHealthy
      void release() {
        if (abandoned) return;
        abandoned = true;
        if (!completer.isCompleted) completer.complete(start);
        try {
          client.close();
        } catch (_) {
          // A retiring batch must not delay or break a replacement source.
        }
      }

      closeBatch = release;
      final currentOwner = _healthProbeBatches ??= <VoidCallback>{};
      owner = currentOwner;
      currentOwner.add(release);

      for (final idx in candidates) {
        unawaited(
          _isStreamCandidateHealthy(streams[idx], client, isAbandoned)
              .then((isHealthy) {
                if (completer.isCompleted) return;
                if (!isHealthy) {
                  _markSourceAttempt(idx, SourceAttemptStatus.failed);
                }
                results[idx] = isHealthy;

                // Walk candidates in preference order; stop at the first one
                // whose result we have and which is healthy.
                for (final c in candidates) {
                  if (!results.containsKey(c)) {
                    break; // still waiting for a higher-priority one
                  }
                  if (results[c]!) {
                    if (kDebugMode) {
                      _debugPrint("Stream $c is healthy (early-exit)");
                    }
                    completer.complete(c);
                    return;
                  }
                }
                // All results are in and all failed → fall back to start
                if (results.length == candidates.length &&
                    !completer.isCompleted) {
                  completer.complete(start);
                }
              })
              .catchError((_) {
                if (completer.isCompleted) return;
                results[idx] = false;
                _markSourceAttempt(idx, SourceAttemptStatus.failed);
                if (results.length == candidates.length) {
                  completer.complete(start);
                }
              }),
        );
      }

      final winner = await completer.future;
      if (sourceSessionId != null &&
          !_isCurrentSourceSession(sourceSessionId)) {
        return start;
      }
      return winner;
    } catch (e) {
      if (kDebugMode) _debugPrint("Parallel check failed: $e");
    } finally {
      // Old asynchronous cleanup can only remove its own registration.
      if (closeBatch != null) {
        final registered = owner!;
        registered.remove(closeBatch);
        if (registered.isEmpty &&
            identical(_healthProbeBatches, registered)) {
          _healthProbeBatches = null;
        }
        closeBatch();
      }
    }

    return start; // Fallback to initial
  }

  Future<String?> _resolveStreamUrl(
    StreamResult stream, {
    bool forceRefresh = false,
  }) async {
    final sourceSessionId = state.sourceSessionId;
    final token = stream.refreshUrl;
    final shouldRefresh = forceRefresh && token != null && token.isNotEmpty;
    if (shouldRefresh) {
      final provider = _resolveProvider();
      if (provider != null) {
        final fresh = await provider.loadStreams(token);
        if (!_isCurrentSourceSession(sourceSessionId)) return null;
        if (fresh.isEmpty) {
          throw StateError('Failed to re-resolve stream URL');
        }
        final resolved = fresh.first;
        final merged = stream.copyWith(
          url: resolved.url,
          headers: resolved.headers,
          quality: resolved.quality,
          refreshUrl: resolved.refreshUrl ?? token,
        );
        _replaceCurrentStream(merged);
        return AppUtils.normalizeUrl(merged.url);
      }
    }
    return AppUtils.normalizeUrl(stream.url);
  }

  void _replaceCurrentStream(StreamResult updated) {
    final streams = List<StreamResult>.from(state.streams);
    final index = state.currentStreamIndex;
    if (index >= 0 && index < streams.length) {
      streams[index] = updated;
    }
    state = state.copyWith(streams: streams, currentStream: updated);
  }

  /// Applies per-playback MPV properties (headers, cookies, DRM).
  Future<void> _applyPlaybackProperties(
    Map<String, String> headers,
    StreamResult stream, {
    required bool useVideoView,
  }) async {
    _logRedactor.addSecrets([
      stream.url,
      if (_isStandaloneLocalVideo) Uri.parse(stream.url).toFilePath(),
      stream.refreshUrl,
      stream.drmKid,
      stream.drmKey,
      stream.licenseUrl,
      ...headers.values,
    ]);
    final player = _player;
    if (player == null) return;
    // Backend diagnostics may echo credentials outside their original labels.
    if (kDebugMode) {
      _debugPrint(
        '[Player] Opening stream — url=${stream.url} '
        'source=${stream.source} '
        'isLive=${_isLiveStream(stream.url)} '
        'drmKid=${stream.drmKid} drmKey=${stream.drmKey} '
        'licenseUrl=${stream.licenseUrl}',
      );
      _debugPrint('[Player] Headers for stream: $headers');
      // Enable mpv internal log for every stream so HLS variant selection
      // and segment fetch errors appear in logcat regardless of live/VOD.
      _logSub ??= player.stream.log.listen((log) {
        // Always forward warn/error/fatal; also forward verbose hls/lavf lines
        // that match keywords useful for diagnosing auth / track selection issues.
        if (log.level == 'warn' ||
            log.level == 'error' ||
            log.level == 'fatal' ||
            log.text.contains('hls') ||
            log.text.contains('m3u8') ||
            log.text.contains('variant') ||
            log.text.contains('rendition') ||
            log.text.contains('opening') ||
            log.text.contains('Opening') ||
            log.text.contains('lavf') ||
            log.text.contains('audio') ||
            log.text.contains('video') ||
            log.text.contains('track') ||
            log.text.contains('stream') ||
            log.text.contains('codec') ||
            log.text.contains('403') ||
            log.text.contains('404') ||
            log.text.contains('401') ||
            log.text.contains('redirect') ||
            log.text.contains('cookie') ||
            log.text.contains('header') ||
            log.text.contains('http://') ||
            log.text.contains('https://')) {
          _debugPrint('[MPV/${log.level}] ${log.text}');
        }
      });
    }

    if (player.platform is NativePlayer) {
      final native = player.platform as NativePlayer;

      final lowerHeaders = headers.map((k, v) => MapEntry(k.toLowerCase(), v));

      // Propagate ALL provided headers to MPV (Critical for cookies/auth).
      if (lowerHeaders.isNotEmpty) {
        final fields = encodeMpvPlaybackHeaders(lowerHeaders);
        if (kDebugMode) {
          _debugPrint('Player: Setting http-header-fields: $fields');
        }
        await native.setProperty('http-header-fields', fields);
      }

      // Also set dedicated properties for better compatibility
      if (lowerHeaders.containsKey('user-agent')) {
        await native.setProperty('user-agent', lowerHeaders['user-agent']!);
      }
      if (lowerHeaders.containsKey('referer')) {
        await native.setProperty('referrer', lowerHeaders['referer']!);
      }

      final isLivePattern =
          _isLiveStream(stream.url) ||
          _item.contentType == MultimediaContentType.livestream;

      // Live playback sets its own hardware policy below. Avoid first
      // writing the VOD preference that the live path would overwrite.
      if (!isLivePattern) {
        final settings = ref.read(playerSettingsProvider).asData?.value;
        final allowHardware =
            !_forceSoftwareDecode && (settings?.hardwareDecoding ?? true);
        await native.setProperty(
          'hwdec',
          allowHardware ? (Platform.isWindows ? 'auto-safe' : 'auto') : 'no',
        );
      }

      // 1. Performance tuning & Anti-Looping
      await native.setProperty('cache', 'yes');

      // Accumulates demuxer-lavf-o options; applied as one combined call below
      // to prevent later additions (e.g. DRM key) from silently overwriting
      // earlier ones (e.g. live reconnect seg_max_retry).
      final demuxerLavfOpts = <String>[];

      // Propagate auth headers to lavf's internal HTTP client.
      // http-header-fields only covers mpv's stream layer; lavf's HLS demuxer
      // fetches EXT-X-MAP init segments, child playlists, and alternate audio
      // rendition playlists through its own HTTP context.
      //
      // We use 'headers=Cookie: VALUE\r\n' (not 'cookies=VALUE') because:
      // - cookies= is parsed as Set-Cookie syntax: 't_hash_t=A; ott=nf; hd=on'
      //   treats '; ott=nf' as a cookie attribute, so only 't_hash_t' is sent.
      //   The CDN needs the full cookie string including ott and hd.
      // - A single-header headers= entry with CRLF only at the END is safe from
      //   mpv's comma-list parser (embedded mid-value CRLF would split incorrectly).
      // - demuxer-lavf-o only supports ONE 'headers=' key (later overwrites earlier),
      //   so we pack only Cookie here; Referer is covered by http-header-fields for
      //   the top-level fetch and is less critical for CDN segment auth.
      if (lowerHeaders.containsKey('cookie')) {
        demuxerLavfOpts.add('headers=Cookie: ${lowerHeaders['cookie']!}\r\n');
      }

      if (kDebugMode) {
        _debugPrint(
          'Stream Type (isLivePattern): $isLivePattern, URL: ${stream.url}',
        );
      }
      if (isLivePattern) {
        // Live TV: small buffer to absorb network jitter, not the large VOD buffer
        await native.setProperty('demuxer-readahead-secs', '8');
        await native.setProperty('cache-secs', '8');
        await native.setProperty('cache-pause-initial', 'yes');
        await native.setProperty('cache-pause-wait', '2');

        // Network
        await native.setProperty('network-timeout', '30');
        // Reconnect
        await native.setProperty(
          'stream-lavf-o',
          'reconnect_on_network_error=1,reconnect_delay_max=5,reconnect_on_eof=1,reconnect_streamed=1',
        );

        // HLS/DASH segment retry — collected for combined application below.
        demuxerLavfOpts.add('seg_max_retry=5');

        // Playback
        await native.setProperty('framedrop', 'decoder');
        await native.setProperty('hr-seek-framedrop', 'yes');
        await native.setProperty('hwdec', 'auto-safe');

        // H.264 resilience: wait for clean keyframe after reconnect
        await native.setProperty('vd-lavc-skiploopfilter', 'nonkey');
        await native.setProperty('vd-lavc-skipframe', 'nonref');
      } else {
        final settings = ref.read(playerSettingsProvider).asData?.value;
        final readahead = settings?.readaheadSeconds ?? 180;
        await native.setProperty('demuxer-readahead-secs', '$readahead');
        await native.setProperty('cache-secs', '$readahead');
        await native.setProperty('cache-pause', 'yes');
        await native.setProperty('cache-pause-wait', '2');
        await native.setProperty('network-timeout', '30');

        // Tell FFmpeg's HTTP stream handler to treat the connection as
        // byte-seekable and automatically reconnect on network switches or
        // dropped sockets. This propagates seekability all the way to the
        // demuxer so mpv maintains its back-cache (demuxer-max-back-bytes)
        // and performs instant cache-based backward seeks. Without this,
        // streams routed through the local proxy are treated as "linear" —
        // mpv refuses backward seeks and has to re-read forward to reach
        // the target position.
        // force-seekable=yes is a belt-and-suspenders override at the player
        // level; seekable=1 fixes it at the stream/demuxer level.
        // icy=0 disables FFmpeg's SHOUTcast/ICY detection header
        // (Icy-MetaData: 1) which some CDNs interpret as an audio-only ICY
        // stream request, causing 29-second audio-without-video playback.
        await native.setProperty(
          'stream-lavf-o',
          'seekable=1,icy=0,reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=10',
        );
        await native.setProperty('force-seekable', 'yes');

        // Force mpv to select the highest-bandwidth HLS variant so it never
        // picks an audio-only rendition when the master playlist lists one first.
        // Do not switch this to auto: data-saver-style auto-select has been
        // observed to lock onto the audio group on some AnimeWitcher masters.
        await native.setProperty('hls-bitrate', 'max');

        // Allow segment URLs with any file extension (ts, mp4, m4s, no-ext…).
        // FFmpeg's HLS demuxer silently drops segments whose extension isn't on
        // its whitelist, causing audio-only playback when video segments use
        // non-standard extensions.
        demuxerLavfOpts.add('allowed_extensions=ALL');
        demuxerLavfOpts.add(
          'icy=0',
        ); // suppress Icy-MetaData:1 on segment fetches too

        // HLS manifests declare codec/language via EXT-X-MEDIA and EXT-X-MAP
        // tags, so FFmpeg doesn't need deep probing to detect streams. The
        // global 32MB/30s values cause ~27s delay when all audio renditions are
        // probed through the local proxy before video starts.
        final isHlsStream = isPlaybackNativeHlsStreamUrl(stream.url);
        if (isHlsStream) {
          // 5 MB covers a full 1080p fMP4 video segment for codec detection.
          // 2 s per rendition keeps startup fast even with many audio tracks
          // (e.g. 11 tracks × 2 s ≈ 22 s worst-case; fast CDNs finish sooner).
          await native.setProperty('demuxer-lavf-probesize', '5242880'); // 5 MB
          await native.setProperty('demuxer-lavf-analyzeduration', '2'); // 2 s
        } else {
          await native.setProperty(
            'demuxer-lavf-probesize',
            '33554432',
          ); // 32MB
          await native.setProperty('demuxer-lavf-analyzeduration', '30'); // 30s
        }
      }

      // Adaptive demuxer cache based on device profile.
      // DASH streams on desktop are capped lower to prevent OOM from aggressive
      // segment pre-fetch combined with high-bitrate representations.
      final profile = ref.read(deviceProfileProvider).asData?.value;
      final isDashStream = isPlaybackDashStreamUrl(stream.url);
      // Bound mpv memory aggressively enough for iOS/phones while preserving
      // a larger desktop cache. High-bitrate streams are still protected by
      // mpv's adaptive read-ahead; this only caps the maximum resident cache.
      String cacheSize = "192MiB"; // phones
      if (profile != null) {
        if (profile.isTv) {
          cacheSize = "128MiB";
        } else if (profile.isDesktopOS) {
          cacheSize = isDashStream ? "256MiB" : "512MiB";
        } else if (profile.isTablet) {
          cacheSize = "256MiB";
        }
      }

      await native.setProperty('demuxer-max-bytes', cacheSize);
      // Keep backward-seek cache useful without allowing it to rival the
      // forward cache in memory usage.
      final backCacheSize = profile?.isTv == true
          ? '64MiB'
          : profile?.isDesktopOS == true
          ? '128MiB'
          : profile?.isTablet == true
          ? '96MiB'
          : '64MiB';
      await native.setProperty('demuxer-max-back-bytes', backCacheSize);

      // 2. Resolve ClearKey Hex Keys
      String? keyHex = stream.drmKey;

      if (keyHex == null && stream.licenseUrl != null) {
        final extractedKeys = await _extractKeysFromLicenseUrl(
          stream.licenseUrl!,
          headers: stream.headers,
        );
        if (extractedKeys != null) {
          keyHex = extractedKeys['key'];
        }
      }

      if (keyHex != null) {
        _logRedactor.addSecrets([keyHex]);
        // FFmpeg's DASH demuxer natively expects cenc_decryption_key.
        // It's usually the 32-character hex KEY.
        if (kDebugMode) {
          _debugPrint(
            '[DRM] Injecting cenc_decryption_key via demuxer-lavf-o: $keyHex',
          );
        }

        if (!useVideoView) {
          // Collected into demuxerLavfOpts and applied below to prevent
          // overwriting live reconnect options (seg_max_retry) set earlier.
          demuxerLavfOpts.add('cenc_decryption_key=$keyHex');
        } else {
          // If using VideoView on Android, we'd pass DRM keys to the native side here.
        }
      }

      // 3. Apply all demuxer-lavf-o options in a single combined call.
      //    Multiple setProperty('demuxer-lavf-o', ...) calls overwrite each
      //    other; joining here ensures live and DRM settings coexist.
      if (demuxerLavfOpts.isNotEmpty) {
        await native.setProperty('demuxer-lavf-o', demuxerLavfOpts.join(','));
      }

      // Local playback must not wait on network-cookie filesystem work.
      if (!AppUtils.isLocalFile(stream.url)) {
        try {
          final tempDir = await getTemporaryDirectory();
          // Use p.join to produce a platform-correct path; on Windows the mixed
          // forward/back-slash path produced by string concatenation can confuse
          // libmpv's internal path parser.
          final cookieFile = File(p.join(tempDir.path, 'mpv_cookies.txt'));
          if (!await cookieFile.exists()) {
            await cookieFile.create();
          }
          await native.setProperty('cookies-file', cookieFile.path);

          // Set a writable cache dir so mpv can persist its seek-backward and
          // init-segment cache to disk. Without this, mpv logs "Failed to create
          // file cache" and must re-fetch EXT-X-MAP init segments every time they
          // are needed; if the CDN expires the init segment URL (404) before the
          // next re-fetch, audio/video stops (typically ~20 s into playback).
          await native.setProperty('cache-dir', tempDir.path);
        } catch (e) {
          if (kDebugMode)
            _debugPrint('Failed to set cache-dir/cookies-file: $e');
        }
      }

      // Re-assert: disable native MPV subtitle rendering on the video
      // surface. MPV resets sub-visibility when a new file is opened,
      // so we must set it again after every stream load.
      await native.setProperty('sub-visibility', 'no');
    }
  }

  void _cancelHlsMasterRequests() {
    // Detach first; an old request's cleanup cannot touch its replacement.
    final pending = _hlsMasterAborts;
    _hlsMasterAborts = null;
    if (pending == null) return;
    for (final abort in pending) {
      abort.complete();
    }
  }

  /// Fetches and rewrites an HLS master with its existing local proxy policy.
  /// Every audio rendition is retained so auth reaches each playlist.
  Future<String?> _buildSimplifiedMasterPlaylist(
    String masterUrl,
    Map<String, String> headers,
    ProxyOptions proxyOptions, {
    required int sourceSessionId,
  }) async {
    if (!_isCurrentSourceSession(sourceSessionId)) return null;
    final pending = _hlsMasterAborts ??= <Completer<void>>{};
    final abort = Completer<void>();
    pending.add(abort);
    try {
      final baseUri = Uri.parse(masterUrl);
      final client = http.Client();
      final http.Response response;
      try {
        final request = http.AbortableRequest(
          'GET',
          baseUri,
          abortTrigger: abort.future,
        )..headers.addAll(headers);
        response = await http.Response.fromStream(await client.send(request));
      } finally {
        client.close();
      }
      if (!_isCurrentSourceSession(sourceSessionId) ||
          response.statusCode < 200 ||
          response.statusCode >= 300) {
        return null;
      }

      final (:playlist, :audioTracks) = rewriteHlsMasterPlaylist(
        response.body,
        baseUri,
        (url) => LocalProxyService.instance.getChildProxyUrl(
          url,
          parentUrl: baseUri,
          headers: headers,
          options: proxyOptions,
        ),
      );
      if (kDebugMode) {
        _debugPrint(
          '[PLAYER] Simplified HLS master: kept $audioTracks audio tracks',
        );
      }
      return playlist;
    } catch (e) {
      if (kDebugMode && _isCurrentSourceSession(sourceSessionId)) {
        _debugPrint('[PLAYER] _buildSimplifiedMasterPlaylist error: $e');
      }
      return null;
    } finally {
      pending.remove(abort);
    }
  }

  /// Fetches a ClearKey license from [licenseUrl] and returns the FIRST
  /// kid and key found as a map: {'kid': '...', 'key': '...'} in hex format.
  /// If the response is not parseable, returns null.
  Future<Map<String, String>?> _extractKeysFromLicenseUrl(
    String licenseUrl, {
    Map<String, String>? headers,
  }) async {
    try {
      if (kDebugMode) {
        _debugPrint('[DRM] Fetching ClearKey license from $licenseUrl');
      }
      final response = await http.get(Uri.parse(licenseUrl), headers: headers);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (kDebugMode) {
          _debugPrint('[DRM] License server returned ${response.statusCode}');
        }
        return null;
      }

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final keys = body['keys'] as List<dynamic>?;
      if (keys == null || keys.isEmpty) {
        if (kDebugMode) _debugPrint('[DRM] No keys array in license response');
        return null;
      }

      // MPV's libdash only supports a single kid:key pair reliably via Laurl redirect.
      for (final entry in keys) {
        final kid = entry['kid'] as String?;
        final k = entry['k'] as String?;
        if (kid == null || k == null) continue;

        // Base64url → hex conversion.
        final kidHex = _base64UrlToHex(kid);
        final keyHex = _base64UrlToHex(k);
        if (kidHex != null && keyHex != null) {
          return {'kid': kidHex, 'key': keyHex};
        }
      }

      return null;
    } catch (e) {
      if (kDebugMode) _debugPrint('[DRM] Error fetching/parsing license: $e');
      return null;
    }
  }

  /// Converts a Base64url-encoded string to a lowercase hex string.
  String? _base64UrlToHex(String base64url) {
    try {
      // Add padding if needed.
      String padded = base64url;
      final rem = padded.length % 4;
      if (rem == 2) padded += '==';
      if (rem == 3) padded += '=';
      final bytes = base64Url.decode(padded);
      return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    } catch (e) {
      if (kDebugMode) {
        _debugPrint('[DRM] base64url decode failed for "$base64url": $e');
      }
      return null;
    }
  }

  bool _isLiveStream(String url) {
    if (url.isEmpty) return false;

    // Items explicitly marked as livestream in provider metadata
    if (_item.contentType == MultimediaContentType.livestream) return true;

    // HLS filenames themselves describe transport, not a live program.
    return _liveUrlClassifier.isLive(url);
  }

  Future<int?> _safeSeekTo(int position) async {
    final sourceSessionId = state.sourceSessionId;
    if (position <= 0 || !_isCurrentSourceSession(sourceSessionId)) return null;

    // ExoPlayer path: wait until the item reports a duration, then seek.
    if (state.useExoPlayer && _videoViewController != null) {
      final controller = _videoViewController!;
      try {
        var durationMs = controller.mediaInfo.value?.duration ?? 0;
        if (durationMs <= 0) {
          final completer = Completer<void>();
          void listener() {
            if ((controller.mediaInfo.value?.duration ?? 0) > 0 &&
                !completer.isCompleted) {
              completer.complete();
            }
          }

          controller.mediaInfo.addListener(listener);
          try {
            await completer.future.timeout(
              const Duration(seconds: 8),
              onTimeout: () {},
            );
          } finally {
            controller.mediaInfo.removeListener(listener);
          }
          durationMs = controller.mediaInfo.value?.duration ?? 0;
        }
        if (!_isCurrentSourceSession(sourceSessionId)) return null;
        final targetMs = durationMs > 0
            ? position.clamp(0, durationMs)
            : position;
        controller.seekTo(targetMs);
        return targetMs;
      } catch (e) {
        if (kDebugMode) _debugPrint("ExoPlayer seek failed: $e");
      }
      return null;
    }

    // media_kit path: wait for duration to be known before seeking.
    final player = _player;
    if (player == null) return null;
    try {
      var duration = player.state.duration;
      if (duration == Duration.zero) {
        duration = await waitForKnownPlaybackDuration(
          player.stream.duration,
          const Duration(seconds: 8),
        );
      }

      if (!_isCurrentSourceSession(sourceSessionId)) return null;
      final maxMs = duration.inMilliseconds;
      if (maxMs <= 0) return null;

      final targetMs = position.clamp(0, maxMs);
      await player.seek(Duration(milliseconds: targetMs));
      return targetMs;
    } on TimeoutException catch (e) {
      if (kDebugMode) {
        _debugPrint("Timeout waiting for duration: $e");
      }

      // Best-effort fallback: some streams can seek before duration is reported.
      try {
        if (!_isCurrentSourceSession(sourceSessionId)) return null;
        await player.seek(Duration(milliseconds: position));
        return position;
      } catch (seekError) {
        if (kDebugMode) {
          _debugPrint("Fallback seek failed: $seekError");
        }
      }
    } catch (e) {
      if (kDebugMode) {
        _debugPrint("Seek failed: $e");
      }
    }
    return null;
  }

  Future<void> _seekThenPlay(
    int positionMs, {
    bool requireRestore = false,
    bool preservePause = false,
  }) async {
    final sourceSessionId = state.sourceSessionId;
    if (positionMs <= 0 || !_isCurrentSourceSession(sourceSessionId)) return;
    await pause(forRecovery: true);
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    final seekedMs = await _safeSeekTo(positionMs);
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    if (requireRestore && seekedMs == null) {
      throw StateError('Playback recovery could not restore its position');
    }
    final targetMs = seekedMs ?? positionMs;
    final restored = await _waitUntilNearResumePosition(targetMs);
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    if (requireRestore && !restored) {
      throw StateError('Playback recovery position was not confirmed');
    }
    if (preservePause && _keepSourcePaused) return;
    if (requireRestore && _keepSourcePaused) {
      throw StateError('Playback recovery suspended by pause or background');
    }
    if (!_shouldPauseLocalStartup(state.currentStream?.url ?? _videoUrl)) {
      await play(forRecovery: true);
    }
    if (!_isCurrentSourceSession(sourceSessionId)) return;
    await _waitUntilNearResumePosition(targetMs);
  }

  Future<bool> _flushPendingResumeSeek() async {
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return false;
    final inFlight = _pendingResumeSeekFuture;
    if (inFlight != null) return inFlight;
    final pos = _pendingResumeSeekPosition;
    if (pos == null || !PlaybackResume.shouldHoldUntilSeeked(pos)) {
      return _recoveryPositionMs == null;
    }
    final completion = Completer<bool>();
    _pendingResumeSeekFuture = completion.future;
    _isApplyingPendingResumeSeek = true;
    var restored = false;
    try {
      await _seekThenPlay(pos, requireRestore: _recoveryPositionMs != null);
      if (_isCurrentSourceSession(sourceSessionId)) {
        _recoveryPositionMs = null;
        restored = true;
      }
    } catch (e) {
      if (kDebugMode) _debugPrint('Resume seek failed: $e');
    } finally {
      if (_isCurrentSourceSession(sourceSessionId)) {
        _pendingResumeSeekPosition = null;
        _isApplyingPendingResumeSeek = false;
        _pendingResumeSeekFuture = null;
      }
      completion.complete(restored);
    }
    if (_isCurrentSourceSession(sourceSessionId) && restored) {
      _maybeConfirmPlaybackStarted(_currentPosition.inMilliseconds);
    }
    return restored;
  }

  Future<bool> _waitUntilNearResumePosition(int targetMs) async {
    final sourceSessionId = state.sourceSessionId;
    if (!_isCurrentSourceSession(sourceSessionId)) return false;
    if (!state.useExoPlayer) {
      final player = _player;
      if (player == null) return false;
      return waitForPlaybackSeekToSettle(
        positions: player.stream.position,
        readPosition: () => player.state.position,
        isCurrent: () => _isCurrentSourceSession(sourceSessionId) &&
            identical(_player, player),
        targetMs: targetMs,
      );
    }

    bool near() => PlaybackResume.confirmsResumePosition(
      currentMs: _currentPosition.inMilliseconds,
      targetMs: targetMs,
    );
    if (near()) return true;

    final deadline = DateTime.now().add(PlaybackResume.seekSettleTimeout);
    while (_isCurrentSourceSession(sourceSessionId) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!_isCurrentSourceSession(sourceSessionId)) return false;
      if (near()) return true;
    }
    return false;
  }

  Future<int> _resolveResumePosition({required bool isLive}) async {
    if (isLive || _isStandaloneLocalVideo) return 0;
    // Account sync already restores local history. Importing cloud progress
    // here delays playback and can overwrite progress saved after opening.
    final history = ref.read(historyRepositoryProvider);
    final episode = _resolveCurrentEpisode();
    if (isSeries) {
      return historyPositionForItem(
        history,
        _item,
        episodeUrl: _currentProgressUrl,
        season: episode?.season,
        episode: episode?.episode,
      );
    }
    return historyPositionForItem(history, _item);
  }

  /// [persist] = true marks this as a user-driven speed change that should
  /// be remembered for the next playback session. Transient sites — the
  /// space-hold 2× boost and its revert — pass false so a momentary
  /// long-press doesn't permanently change the user's default speed.
  Future<void> setPlaybackSpeed(double rate, {bool persist = false}) {
    if (_isDisposed ||
        !_isInitialized ||
        !rate.isFinite ||
        !state.supportsPlaybackSpeed) {
      return Future<void>.value();
    }
    return _requestRate(rate, persist: persist);
  }

  // A live feed must not inherit a VOD boost. A temporary renderer limit
  // must likewise not become the saved default when returning to MediaKit.
  void _syncPlaybackRate({required bool rendererChanged}) {
    final live = state.isLive;
    if (!rendererChanged && _rateSourceWasLive == live) return;
    _rateSourceWasLive = live;
    _rateBatch = null;
    if (live) {
      if (state.useExoPlayer) {
        _publishPlaybackSpeed(1);
      } else if (state.playbackSpeed != 1) {
        unawaited(_requestRate(1));
      }
      return;
    }
    final desired = _preferredVodSpeed ?? 1.0;
    if (rendererChanged || desired != 1 || state.playbackSpeed != 1) {
      unawaited(_requestRate(desired));
    }
  }

  Future<void> _requestRate(double rate, {bool persist = false}) {
    final applied = rate.clamp(
      state.minSupportedPlaybackSpeed,
      state.maxPlaybackSpeed,
    );
    final current = _rateBatch;
    if (current != null && current.matches(state)) {
      current.request(applied, persist);
      return current.settled.future;
    }
    final batch = _rateBatch = _PlaybackRateBatch(state);
    batch.request(applied, persist);
    unawaited(_drainPlaybackRates(batch));
    return batch.settled.future;
  }

  Future<void> _drainPlaybackRates(_PlaybackRateBatch batch) async {
    double? accepted;
    double? preference;
    bool ownsSource() =>
        identical(_rateBatch, batch) &&
        _isCurrentSourceSession(batch.sourceSession) &&
        batch.matches(state);
    try {
      while (ownsSource()) {
        final requested = batch.choice ?? batch.temporary;
        if (requested == null) break;
        final persist = batch.choice != null;
        if (persist) {
          batch.choice = null;
        } else {
          batch.temporary = null;
        }
        if (accepted != requested) {
          try {
            if (state.useExoPlayer) {
              if (_videoViewController?.setSpeed(requested) != true) continue;
            } else if (_player != null) {
              await _player!.setRate(requested);
            } else {
              continue;
            }
          } catch (_) {
            // Unawaited shortcuts can outlive a decoder. Keep the last
            // successful value and allow a queued choice or retry to run.
            continue;
          }
          accepted = requested;
        }
        if (persist) preference = requested;
      }
      if (accepted == null) return;
      if (!ownsSource()) {
        // A same-player VOD acknowledgement may arrive after a live handoff.
        if (!batch.native &&
            !batch.live &&
            accepted != 1 &&
            _isCurrentSourceSession(batch.sourceSession) &&
            state.isLive &&
            !state.useExoPlayer &&
            _rateBatch == null) {
          unawaited(_requestRate(1));
        }
        return;
      }
      _rateBatch = null;
      if (preference != null) {
        _preferredVodSpeed = preference;
        unawaited(_saveSpeedPreference(preference));
      }
      _publishPlaybackSpeed(accepted);
    } finally {
      if (identical(_rateBatch, batch)) _rateBatch = null;
      batch.settled.complete();
    }
  }

  // Serialize only settings writes, never playback. A slow storage backend
  // must not restore an older preference after the user's latest choice.
  Future<void> _saveSpeedPreference(double speed) async {
    _pendingSpeedPreference = speed;
    if (_savingSpeedPreference) return;
    _savingSpeedPreference = true;
    try {
      while (ref.mounted && _pendingSpeedPreference != null) {
        final next = _pendingSpeedPreference!;
        _pendingSpeedPreference = null;
        try {
          await ref
              .read(playerSettingsProvider.notifier)
              .setDefaultPlaybackSpeed(next);
        } catch (_) {
          // Storage can close independently of a successful engine write.
          // Keep the applied speed and accept the next user selection.
        }
      }
    } finally {
      _savingSpeedPreference = false;
    }
  }

  Future<void> setSubtitleDelay(double seconds) async {
    if (!state.supportsSubtitleDelay) return;

    final native = _player?.platform;
    if (native is NativePlayer) {
      await native.setProperty('sub-delay', seconds.toString());
      state = state.copyWith(subtitleDelay: seconds);
    }
  }

  Future<void> applySubtitleSettings() async {
    if (_isDisposed || !state.supportsSubtitleStyling) return;

    final native = _player?.platform;
    if (native is NativePlayer) {
      final settings =
          ref.read(playerSettingsProvider).asData?.value ??
          const PlayerSettings();

      // MPV sub properties
      await native.setProperty(
        'sub-font-size',
        settings.subtitleSize.toString(),
      );
      await native.setProperty(
        'sub-pos',
        settings.subtitlePosition.round().toString(),
      );

      // Colors are in MPV hex format (e.g. #RRGGBB or #AARRGGBB)
      String colorToMpvHex(int color, [double opacity = 1.0]) {
        final alpha = (opacity * 255).toInt().toRadixString(16).padLeft(2, '0');
        final rgb = color.toRadixString(16).padLeft(8, '0').substring(2);
        return '#$alpha$rgb';
      }

      await native.setProperty(
        'sub-color',
        colorToMpvHex(settings.subtitleColor),
      );
      if (settings.subtitleBackgroundColor != 0x00000000) {
        await native.setProperty(
          'sub-back-color',
          colorToMpvHex(
            settings.subtitleBackgroundColor,
            settings.subtitleBackgroundOpacity,
          ),
        );
      } else {
        await native.setProperty('sub-back-color', '#00000000');
      }

      // Re-assert: keep native MPV subtitle rendering disabled.
      // Setting sub-* properties above may implicitly re-enable it.
      await native.setProperty('sub-visibility', 'no');
    }
  }

  Future<void> _setEngineVolumeLevel(double value) async {
    // Reset either attenuated engine so switching sources cannot restore app
    // gain. Unity is already the default: an OS slider drag need not call
    // into the media engines again for an unchanged gain.
    final videoView = _videoViewController;
    if (videoView != null && videoView.volume.value != value) {
      videoView.setVolume(value);
    }
    final player = _player;
    if (player != null) {
      final mediaKitGain = value * 100;
      if (player.state.volume != mediaKitGain) {
        await player.setVolume(mediaKitGain);
      }
    }
  }

  Future<double> getVolumeLevel() async {
    final value = await _platformService.getVolumeLevel();
    if (value > 0) _lastNonZeroVolumeLevel = value;
    return value;
  }

  Future<double> setVolumeLevel(double value) async {
    final target = await _platformService.setVolumeLevel(
      value,
      setEngineVolume: _setEngineVolumeLevel,
    );
    if (target > 0) _lastNonZeroVolumeLevel = target;
    return target;
  }

  Future<double> changeVolume(double step) async {
    final value = await _platformService.changeVolume(
      step,
      setEngineVolume: _setEngineVolumeLevel,
    );
    if (value > 0) _lastNonZeroVolumeLevel = value;
    return value;
  }

  Future<double> toggleMute() async {
    final current = await getVolumeLevel();
    if (current > 0) {
      return setVolumeLevel(0.0);
    }

    return setVolumeLevel(_lastNonZeroVolumeLevel);
  }
}

final playerControllerProvider =
    NotifierProvider.autoDispose<PlayerController, PlayerState>(
      PlayerController.new,
    );
