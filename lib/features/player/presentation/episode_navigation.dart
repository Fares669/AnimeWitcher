import '../../../core/domain/entity/multimedia_item.dart';

/// Episode equality includes the URL, season and number. Playback additionally
/// distinguishes audio editions. Titles and enrichment can change mid-session.
bool samePlaybackEpisode(Episode? left, Episode? right) =>
    left == right && left?.dubStatus == right?.dubStatus;

/// A cloud bookmark can have a tracking URL but no season or edition.
/// Match only on that URL, prefer a real season-zero row when present, and
/// never guess between different seasons sharing a provider link.
Episode? resolvePlaybackHint(Iterable<Episode> catalogue, Episode hint) {
  final url = hint.url.trim();
  if (!hint.isResumeHint || url.isEmpty) return null;
  Episode? exact;
  Episode? candidate;
  var ambiguous = false;
  for (final row in catalogue) {
    if (row.isResumeHint ||
        row.url.trim() != url ||
        (hint.season > 0 && row.season != hint.season) ||
        (hint.episode > 0 && row.episode != hint.episode) ||
        (hint.dubStatus != DubStatus.none && row.dubStatus != hint.dubStatus)) {
      continue;
    }
    if (samePlaybackEpisode(row, hint)) return row;
    if (row == hint) exact ??= row;
    // Episode equality ignores editions. When history has no dub, keep the
    // first edition in provider order, but never choose a different season.
    if (candidate == null) {
      candidate = row;
    } else if (candidate != row) {
      ambiguous = true;
    }
  }
  return exact ?? (ambiguous ? null : candidate);
}

/// Returns the episode directly before or after the active episode.
///
/// The sequence preserves the provider order and, when the active episode has
/// a subtitle/dub variant, stays within that same variant. This matches the
/// existing next-episode behavior while making both list boundaries explicit.
Episode? adjacentEpisode({
  required List<Episode>? episodes,
  required Episode? currentEpisode,
  required String currentEpisodeUrl,
  required int offset,
}) {
  final url = currentEpisode?.url ?? currentEpisodeUrl;
  if (url.isEmpty) return null;
  return episodeAtOffsetInVariant(
    episodes,
    currentUrl: url,
    currentEpisode: currentEpisode,
    variant: currentEpisode?.dubStatus ?? DubStatus.none,
    offset: offset,
  );
}

/// The next episode that carries story, skipping any the provider marked
/// filler.
///
/// Returns null when everything after the current episode is filler — there
/// is nothing to jump to, so the caller should fall back to the plain next
/// episode rather than refusing to continue.
Episode? nextStoryEpisode({
  required List<Episode>? episodes,
  required Episode? currentEpisode,
  required String currentEpisodeUrl,
}) {
  final url = currentEpisode?.url ?? currentEpisodeUrl;
  if (url.isEmpty) return null;
  return episodeAtOffsetInVariant(
    episodes,
    currentUrl: url,
    currentEpisode: currentEpisode,
    variant: currentEpisode?.dubStatus ?? DubStatus.none,
    skipFiller: true,
  );
}

/// Finds a neighbor without allocating a filtered episode list. Legacy
/// URL-only playback falls back to the first match in the active variant.
Episode? episodeAtOffsetInVariant(
  List<Episode>? episodes, {
  required String currentUrl,
  required DubStatus variant,
  Episode? currentEpisode,
  int offset = 1,
  bool skipFiller = false,
}) {
  if (episodes == null || currentUrl.isEmpty || offset == 0) return null;
  bool inVariant(Episode row) =>
      variant == DubStatus.none || row.dubStatus == variant;
  final current = episodes.indexWhere(
    (row) =>
        row.url == currentUrl &&
        inVariant(row) &&
        (currentEpisode == null || samePlaybackEpisode(currentEpisode, row)),
  );
  if (current < 0) return null;

  final step = offset > 0 ? 1 : -1;
  for (var i = current + step; i >= 0 && i < episodes.length; i += step) {
    final row = episodes[i];
    if (!inVariant(row) || (skipFiller && row.isFiller)) continue;
    offset -= step;
    if (offset == 0) return row;
  }
  return null;
}

/// Projects the player chrome's neighbors from one fresh catalogue scan.
///
/// Playback actions still resolve their target when invoked. Here the previous
/// row can be tracked while finding the first matching anchor, and the next
/// story row is only needed when the visible prompt has a filler to skip.
({Episode? previous, Episode? next, Episode? story}) episodeChromeNavigation({
  required List<Episode>? episodes,
  required Episode? currentEpisode,
  required String currentEpisodeUrl,
  required bool includeFillerStory,
}) {
  const empty = (previous: null, next: null, story: null);
  final url = currentEpisode?.url ?? currentEpisodeUrl;
  if (episodes == null || url.isEmpty) return empty;

  final variant = currentEpisode?.dubStatus ?? DubStatus.none;
  bool inVariant(Episode episode) =>
      variant == DubStatus.none || episode.dubStatus == variant;

  Episode? previous;
  var index = 0;
  for (; index < episodes.length; index++) {
    final row = episodes[index];
    if (!inVariant(row)) continue;
    if (row.url == url &&
        (currentEpisode == null || samePlaybackEpisode(currentEpisode, row))) {
      break;
    }
    previous = row;
  }
  if (index == episodes.length) return empty;

  Episode? next;
  Episode? story;
  for (index++; index < episodes.length; index++) {
    final row = episodes[index];
    if (!inVariant(row)) continue;
    if (next == null) {
      next = row;
      if (!includeFillerStory || !row.isFiller) break;
    } else if (!row.isFiller) {
      story = row;
      break;
    }
  }
  return (previous: previous, next: next, story: story);
}

/// Chooses the Continue Watching entry after an episode completes.
/// Match the full episode identity, not only its URL: some providers reuse a
/// URL for different season/episode numbers in the same catalogue.
Episode? nextEpisodeAfterCompleted(List<Episode>? episodes, Episode completed) {
  if (episodes == null) return null;
  final variant = completed.dubStatus;
  var foundAnchor = false;
  for (final episode in episodes) {
    if (variant != DubStatus.none && episode.dubStatus != variant) continue;
    if (foundAnchor) return episode;
    foundAnchor = episode == completed;
  }
  return null;
}

/// Retain the completed-episode neighbor while pause and Back save the same
/// route. The provider replaces catalogue snapshots when their order changes.
class CompletedEpisodeLookup {
  List<Episode>? _catalogue;
  Episode? _completed;
  Episode? _next;

  Episode? next(List<Episode>? catalogue, Episode completed) {
    if (!identical(catalogue, _catalogue) ||
        !identical(completed, _completed)) {
      _catalogue = catalogue;
      _completed = completed;
      _next = nextEpisodeAfterCompleted(catalogue, completed);
    }
    return _next;
  }

  void clear() {
    _catalogue = null;
    _completed = null;
    _next = null;
  }
}
