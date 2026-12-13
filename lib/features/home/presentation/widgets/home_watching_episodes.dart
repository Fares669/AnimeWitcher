import 'package:collection/collection.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_account_service.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/multimedia_item.dart';

class _WatchingDemand {
  const _WatchingDemand(this.account, this.owner, this.ids);

  final AnimeWitcherAccountService account;
  final Object owner;
  final Set<String> ids;
  static const _equality = SetEquality<String>();

  @override
  bool operator ==(Object other) =>
      other is _WatchingDemand &&
      identical(account, other.account) &&
      owner == other.owner &&
      _equality.equals(ids, other.ids);

  @override
  int get hashCode => Object.hash(account, owner, _equality.hash(ids));
}

final _watchingEpisodesProvider = FutureProvider.autoDispose
    .family<Set<String>, _WatchingDemand>((ref, demand) {
      final account = demand.account;
      if (account.animeLibrarySessionIdentity != demand.owner) return const {};
      final cancel = CancelToken();
      final revision = account.animeLibraryRevision;
      void onWrite() {
        final id = account.lastAnimeLibraryChangedId;
        if (id != null &&
            demand.ids.contains(id) &&
            !account.hasPendingAnimeLibraryChange(id)) {
          // The write queue also announces when a mutation starts. Refresh
          // only once it settles, and only if a candidate could have changed.
          ref.invalidateSelf();
        }
      }

      revision.addListener(onWrite);
      ref.onDispose(() {
        revision.removeListener(onWrite);
        if (!cancel.isCancelled) {
          cancel.cancel('Home episodes preview changed.');
        }
      });
      return account.fetchWatchingAnimeIds(demand.ids, cancelToken: cancel);
    });

/// A pull/reselect can retry the same IDs after an unavailable lookup.
void refreshHomeWatchingEpisodes(WidgetRef ref) =>
    ref.invalidate(_watchingEpisodesProvider);

/// The private list lookup belongs to this one lazily mounted Home rail.
/// Public episodes always render immediately, even for an unavailable
/// account, and no library membership is needed for other Home sections.
class HomeWatchingEpisodes extends ConsumerStatefulWidget {
  const HomeWatchingEpisodes({
    super.key,
    required this.items,
    required this.builder,
  });

  final List<MultimediaItem> items;
  final Widget Function(List<MultimediaItem>, Set<MultimediaItem>) builder;

  @override
  ConsumerState<HomeWatchingEpisodes> createState() =>
      _HomeWatchingEpisodesState();
}

class _HomeWatchingEpisodesState extends ConsumerState<HomeWatchingEpisodes> {
  late Map<MultimediaItem, String> _itemsToId;
  late Set<String> _ids;
  int _indexedLength = -1;
  MultimediaItem? _indexedFirst;
  Object? _lastOwner;
  Set<String> _lastWatchingIds = const {};

  @override
  void initState() {
    super.initState();
    _indexCandidates();
  }

  @override
  void didUpdateWidget(HomeWatchingEpisodes oldWidget) {
    super.didUpdateWidget(oldWidget);
    final first = widget.items.isEmpty ? null : widget.items.first;
    if (!identical(oldWidget.items, widget.items) ||
        widget.items.length != _indexedLength ||
        !identical(first, _indexedFirst)) {
      _indexCandidates();
    }
  }

  void _indexCandidates() {
    _itemsToId = Map.identity();
    _ids = {};
    _indexedLength = widget.items.length;
    _indexedFirst = widget.items.isEmpty ? null : widget.items.first;
    for (final item in widget.items) {
      if (item.provider != AnimeWitcherAccountService.animeWitcherProvider ||
          (item.contentType != MultimediaContentType.anime &&
              item.contentType != MultimediaContentType.movie)) {
        continue;
      }
      final id = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
      if (id == null) continue;
      _itemsToId[item] = id;
      _ids.add(id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (_ids.isEmpty) return widget.builder(items, const {});
    final account = ref.watch(animeWitcherAccountServiceProvider);
    final owner = ref.watch(
      accountDataRevisionProvider.select(
        (_) => account.animeLibrarySessionIdentity,
      ),
    );
    if (owner == null) {
      _lastOwner = null;
      _lastWatchingIds = const {};
      return widget.builder(items, const {});
    }
    if (_lastOwner != owner) {
      _lastOwner = owner;
      _lastWatchingIds = const {};
    }
    final membership = ref.watch(
      _watchingEpisodesProvider(_WatchingDemand(account, owner, _ids)),
    );
    final Set<String>? ids;
    if (membership.isLoading) {
      // Keep badges already resolved for the same account while pagination
      // appends new items so existing cards do not flicker off.
      ids = _lastWatchingIds.isEmpty ? null : _lastWatchingIds;
    } else {
      final resolved = membership.asData?.value ?? const <String>{};
      _lastWatchingIds = resolved;
      ids = resolved;
    }
    if (ids == null || ids.isEmpty) return widget.builder(items, const {});

    final watching = Set<MultimediaItem>.identity();
    for (final item in items) {
      if (ids.contains(_itemsToId[item])) {
        watching.add(item);
      }
    }
    // Preserve the source chronological order; only highlight watching titles.
    return widget.builder(items, watching);
  }
}
