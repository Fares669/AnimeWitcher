import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_providers.dart';
import '../../core/account/animewitcher_comment_models.dart';
import '../../core/account/animewitcher_sync_ids.dart';
import '../../core/domain/entity/multimedia_item.dart';
import '../../core/extensions/extension_manager.dart';
import '../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../core/utils/safe_uri.dart';

/// Only the built-in anime catalogue participates. In particular a foreign
/// provider may not be resolved to a native document just because IDs overlap.
String? nativeDetailsWarmupId(MultimediaItem item) {
  final provider = item.provider?.trim();
  if ((provider != animeWitcherNativeProviderId && provider != 'AnimeWitcher') ||
      !const {
        MultimediaContentType.anime,
        MultimediaContentType.movie,
        MultimediaContentType.series,
      }.contains(item.contentType)) {
    return null;
  }
  final uri = safeTryParseUri(item.url);
  if (uri == null ||
      !const {'http', 'https'}.contains(uri.scheme) ||
      uri.userInfo.isNotEmpty ||
      uri.pathSegments.length != 2) {
    return null;
  }
  final id = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
  if (id == null ||
      id == '.' ||
      id == '..' ||
      utf8.encode(id).length > 1500 ||
      RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id)) {
    return null;
  }
  return id;
}

final nativeDetailsWarmupCoordinatorProvider =
    Provider<NativeDetailsWarmupCoordinator>((ref) {
      final native = ref
          .watch(extensionManagerProvider)
          .whereType<AnimeWitcherNativeProvider>()
          .firstOrNull;
      final coordinator = NativeDetailsWarmupCoordinator(
        prefetch: native == null
            ? (_) async {}
            : native.prefetchDetailsSeeds,
        isReady: (item) =>
            native == null || native.cachedDetailsSeed(item) != null,
      );
      // Account revisions are an existing in-memory invalidation signal.
      // Do not restore/read a session or perform account-specific I/O just
      // because catalog artwork happened to become visible.
      if (native != null) {
        ref.listen(accountDataRevisionProvider, (_, _) {
          coordinator.discardPending();
        });
      }
      ref.onDispose(coordinator.dispose);
      return coordinator;
    });

class _WarmupCandidate {
  const _WarmupCandidate(this.item, this.isCurrent, this.visible);
  final MultimediaItem item;
  final bool Function() isCurrent;
  final bool visible;
}

class _WarmupWindow {
  _WarmupWindow(this.isCurrent);
  bool Function() isCurrent;
}

/// Coalesce visible cards from grids, shelves and rails into a single bounded
/// metadata batch. Pending speculative work can be replaced on fast scroll;
/// actual Details opens use the native provider directly, not this queue.
class NativeDetailsWarmupCoordinator {
  NativeDetailsWarmupCoordinator({
    required Future<void> Function(Iterable<MultimediaItem>) prefetch,
    bool Function(MultimediaItem)? isReady,
    DateTime Function()? now,
  }) : _prefetch = prefetch,
       _isReady = isReady ?? ((_) => false),
       _now = now ?? DateTime.now;

  static const batchSize = 30;
  static const _retryCooldown = Duration(seconds: 30);
  static const _maxRecent = 512;

  final Future<void> Function(Iterable<MultimediaItem>) _prefetch;
  final bool Function(MultimediaItem) _isReady;
  final DateTime Function() _now;
  final _pending = LinkedHashMap<String, _WarmupCandidate>();
  final _recent = LinkedHashMap<String, DateTime>();
  final _groups = <Object, _WarmupWindow>{};
  bool _scheduled = false;
  bool _running = false;
  bool _disposed = false;

