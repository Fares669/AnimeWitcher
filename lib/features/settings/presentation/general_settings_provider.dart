import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/stream_source_preferences.dart';
import '../../../core/navigation/taskbar_destination.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/services/download_concurrency.dart';
import '../../../core/services/download_parallel.dart';
import '../../../core/services/download_v2/download_session_summary_v2.dart';
import '../../../core/services/download_v2/download_v2_provider.dart';
import '../../../core/storage/settings_repository.dart';

part 'general_settings_provider.g.dart';

class GeneralSettings {
  final String defaultHomeScreen;
  final bool alwaysOnTop;
  final bool cinematicAnimeDetails;
  final List<String> taskbarOrder;
  final Set<String> hiddenTaskbarItems;
  final int downloadConcurrency;
  final int downloadParallelParts;
  final DownloadNotificationPrefs downloadNotifications;
  final bool iosContinuedProcessingEnabled;
  final bool iosBackgroundLocationEnabled;
  final bool autoSelectStreamSource;
  final List<String> streamServerPriority;
  final List<String> streamQualityPriority;

  const GeneralSettings({
    this.defaultHomeScreen = '/home',
    this.alwaysOnTop = false,
    this.cinematicAnimeDetails = false,
    this.taskbarOrder = defaultTaskbarOrderIds,
    this.hiddenTaskbarItems = const <String>{'manga'},
    this.downloadConcurrency = kDownloadConcurrencyDefault,
    this.downloadParallelParts = kDownloadPartsDefault,
    this.downloadNotifications = const DownloadNotificationPrefs(),
    this.iosContinuedProcessingEnabled = true,
    this.iosBackgroundLocationEnabled = false,
    this.autoSelectStreamSource = false,
    this.streamServerPriority = defaultStreamServerPriority,
    this.streamQualityPriority = defaultStreamQualityPriority,
  });

  GeneralSettings copyWith({
    String? defaultHomeScreen,
    bool? alwaysOnTop,
    bool? cinematicAnimeDetails,
    List<String>? taskbarOrder,
    Set<String>? hiddenTaskbarItems,
    int? downloadConcurrency,
    int? downloadParallelParts,
    DownloadNotificationPrefs? downloadNotifications,
    bool? iosContinuedProcessingEnabled,
    bool? iosBackgroundLocationEnabled,
    bool? autoSelectStreamSource,
    List<String>? streamServerPriority,
    List<String>? streamQualityPriority,
  }) {
    return GeneralSettings(
      defaultHomeScreen: defaultHomeScreen ?? this.defaultHomeScreen,
      alwaysOnTop: alwaysOnTop ?? this.alwaysOnTop,
      cinematicAnimeDetails:
          cinematicAnimeDetails ?? this.cinematicAnimeDetails,
      taskbarOrder: taskbarOrder ?? this.taskbarOrder,
      hiddenTaskbarItems: hiddenTaskbarItems ?? this.hiddenTaskbarItems,
      downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
      downloadParallelParts:
          downloadParallelParts ?? this.downloadParallelParts,
      downloadNotifications:
          downloadNotifications ?? this.downloadNotifications,
      iosContinuedProcessingEnabled:
          iosContinuedProcessingEnabled ?? this.iosContinuedProcessingEnabled,
      iosBackgroundLocationEnabled:
          iosBackgroundLocationEnabled ?? this.iosBackgroundLocationEnabled,
      autoSelectStreamSource:
          autoSelectStreamSource ?? this.autoSelectStreamSource,
      streamServerPriority: streamServerPriority ?? this.streamServerPriority,
      streamQualityPriority:
          streamQualityPriority ?? this.streamQualityPriority,
    );
  }
}

@Riverpod(keepAlive: true)
class GeneralSettingsNotifier extends _$GeneralSettingsNotifier {
  static const _cinematicDetailsKey = 'cinematic_anime_details';

  @override
  GeneralSettings build() {
    final repository = ref.watch(settingsRepositoryProvider);
    final order = normalizeTaskbarOrder(repository.getTaskbarOrder())
        .map((destination) => destination.id)
        .toList(growable: false);
    final hidden = normalizeHiddenTaskbarItems(
      repository.getHiddenTaskbarItems(),
    );

    final storedServers = repository.getPlayerSetting<dynamic>(
      'stream_source_server_priority',
    );
    final storedQualities = repository.getPlayerSetting<dynamic>(
      'stream_source_quality_priority',
    );

    return GeneralSettings(
      defaultHomeScreen: resolveInitialTaskbarRoute(
        repository.getDefaultHomeScreen(),
        order,
        hidden,
      ),
      alwaysOnTop: repository.isAlwaysOnTop(),
      cinematicAnimeDetails:
          repository.getPlayerSetting<bool>(_cinematicDetailsKey) == true,
      taskbarOrder: order,
      hiddenTaskbarItems: hidden,
      downloadConcurrency: repository.getDownloadConcurrency(),
      downloadParallelParts: repository.getDownloadParallelParts(),
      downloadNotifications: repository.getDownloadNotificationPrefs(),
      iosContinuedProcessingEnabled:
          repository.getIosContinuedProcessingEnabled(),
      iosBackgroundLocationEnabled:
          repository.getIosBackgroundLocationEnabled(),
      autoSelectStreamSource:
          repository.getPlayerSetting<bool>(
            'stream_source_auto_select',
            defaultValue: false,
          ) ??
          false,
      streamServerPriority: normalizeStreamPriority(
        storedServers is Iterable ? storedServers : null,
        defaultStreamServerPriority,
      ),
      streamQualityPriority: normalizeStreamPriority(
        storedQualities is Iterable ? storedQualities : null,
        defaultStreamQualityPriority,
      ),
    );
  }

