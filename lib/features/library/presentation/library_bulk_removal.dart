import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/anime3rb_account_service.dart';
import '../../../core/account/witanime_account_service.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/storage/library_category.dart';
import 'custom_lists_provider.dart';
import 'history_provider.dart';
import 'library_media_kind.dart';
import 'library_provider.dart';

typedef _OwnerSnapshot = ({
  String? catalog,
  String? nativeUid,
  Object? nativeSession,
  Object? externalSession,
  bool restoring,
});

/// The account and catalogue in which a selection was made. Do not recapture
/// after confirmation: the same URL can exist in two accounts' libraries.
final class LibraryBulkRemovalOwner {
  const LibraryBulkRemovalOwner._(this._service, this._snapshot);

  final LibraryBulkRemoval _service;
  final _OwnerSnapshot _snapshot;
}

final class LibraryBulkRemovalResult {
  const LibraryBulkRemovalResult._({
    required this.removed,
    required this.failed,
    required this.skipped,
    required this.stopped,
  });

  final int removed;
  final List<MultimediaItem> failed;
  final int skipped;

  /// The account or catalogue changed; no further selected rows were edited.
  final bool stopped;
}

final libraryBulkRemovalProvider = Provider<LibraryBulkRemoval>(
  LibraryBulkRemoval._,
);

/// Coordinates the existing scoped writes. Native and external libraries keep
/// their existing local-first/queued sync behavior; a success here means a row
/// was removed from the local view, not that every server confirmed the edit.
final class LibraryBulkRemoval {
  LibraryBulkRemoval._(this._ref);

  final Ref _ref;

  _OwnerSnapshot _snapshot() {
    final native = _ref.read(animeWitcherAccountServiceProvider);
    final nativeSession = native.animeLibrarySessionIdentity;
    final catalog = _ref.read(activeProviderProvider)?.packageName;
    final externalSession = switch (catalog) {
      WitanimeProvider.id => _ref.read(witanimeAccountServiceProvider).session,
      Anime3rbProvider.id => _ref.read(anime3rbAccountServiceProvider).session,
      _ => null,
    };
    return (
      catalog: catalog,
      nativeUid: native.accountUid,
      nativeSession: nativeSession,
      externalSession: externalSession,
      restoring: native.hasRestorableSession && nativeSession == null,
    );
  }

  LibraryBulkRemovalOwner captureOwner() =>
      LibraryBulkRemovalOwner._(this, _snapshot());

  bool isCurrentOwner(LibraryBulkRemovalOwner owner) =>
      _ref.mounted &&
      identical(owner._service, this) &&
      !owner._snapshot.restoring &&
      owner._snapshot == _snapshot();

  Future<LibraryBulkRemovalResult> removeFromShelf(
    LibraryBulkRemovalOwner owner, {
    required LibraryMediaKind kind,
    required LibraryCategory category,
    required Iterable<MultimediaItem> items,
  }) => _remove(
    items,
    isCurrent: () => isCurrentOwner(owner),
    remove: (item, isCurrent) => _ref
        .read(libraryProvider.notifier)
        .removeSelectedFromShelf(
          item,
          kind: kind,
          category: category,
          isCurrent: isCurrent,
        ),
  );

  Future<LibraryBulkRemovalResult> removeFromRecent(
    LibraryBulkRemovalOwner owner, {
    required LibraryMediaKind? kind,
    required Iterable<MultimediaItem> items,
  }) => _remove(
    items,
    isCurrent: () => isCurrentOwner(owner),
    remove: (item, isCurrent) => kind != null && !kind.accepts(item)
        ? Future.value(false)
        : _ref
              .read(watchHistoryProvider.notifier)
              .removeSelectedFromHistory(item, isCurrent: isCurrent),
  );

  Future<LibraryBulkRemovalResult> removeFromCustomList(
    CustomLibraryScope scope, {
    required String listId,
    required Iterable<MultimediaItem> items,
  }) => _remove(
    items,
    isCurrent: () =>
        _ref.mounted &&
        identical(_ref.read(customListScopeProvider), scope) &&
        scope.isCurrentAccount,
    remove: (item, _) => _ref
        .read(customListsProvider.notifier)
        .removeTitle(scope, listId, item),
  );

  Future<LibraryBulkRemovalResult> _remove(
    Iterable<MultimediaItem> items, {
    required bool Function() isCurrent,
    required Future<bool> Function(
      MultimediaItem item,
      bool Function() isCurrent,
    )
    remove,
  }) async {
    var removed = 0;
    var skipped = 0;
    final failures = <MultimediaItem>[];
    // Freeze the selection before awaiting writes. Never run duplicate edits
    // for the same selected poster while the grid updates under the batch.
    final selected = <(String, String?, bool), MultimediaItem>{};
    for (final item in items) {
      selected.putIfAbsent((
        item.url,
        item.provider,
        LibraryMediaKind.manga.accepts(item),
      ), () => item);
    }
    for (final item in selected.values) {
      if (!isCurrent()) break;
      try {
        if (item.url.trim().isNotEmpty && await remove(item, isCurrent)) {
          removed++;
        } else {
          skipped++;
        }
      } catch (_) {
        failures.add(item);
      }
    }
    return LibraryBulkRemovalResult._(
      removed: removed,
      failed: List.unmodifiable(failures),
      skipped: skipped,
      stopped: !isCurrent(),
    );
  }
}
