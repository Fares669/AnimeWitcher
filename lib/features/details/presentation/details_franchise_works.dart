import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/services/anilist_franchise_service.dart';
import '../../../core/utils/franchise_works.dart';

/// Resolve the old AniList fallback into navigable titles in this catalogue.
/// A synthetic AniList URL never becomes a Details destination.
Future<List<MultimediaItem>> resolveAniListFranchiseWorks({
  required AnimeWitcherNativeProvider catalog,
  required MultimediaItem current,
  required AniListFranchiseService aniList,
  required bool Function() isCurrent,
}) async {
  final malId = current.artworkLookupMalId;
  if (malId == null) return const [];
  final graph = await aniList.fetchConfirmedFranchise(
    malId,
    isCurrent: isCurrent,
  );
  if (!isCurrent() || graph.length < 2) return const [];
  final matches = await catalog.resolveCatalogAnimeByMalIds(
    graph.keys.where((id) => id != malId),
  );
  if (!isCurrent() || matches.isEmpty) return const [];
  final currentId = franchiseWorkId(
    current,
    fallbackProvider: catalog.packageName,
  );
  MultimediaItem withKnownDate(MultimediaItem item, int id) {
    final date = graph[id]?.syncData?[franchiseStartDateKey];
    if (date == null ||
        franchiseAirDate(item.syncData?['awStartDate']) != null) {
      return item;
    }
    return item.copyWith(
      syncData: {...?item.syncData, franchiseStartDateKey: date},
    );
  }

  final others = [
    for (final match in matches.entries)
      if (graph.containsKey(match.key) &&
          match.value.artworkLookupMalId == match.key &&
          franchiseProviderId(match.value.provider) == catalog.packageName &&
          franchiseWorkId(match.value) != currentId)
        withKnownDate(match.value, match.key),
  ];
  return others.isEmpty
      ? const []
      : orderFranchiseWorks([
          withKnownDate(current, malId),
          ...others,
        ], fallbackProvider: catalog.packageName);
}