  Future<void> setDefaultHomeScreen(String path) {
    return _queueTaskbarSave((repository, ownsSettings) async {
      final resolved = resolveInitialTaskbarRoute(
        path,
        state.taskbarOrder,
        state.hiddenTaskbarItems,
      );
      await repository.setDefaultHomeScreen(resolved);
      if (ownsSettings()) state = state.copyWith(defaultHomeScreen: resolved);
    });
  }

  Future<void> setTaskbarPreferences(List<String> order, Set<String> hidden) {
    final normalizedOrder = normalizeTaskbarOrder(order)
        .map((destination) => destination.id)
        .toList(growable: false);
    final normalizedHidden = normalizeHiddenTaskbarItems(hidden);
    return _queueTaskbarSave((repository, ownsSettings) async {
      final resolvedDefault = resolveInitialTaskbarRoute(
        state.defaultHomeScreen,
        normalizedOrder,
        normalizedHidden,
      );
      await repository.saveTaskbarPreferences(
        order: normalizedOrder,
        hidden: normalizedHidden,
        startRoute: resolvedDefault != state.defaultHomeScreen
            ? resolvedDefault
            : null,
      );
      if (!ownsSettings()) return;
      state = state.copyWith(
        taskbarOrder: normalizedOrder,
        hiddenTaskbarItems: normalizedHidden,
        defaultHomeScreen: resolvedDefault,
      );
    });
  }

  // The Manga switch is inline: the launch picker can submit a new choice
  // while a previous visibility edit is still saving (and vice versa).
  Future<void>? _pendingTaskbarSave;
  SettingsRepository? _pendingRepository;