  /// Each painted anchor can nominate a nearby search-result window. Other
  /// pages merely offer their painted cards; no full-catalog scans.
  void offer(
    MultimediaItem item, {
    required bool Function() isCurrent,
    Object? group,
    Iterable<MultimediaItem> Function()? nearby,
  }) {
    if (_disposed || nativeDetailsWarmupId(item) == null) return;
    _add(item, isCurrent, visible: true);
    if (nearby != null) {
      final previous = group == null ? null : _groups[group];
      if (previous != null) {
        // A different painted anchor in this window supersedes the first.
        previous.isCurrent = isCurrent;
      } else {
        final window = _WarmupWindow(isCurrent);
        if (group != null) {
          if (_groups.length >= batchSize) _groups.remove(_groups.keys.first);
          _groups[group] = window;
        }
        bool current() => window.isCurrent();
        for (final candidate in nearby().take(batchSize)) {
          _add(candidate, current, visible: false);
        }
      }
    }
    _schedule();
  }

  void _add(
    MultimediaItem item,
    bool Function() isCurrent, {
    required bool visible,
  }) {
    final id = nativeDetailsWarmupId(item);
    if (id == null || _recent[id]?.isAfter(_now()) == true) return;
    final previous = _pending[id];
    if (previous != null && previous.visible && !visible) return;

    // New viewport anchors can displace lookahead entries, never the reverse.
    if (previous == null && _pending.length >= batchSize) {
      final discard = _pending.entries
          .where((entry) => !entry.value.visible)
          .firstOrNull
          ?.key;
      if (discard != null) {
        _pending.remove(discard);
      } else if (visible) {
        _pending.remove(_pending.keys.first);
      } else {
        return;
      }
    }
    _pending.remove(id);
    _pending[id] = _WarmupCandidate(item, isCurrent, visible);
  }

  void _schedule() {
    if (_scheduled || _disposed || _running || _pending.isEmpty) return;
    _scheduled = true;
    // All sibling paint callbacks from this frame can contribute before I/O.
    scheduleMicrotask(() {
      _scheduled = false;
      if (!_disposed) unawaited(_flush());
    });
  }

  Future<void> _flush() async {
    if (_running || _disposed) return;
    final candidates = _pending.entries.toList(growable: false);
    _pending.clear();
    _groups.clear();
    final eligible = <bool Function(), bool>{};
    final items = <MultimediaItem>[];
    final now = _now();
    // Preserve current viewport priority over speculative neighboring titles.
    for (final visible in [true, false]) {
      for (final entry in candidates) {
        final candidate = entry.value;
        if (candidate.visible != visible ||
            _recent[entry.key]?.isAfter(now) == true) {
          continue;
        }
        try {
          if (!eligible.putIfAbsent(candidate.isCurrent, candidate.isCurrent) ||
              _isReady(candidate.item)) {
            continue;
          }
        } catch (_) {
          continue;
        }
        items.add(candidate.item);
        _recent.remove(entry.key);
        _recent[entry.key] = now.add(_retryCooldown);
      }
    }
    while (_recent.length > _maxRecent) {
      _recent.remove(_recent.keys.first);
    }
    if (items.isEmpty) return;
    _running = true;
    try {
      await _prefetch(items);
    } catch (_) {
      // Speculation must never surface as a catalog error or delay navigation.
    } finally {
      _running = false;
      _schedule();
    }
  }

  /// Drop not-yet-started work from a superseded account/filter scope.
  void discardPending() {
    _pending.clear();
    _groups.clear();
    _recent.clear();
  }

  void dispose() {
    _disposed = true;
    discardPending();
  }
}

/// A transparent paint marker, not an eager build/layout hook. Lazy slivers
/// can create cards for their cache extent without making any network request.
/// An optional window supplies at most 30 nearby titles for visible search.
class NativeDetailsWarmup extends StatelessWidget {
  const NativeDetailsWarmup({
    super.key,
    required this.item,
    required this.child,
    this.group,
    this.nearbyItems,
  });

  final MultimediaItem item;
  final Widget child;
  final Object? group;
  final Iterable<MultimediaItem> Function()? nearbyItems;

