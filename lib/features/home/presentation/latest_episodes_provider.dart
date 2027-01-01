import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/storage/storage_service.dart';
import 'home_rail_cache.dart';

final latestEpisodesSettingsProvider =
    NotifierProvider<LatestEpisodesSettings, Set<String>>(
      LatestEpisodesSettings.new,
    );

/// Remembers which sources to show when they are secondary.
class LatestEpisodesSettings extends Notifier<Set<String>> {
  static const _storageKey = 'home_secondary_latest_episodes';

  @override
  Set<String> build() {
    final saved = ref.watch(storageServiceProvider).getString(_storageKey);
    return Set.unmodifiable(
      saved?.split(',').where((id) => id.isNotEmpty) ?? const <String>[],
    );
  }

  Future<void> setEnabled(String id, bool enabled) async {
    if (id == ref.read(activeProviderProvider)?.packageName ||
        state.contains(id) == enabled) {
      return;
    }
    final next = {...state};
    if (enabled) {
      next.add(id);
    } else {
      next.remove(id);
    }
    state = Set.unmodifiable(next);
    await ref
        .read(storageServiceProvider)
        .setString(_storageKey, next.isEmpty ? null : next.join(','));
  }
}

String _episodesKey(String scope) => 'home_secondary_episodes_snapshot_v1:$scope';

final secondaryLatestEpisodesProvider = FutureProvider.autoDispose
    .family<MapEntry<String, List<MultimediaItem>>?, AnimeWitcherProvider>(
      (ref, source) async {
        final scope = ref.watch(homeRailScopeProvider(source));
        final cache = ref.read(homeRailCacheProvider);
        final fresh = await source.getLatestHomeEpisodes();
        if (ref.mounted && homeRailScope(source) == scope) {
          cache.write(
            _episodesKey(scope),
            fresh == null || fresh.value.isEmpty
                ? null
                : {'section': fresh.key, 'items': fresh.value},
          );
        }
        return fresh;
      },
      retry: (_, _) => null,
    );

/// Do not subscribe to the request just to read a snapshot: a cold generic
/// catalogue keeps its single loading surface as secondary requests warm.
final restoredSecondaryLatestEpisodesProvider = Provider.autoDispose
    .family<MapEntry<String, List<MultimediaItem>>?, AnimeWitcherProvider>(
      (ref, source) {
        final scope = ref.watch(homeRailScopeProvider(source));
        return _readEpisodes(ref, scope);
      },
    );

MapEntry<String, List<MultimediaItem>>? _readEpisodes(Ref ref, String scope) =>
    ref.read(homeRailCacheProvider).read(_episodesKey(scope), (raw) {
      if (raw is! Map || raw['section'] is! String || raw['items'] is! List) {
        return null;
      }
      final items = readHomeCards(raw['items']);
      return items.isEmpty ? null : MapEntry(raw['section'] as String, items);
    });

final cachedSecondaryLatestEpisodesProvider = Provider.autoDispose.family<
    AsyncValue<MapEntry<String, List<MultimediaItem>>?>,
    AnimeWitcherProvider>((ref, source) {
  final scope = ref.watch(homeRailScopeProvider(source));
  final result = ref.watch(secondaryLatestEpisodesProvider(source));
  if (!result.isLoading && result.hasValue && !result.hasError) return result;
  // Riverpod may carry a previous value from a different discovery policy.
  final kept = _readEpisodes(ref, scope);
  if (kept != null) return AsyncData(kept);
  if (!result.isLoading && result.hasError) {
    return AsyncError(result.error!, result.stackTrace!);
  }
  return const AsyncLoading();
});
