import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/anime3rb_account_service.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/animewitcher_sync_ids.dart';
import '../../../core/account/witanime_account_service.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/storage/anime3rb_library_service.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/storage/witanime_library_service.dart';
import '../../library/presentation/library_provider.dart';

enum DetailsLibraryReadState { local, loading, confirmed, unavailable }

typedef _DetailsLibraryOwner = ({
  String? nativeUid,
  Object? nativeSession,
  String? witanimeId,
  String? anime3rbId,
});

mixin DetailsLibraryMembership<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  MultimediaItem get libraryItem;

  /// A quick preview needs a fresh owner-scoped answer before editing either
  /// category or favorite. Full manga Details keeps its usual offline UI.
  bool get requireConfirmedMangaLibrary => false;

  LibraryMembership? _serverMembership;
  AnimeLibraryCategoryAnswer? _serverCategory;
  AnimeLibraryCategoryAnswer? get knownLibraryCategory =>
      _libraryOwner == _activeLibraryOwner ? _serverCategory : null;
  DetailsLibraryReadState _libraryReadState = DetailsLibraryReadState.local;
  DetailsLibraryReadState get libraryReadState {
    if (_libraryReadState != DetailsLibraryReadState.local &&
        _libraryOwner != _activeLibraryOwner) {
      return DetailsLibraryReadState.loading;
    }
    return _libraryReadState;
  }

  ({LibraryCategory? value})? _editedCategory;
  bool? _editedFavorite;
  int? _libraryEditRequest;
  int _libraryRequest = 0;
  _DetailsLibraryOwner? _libraryOwner;

  _DetailsLibraryOwner? get _activeLibraryOwner {
    final providerId = libraryItem.provider;
    String? aw;
    Object? session;
    String? wt;
    String? a3;
    try {
      final account = ref.read(animeWitcherAccountServiceProvider);
      aw = account.accountUid;
      session = account.animeLibrarySessionIdentity;
    } catch (_) {}
    if (providerId == WitanimeProvider.id) {
      try {
        wt = ref.read(witanimeAccountServiceProvider).accountId;
      } catch (_) {}
    }
    if (providerId == Anime3rbProvider.id) {
      try {
        a3 = ref.read(anime3rbAccountServiceProvider).accountId;
      } catch (_) {}
    }
    if (aw == null && wt == null && a3 == null) return null;
    return (
      nativeUid: aw,
      nativeSession: session,
      witanimeId: wt,
      anime3rbId: a3,
    );
  }

  LibraryMembership get libraryMembership {
    final item = libraryItem;
    // A missing local entry does not answer a signed-in membership lookup.
    final library = libraryReadState == DetailsLibraryReadState.local
        ? ref.read(libraryProvider.notifier)
        : null;
    final sameOwner = _libraryOwner == _activeLibraryOwner;
    final remote = sameOwner ? _serverMembership : null;
    final partialCategory = sameOwner ? _serverCategory : null;
    final editedCategory = sameOwner ? _editedCategory : null;
    final editedFavorite = sameOwner ? _editedFavorite : null;
    return (
      category: editedCategory != null
          ? editedCategory.value
          : remote != null
          ? remote.category
          : partialCategory != null
          ? partialCategory.category
          : library?.itemCategory(
              item.url,
              providerId: item.provider,
              manga: item.contentType == MultimediaContentType.manga,
            ),
      favorite:
          editedFavorite ??
          (remote == null
              ? (library?.isFavorite(item.url, providerId: item.provider) ??
                    false)
              : remote.favorite),
    );
  }

  bool _hasRemoteLibrary(MultimediaItem item) {
    try {
      if (item.provider == WitanimeProvider.id &&
          ref.read(witanimeAccountServiceProvider).isSignedIn) {
        return true;
      }
      if (item.provider == Anime3rbProvider.id &&
          ref.read(anime3rbAccountServiceProvider).isSignedIn) {
        return true;
      }
      return ref.read(animeWitcherAccountServiceProvider).isSignedIn &&
          (item.contentType == MultimediaContentType.manga ||
              AnimeWitcherSyncIds.animeIdFromUrl(item.url) != null);
    } catch (_) {
      return false;
    }
  }

  void retryLibraryRead() {
    final known = knownLibraryCategory;
    setState(() {
      scheduleLibraryRead();
      _serverCategory = known;
    });
  }

  void scheduleLibraryRead({
    AnimeLibraryRead? Function(MultimediaItem)? startPageRead,
  }) {
    final request = ++_libraryRequest;
    _libraryOwner = _activeLibraryOwner;
    _serverMembership = null;
    _serverCategory = null;
    _editedCategory = null;
    _editedFavorite = null;
    final item = libraryItem;
    final owner = _libraryOwner;
    final hasRemote = _hasRemoteLibrary(item);
    // Native anime uses its dedicated read/cache. Manga previews require
    // the same authority, but only from the manga shelf and favorites.
    final manga = item.contentType == MultimediaContentType.manga;
    final nativeAnimeRead =
        hasRemote &&
        !manga &&
        item.provider != WitanimeProvider.id &&
        item.provider != Anime3rbProvider.id;
    final serverOnly = nativeAnimeRead ||
        (hasRemote &&
            requireConfirmedMangaLibrary &&
            AnimeWitcherSyncIds.nativePreviewMangaId(item) != null);
    if (nativeAnimeRead) {
      _serverMembership = ref
          .read(animeWitcherAccountServiceProvider)
          .peekAnimeLibraryMembership(item.url);
    }
    _libraryReadState = !serverOnly
        ? DetailsLibraryReadState.local
        : _serverMembership == null
        ? DetailsLibraryReadState.loading
        : DetailsLibraryReadState.confirmed;
    if (!hasRemote) return;
    bool isCurrent() =>
        mounted && request == _libraryRequest && owner == _activeLibraryOwner;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!isCurrent()) return;
      LibraryMembership? remote;
      try {
        final pageRead = nativeAnimeRead
            ? startPageRead?.call(item) ??
                  ref
                      .read(animeWitcherAccountServiceProvider)
                      .startAnimeLibraryRead(item.url)
            : null;
        if (pageRead != null) {
          unawaited(
            pageRead.category.then((category) {
              if (category != null &&
                  isCurrent() &&
                  _serverMembership == null &&
                  _serverCategory != category) {
                setState(() => _serverCategory = category);
              }
            }),
          );
          remote = await pageRead.membership;
        } else if (item.provider == WitanimeProvider.id) {
          final wtAccount = ref.read(witanimeAccountServiceProvider);
          if (wtAccount.isSignedIn) {
            final wtRemote = await ref
                .read(witanimeLibraryServiceProvider)
                .fetchMembership(item);
            if (!isCurrent()) return;
            final awCategory = ref
                .read(libraryProvider.notifier)
                .localOnlyAnimeWitcherCategory(item.url);
            if (wtRemote != null) {
              remote = (
                category: wtRemote.category ?? awCategory,
                favorite: wtRemote.favorite,
              );
            }
          }
        } else if (item.provider == Anime3rbProvider.id) {
          final a3Account = ref.read(anime3rbAccountServiceProvider);
          if (a3Account.isSignedIn) {
            final a3Remote = await ref
                .read(anime3rbLibraryServiceProvider)
                .fetchMembership(item);
            if (!isCurrent()) return;
            if (a3Remote != null) {
              remote = a3Remote;
            }
          }
        }
        if (pageRead == null && remote == null) {
          final account = ref.read(animeWitcherAccountServiceProvider);
          remote = manga
              ? await account.fetchMangaLibraryMembership(item)
              : await account.fetchAnimeLibraryMembership(item.url);
        }
      } catch (_) {
        // A failed request is not confirmation that the anime is unlisted.
      }
      if (!isCurrent() ||
          // A stale/offline refresh is not a new answer; keep known values.
          (remote == null && (!serverOnly || _serverMembership != null)) ||
          (remote != null && remote == _serverMembership)) {
        return;
      }
      setState(() {
        _serverMembership = remote;
        if (serverOnly) {
          _libraryReadState = remote == null
              ? DetailsLibraryReadState.unavailable
              : DetailsLibraryReadState.confirmed;
        }
      });
    });
  }

  Future<void> editLibrary(
    LibraryMembership next,
    Future<void> Function() apply, {
    required bool favorite,
  }) async {
    final request = _libraryRequest;
    final owner = _libraryOwner;
    if (!mounted ||
        _libraryEditRequest == request ||
        owner != _activeLibraryOwner) {
      return;
    }
    final previousCategory = _editedCategory;
    final previousFavorite = _editedFavorite;
    _libraryEditRequest = request;
    setState(() {
      if (favorite) {
        _editedFavorite = next.favorite;
      } else {
        _editedCategory = (value: next.category);
      }
    });
    try {
      await apply();
    } catch (_) {
      if (mounted &&
          request == _libraryRequest &&
          owner == _activeLibraryOwner) {
        setState(() {
          _editedCategory = previousCategory;
          _editedFavorite = previousFavorite;
        });
      }
      rethrow;
    } finally {
      if (_libraryEditRequest == request) _libraryEditRequest = null;
    }
  }

  void listenToLibraryAccount() {
    final providerId = libraryItem.provider;
    ref.listen(accountDataRevisionProvider, (_, _) {
      if (_libraryOwner != _activeLibraryOwner) {
        setState(scheduleLibraryRead);
      }
    });
    if (providerId == WitanimeProvider.id) {
      ref.listen(witanimeAccountRevisionProvider, (_, _) {
        if (_libraryOwner != _activeLibraryOwner) {
          setState(scheduleLibraryRead);
        }
      });
    }
    if (providerId == Anime3rbProvider.id) {
      ref.listen(anime3rbAccountRevisionProvider, (_, _) {
        if (_libraryOwner != _activeLibraryOwner) {
          setState(scheduleLibraryRead);
        }
      });
    }
  }
}
