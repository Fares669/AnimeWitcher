import 'package:flutter/material.dart';

import '../../core/domain/entity/multimedia_item.dart';
import '../../core/storage/history_repository.dart';
import '../../l10n/generated/app_localizations.dart';

typedef EpisodeWatchPresentation = ({
  bool isWatched,
  double progress,
  String? statusBadge,
});

enum EpisodeWatchBadge { watched, watching, lastWatched }

/// The rendered watch data without its language-dependent label. Comparing
/// this value lets a row ignore history refreshes that do not change it.
typedef EpisodeWatchSnapshot = ({
  bool isWatched,
  double progress,
  EpisodeWatchBadge? badge,
});

extension LocalizedEpisodeWatchSnapshot on EpisodeWatchSnapshot {
  EpisodeWatchPresentation localized(AppLocalizations l10n) {
    final label = switch (badge) {
      EpisodeWatchBadge.watched => l10n.watched,
      EpisodeWatchBadge.watching => l10n.watching,
      EpisodeWatchBadge.lastWatched => l10n.lastWatched,
      null => null,
    };
    return (
      isWatched: isWatched,
      progress: progress,
      statusBadge: label?.toUpperCase(),
    );
  }
}

const noEpisodeWatch = (isWatched: false, progress: 0.0, statusBadge: null);

/// Paints a positive watch-progress value at the foot of the artwork.
Positioned buildEpisodeWatchProgressOverlay(
  BuildContext context,
  double progress,
) => Positioned(
  left: 0,
  right: 0,
  bottom: 0,
  child: LinearProgressIndicator(
    value: progress,
    minHeight: 3,
    backgroundColor: Colors.black26,
    valueColor: AlwaysStoppedAnimation<Color>(
      Theme.of(context).colorScheme.primary,
    ),
  ),
);

/// Paints a resolved watch badge at the physical top-left of the artwork.
Positioned buildEpisodeWatchBadgeOverlay(
  BuildContext context,
  String statusBadge,
) => Positioned(
  top: 8,
  left: 8,
  child: Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.9),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      statusBadge,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 9,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.5,
      ),
    ),
  ),
);

extension EpisodeWatchProjection on Episode {
  ({double progress, int duration}) historyProgress(
    HistoryRepository repository,
    MultimediaItem item,
  ) {
    final position = repository.getEpisodePosition(
      url,
      mainUrl: item.url,
      season: season,
      episode: episode,
    );
    final duration = repository.getEpisodeDuration(
      url,
      mainUrl: item.url,
      season: season,
      episode: episode,
    );
    return (
      progress: duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0.0,
      duration: duration,
    );
  }

  /// Projects an already-resolved authority into the shared badge and meter.
  EpisodeWatchPresentation watchPresentation(
    AppLocalizations l10n,
    HistoryItem? historyItem,
    double progress, {
    required bool isWatched,
    required bool? explicitWatchState,
  }) => watchSnapshot(
    historyItem,
    progress,
    isWatched: isWatched,
    explicitWatchState: explicitWatchState,
  ).localized(l10n);

  EpisodeWatchSnapshot watchSnapshot(
    HistoryItem? historyItem,
    double progress, {
    required bool isWatched,
    required bool? explicitWatchState,
  }) {
    EpisodeWatchBadge? badge;
    if (isWatched) {
      badge = EpisodeWatchBadge.watched;
    } else if (progress > 0.02) {
      badge = EpisodeWatchBadge.watching;
    } else if (historyItem != null &&
        explicitWatchState != false &&
        season == (historyItem.season ?? 1) &&
        episode == (historyItem.episode ?? 1)) {
      badge = EpisodeWatchBadge.lastWatched;
    }
    return (
      isWatched: isWatched,
      progress: isWatched ? 1.0 : progress,
      badge: badge,
    );
  }
}