  @override
  Widget build(BuildContext context) {
    if (nativeDetailsWarmupId(item) == null) return child;
    final ProviderContainer container;
    try {
      // Riverpod owns the scope implementation. Plain card widgets can also
      // be rendered without Riverpod (e.g. a standalone preview or test).
      container = ProviderScope.containerOf(context, listen: false);
    } on StateError {
      return child;
    }
    final route = ModalRoute.of(context);
    final ticker = TickerMode.getNotifier(context);
    return _WarmupMarker(
      item: item,
      group: group,
      nearbyItems: nearbyItems,
      container: container,
      route: route,
      ticker: ticker,
      child: child,
    );
  }
}

class _WarmupMarker extends SingleChildRenderObjectWidget {
  const _WarmupMarker({
    required this.item,
    required this.group,
    required this.nearbyItems,
    required this.container,
    required this.route,
    required this.ticker,
    required super.child,
  });
  final MultimediaItem item;
  final Object? group;
  final Iterable<MultimediaItem> Function()? nearbyItems;
  final ProviderContainer container;
  final ModalRoute<dynamic>? route;
  final ValueListenable<bool> ticker;

  @override
  _RenderWarmupMarker createRenderObject(BuildContext context) =>
      _RenderWarmupMarker(this);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderWarmupMarker renderObject,
  ) => renderObject.update(this);
}

class _RenderWarmupMarker extends RenderProxyBox {
  _RenderWarmupMarker(this._config);

  _WarmupMarker _config;
  DateTime? _lastOffer;
  int _generation = 0;

  void update(_WarmupMarker next) {
    if (nativeDetailsWarmupId(_config.item) !=
            nativeDetailsWarmupId(next.item) ||
        _config.group != next.group ||
        _config.container != next.container ||
        _config.route != next.route ||
        _config.ticker != next.ticker) {
      _generation++;
      _lastOffer = null;
      markNeedsPaint();
    }
    _config = next;
  }

  @override
  void detach() {
    _generation++;
    _lastOffer = null;
    super.detach();
  }

  bool _isCurrent(int generation) {
    if (!attached ||
        generation != _generation ||
        !_config.ticker.value ||
        _config.route?.isCurrent == false ||
        !hasSize ||
        size.isEmpty) {
      return false;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return false;
    }
    // An in-flight batch may have delayed this anchor. Re-check the current
    // paint transforms, including clipping by nested horizontal/vertical rails.
    RenderObject node = this;
    for (var parent = node.parent; parent != null; parent = node.parent) {
      if (!parent.paintsChild(node)) return false;
      node = parent;
    }
    if (node is! RenderView) return false;
    final bounds = MatrixUtils.transformRect(
      getTransformTo(node),
      Offset.zero & size,
    );
    if (!bounds.isFinite || !bounds.overlaps(Offset.zero & node.size)) {
      return false;
    }
    RenderObject child = this;
    for (var parent = child.parent; parent != null; parent = child.parent) {
      if (parent is RenderAbstractViewport) {
        final clip = parent.describeApproximatePaintClip(child);
        if (clip != null &&
            !bounds.overlaps(
              MatrixUtils.transformRect(parent.getTransformTo(node), clip),
            )) {
          return false;
        }
      }
      child = parent;
    }
    return true;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!_config.ticker.value || _config.route?.isCurrent == false) return;
    final now = DateTime.now();
    if (_lastOffer?.add(const Duration(seconds: 4)).isAfter(now) == true) {
      return;
    }
    _lastOffer = now;
    final generation = _generation;
    scheduleMicrotask(() {
      try {
        if (!_isCurrent(generation)) return;
        final config = _config;
        // Non-catalog card tests and offline legacy UI can omit the registry;
        // don't initialize all provider transports merely to warm a card.
        if (!config.container.exists(extensionManagerProvider) &&
            !config.container.exists(nativeDetailsWarmupCoordinatorProvider)) {
          return;
        }
        // Source/filter updates replace the marker or its group, making
        // previously queued anchors ineligible.
        config.container.read(nativeDetailsWarmupCoordinatorProvider).offer(
          config.item,
          isCurrent: () => _isCurrent(generation),
          group: config.group,
          nearby: config.nearbyItems,
        );
      } catch (_) {
        // The widget may have been disposed while the frame was settling.
      }
    });
  }
}