  Future<void> _queueTaskbarSave(
    Future<void> Function(SettingsRepository, bool Function()) edit,
  ) async {
    final repository = ref.read(settingsRepositoryProvider);
    final previous = identical(repository, _pendingRepository)
        ? _pendingTaskbarSave
        : null;
    bool ownsSettings() =>
        ref.mounted &&
        identical(repository, ref.read(settingsRepositoryProvider));

    Future<void> save() async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // Its own caller handles that error. This edit can still proceed.
        }
      }
      if (ownsSettings()) await edit(repository, ownsSettings);
    }

    _pendingRepository = repository;
    final pending = _pendingTaskbarSave = save();
    try {
      await pending;
    } finally {
      if (identical(_pendingTaskbarSave, pending)) {
        _pendingTaskbarSave = null;
        _pendingRepository = null;
      }
    }
  }

  /// Whether manga has a tab of its own in the navigation.
  bool get mangaHasOwnTab =>
      !state.hiddenTaskbarItems.contains(TaskbarDestination.manga.id);

  /// Gives manga its own tab, after search, or takes it away again. Saving
  /// the order with manga in it is what keeps the tab once shown.
  Future<void> setMangaTab(bool show) {
    final order = List<String>.of(state.taskbarOrder);
    // The loaded order always has manga, appended at the end when it was
    // never saved; only a saved place for it is the viewer's own.
    final placed = ref
        .read(settingsRepositoryProvider)
        .getTaskbarOrder()
        .contains(TaskbarDestination.manga.id);
    if (!placed) {
      order.remove(TaskbarDestination.manga.id);
      final searchAt = order.indexOf(TaskbarDestination.search.id);
      order.insert(
        searchAt < 0 ? order.length : searchAt + 1,
        TaskbarDestination.manga.id,
      );
    }
    final hidden = Set<String>.of(state.hiddenTaskbarItems);
    if (show) {
      hidden.remove(TaskbarDestination.manga.id);
    } else {
      hidden.add(TaskbarDestination.manga.id);
    }
    return setTaskbarPreferences(order, hidden);
  }

  Future<void> setAutoSelectStreamSource(bool enabled) async {
    await ref
        .read(settingsRepositoryProvider)
        .setPlayerSetting('stream_source_auto_select', enabled);
    state = state.copyWith(autoSelectStreamSource: enabled);
  }

  Future<void> setStreamServerPriority(List<String> order) async {
    final normalized = normalizeStreamPriority(
      order,
      defaultStreamServerPriority,
    );
    await ref
        .read(settingsRepositoryProvider)
        .setPlayerSetting('stream_source_server_priority', normalized);
    state = state.copyWith(streamServerPriority: normalized);
  }

  Future<void> setStreamQualityPriority(List<String> order) async {
    final normalized = normalizeStreamPriority(
      order,
      defaultStreamQualityPriority,
    );
    await ref
        .read(settingsRepositoryProvider)
        .setPlayerSetting('stream_source_quality_priority', normalized);
    state = state.copyWith(streamQualityPriority: normalized);
  }

  Future<void> setAlwaysOnTop(bool enabled) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setAlwaysOnTop(enabled);
    state = state.copyWith(alwaysOnTop: enabled);
  }

  Future<void> _cinematicDetailsWrites = Future<void>.value();

  Future<void> setCinematicAnimeDetails(bool enabled) {
    final repository = ref.read(settingsRepositoryProvider);
    bool ownsSettings() =>
        ref.mounted &&
        identical(repository, ref.read(settingsRepositoryProvider));

    final write = _cinematicDetailsWrites.then((_) async {
      if (!ownsSettings() || state.cinematicAnimeDetails == enabled) return;
      await repository.setPlayerSetting(_cinematicDetailsKey, enabled);
      if (ownsSettings()) {
        state = state.copyWith(cinematicAnimeDetails: enabled);
      }
    });
    // A failed save belongs to its caller, not future edits.
    _cinematicDetailsWrites = write.catchError((Object _) {});
    return write;
  }

  /// Persists the logical episode cap without constructing the legacy
  /// downloader. Download Manager V2 owns applying this preference to V2
  /// admission; the package remains the transport authority for admitted work.
  Future<void> setDownloadConcurrency(int value) async {
    final normalized = clampDownloadConcurrency(value);
    await ref
        .read(settingsRepositoryProvider)
        .setDownloadConcurrency(normalized);
    state = state.copyWith(downloadConcurrency: normalized);
  }

  Future<void> setDownloadParallelParts(int value) async {
    final normalized = normalizeDownloadPartPreference(value);
    await ref
        .read(settingsRepositoryProvider)
        .setDownloadParallelParts(normalized);
    state = state.copyWith(downloadParallelParts: normalized);
  }

  Future<void> setDownloadNotificationPrefs(
    DownloadNotificationPrefs prefs,
  ) async {
    await ref
        .read(settingsRepositoryProvider)
        .setDownloadNotificationPrefs(prefs);
    if (PlatformCapabilities.current.supportsBackgroundDownloads) {
      await applyDownloadNotificationPrefs(prefs);
    }
    state = state.copyWith(downloadNotifications: prefs);
  }

  Future<void> setIosContinuedProcessingEnabled(bool enabled) async {
    await ref
        .read(settingsRepositoryProvider)
        .setIosContinuedProcessingEnabled(enabled);
    if (PlatformCapabilities.current.supportsBackgroundDownloads) {
      await ref.read(gopeedContinuedProcessingProvider).setEnabled(enabled);
    }
    state = state.copyWith(iosContinuedProcessingEnabled: enabled);
  }

  Future<bool> setIosBackgroundLocationEnabled(bool enabled) async {
    final locationKeepAlive = ref.read(gopeedLocationKeepAliveProvider);
    final repo = ref.read(settingsRepositoryProvider);
    if (!enabled) {
      await repo.setIosBackgroundLocationEnabled(false);
      await locationKeepAlive.stop();
      state = state.copyWith(iosBackgroundLocationEnabled: false);
      return true;
    }

    final authorized = await locationKeepAlive.requestPermission();
    if (!authorized) {
      await repo.setIosBackgroundLocationEnabled(false);
      await locationKeepAlive.stop();
      state = state.copyWith(iosBackgroundLocationEnabled: false);
      return false;
    }

    await repo.setIosBackgroundLocationEnabled(true);
    state = state.copyWith(iosBackgroundLocationEnabled: true);
    if (downloadSessionSummaryNotifier.value.isActive) {
      await locationKeepAlive.start();
    }
    return true;
  }
}

/// Whether manga has a tab of its own, for screens that move manga there.
/// Settings that cannot load (a screen shown on its own, in a test) mean no
/// tab, which is also the default.
final mangaHasOwnTabProvider = Provider<bool>((ref) {
  try {
    return !ref
        .watch(
          generalSettingsProvider.select((state) => state.hiddenTaskbarItems),
        )
        .contains(TaskbarDestination.manga.id);
  } catch (_) {
    return false;
  }
});
