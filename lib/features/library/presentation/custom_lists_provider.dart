import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/storage/storage_service.dart';
import '../domain/custom_library_list.dart';

/// Server synchronization backend for a signed-in AnimeWitcher account's
/// custom anime lists (`users/{profileId}/custom_lists`).
abstract interface class CustomListsRemote {
  Future<List<CustomLibraryList>> loadLists();
  Future<void> createList(CustomLibraryList list);
  Future<void> updateList(String id, {String? name, String? description});
  Future<void> updateCover(String id, CustomListCover cover);
  Future<void> deleteList(String id);
  Future<void> addAnime(String id, MultimediaItem item);
  Future<void> removeAnime(
    String id,
    String animeId, {
    bool resetCoverToDefault = false,
  });
}

final class _AnimeWitcherCustomListsRemote implements CustomListsRemote {
  const _AnimeWitcherCustomListsRemote(this._service);

  final AnimeWitcherAccountService _service;

  @override
  Future<List<CustomLibraryList>> loadLists() => _service.loadCustomLists();

  @override
  Future<void> createList(CustomLibraryList list) =>
      _service.createRemoteCustomList(list);

  @override
  Future<void> updateList(String id, {String? name, String? description}) =>
      _service.updateRemoteCustomList(id, name: name, description: description);

  @override
  Future<void> updateCover(String id, CustomListCover cover) =>
      _service.updateRemoteCustomListCover(id, cover);

  @override
  Future<void> deleteList(String id) => _service.deleteRemoteCustomList(id);

  @override
  Future<void> addAnime(String id, MultimediaItem item) =>
      _service.addRemoteCustomListAnime(id, item);

  @override
  Future<void> removeAnime(
    String id,
    String animeId, {
    bool resetCoverToDefault = false,
  }) => _service.removeRemoteCustomListAnime(
    id,
    animeId,
    resetCoverToDefault: resetCoverToDefault,
  );
}

/// One owner binding for a series of list actions. A freshly opened owner
/// gets a new binding even if it later returns to the same storage namespace.
final class CustomLibraryScope {
  factory CustomLibraryScope.native({
    String? uid,
    bool Function()? stillCurrent,
    CustomListsRemote? remote,
  }) => CustomLibraryScope._(_nativeListStorageKey(uid), stillCurrent, remote);

  const CustomLibraryScope._(this.storageKey, this._stillCurrent, this.remote);

  final String storageKey;
  final bool Function()? _stillCurrent;
  final CustomListsRemote? remote;

  bool get isCurrentAccount => _stillCurrent?.call() ?? true;

  bool get isSynced => remote != null;
}

String _nativeListStorageKey(String? uid) {
  final owner = uid?.trim();
  final namespace = jsonEncode([
    animeWitcherNativeProviderId,
    owner == '' ? null : owner,
  ]);
  return 'custom_library_lists_v1_${sha256.convert(utf8.encode(namespace))}';
}

final nativeCustomListsAvailableProvider = Provider<bool>((ref) {
  return ref.watch(
    activeProviderProvider.select(
      (provider) => provider?.packageName == animeWitcherNativeProviderId,
    ),
  );
});

final customListScopeProvider = Provider<CustomLibraryScope?>((ref) {
  if (!ref.watch(nativeCustomListsAvailableProvider)) return null;

  final owner = ref.watch(
    animeWitcherAccountControllerProvider.select((account) {
      final loaded = account.asData?.value;
      if (loaded == null) return null;
      return (signedIn: loaded.isSignedIn, uid: loaded.profile?.uid.trim());
    }),
  );
  if (owner == null || (owner.signedIn && (owner.uid ?? '').isEmpty)) {
    return null;
  }
  final uid = owner.signedIn ? owner.uid : null;
  final service = ref.read(animeWitcherAccountServiceProvider);
  bool isCurrent() => uid == null
      ? !service.hasRestorableSession
      : service.isSignedIn && service.accountUid?.trim() == uid;

  // Do not mistake a still-restoring account for the local guest owner.
  return isCurrent()
      ? CustomLibraryScope.native(
          uid: uid,
          stillCurrent: isCurrent,
          remote: uid != null ? _AnimeWitcherCustomListsRemote(service) : null,
        )
      : null;
});

/// Feature-local cache for custom lists. Synced accounts mirror server state
/// here for instant startup and offline display; guest sessions store here
/// locally.
final class CustomLibraryListStore {
  const CustomLibraryListStore({
    required this.readText,
    required this.writeText,
  });

  final String? Function(String key) readText;
  final Future<void> Function(String key, String value) writeText;

  List<CustomLibraryList> read(CustomLibraryScope scope) {
    final stored = readText(scope.storageKey);
    if (stored == null) return const [];
    final Object? root = jsonDecode(stored);
    if (root is! Map<String, Object?> || root['version'] != 1) {
      throw const FormatException('Unknown custom library format');
    }
    final values = root['lists'];
    if (values is! List<Object?>) {
      throw const FormatException('Invalid custom library payload');
    }
    final seen = <String>{};
    final lists = <CustomLibraryList>[];
    for (final value in values) {
      if (value is! Map<String, Object?>) {
        throw const FormatException('Invalid custom library entry');
      }
      final list = CustomLibraryList.fromJson(value);
      if (!seen.add(list.id)) {
        throw const FormatException('Duplicate custom library ID');
      }
      lists.add(list);
    }
    return List.unmodifiable(lists);
  }

  Future<void> write(CustomLibraryScope scope, List<CustomLibraryList> lists) =>
      writeText(
        scope.storageKey,
        jsonEncode({
          'version': 1,
          'lists': [for (final list in lists) list.toJson()],
        }),
      );
}

final customLibraryListStoreProvider = Provider<CustomLibraryListStore>((ref) {
  final local = ref.watch(storageServiceProvider);
  return CustomLibraryListStore(
    readText: local.getString,
    writeText: local.setString,
  );
});

final customListsProvider =
    AsyncNotifierProvider<CustomLists, List<CustomLibraryList>>(
      CustomLists.new,
      retry: (_, _) => null,
    );

final class CustomListException implements Exception {
  const CustomListException(this.message);
  final String message;
}

CustomLibraryList? customListById(List<CustomLibraryList> lists, String id) {
  for (final list in lists) {
    if (list.id == id) return list;
  }
  return null;
}

class CustomLists extends AsyncNotifier<List<CustomLibraryList>> {
  Future<void> _writeTail = Future.value();

  @override
  List<CustomLibraryList> build() {
    final scope = ref.watch(customListScopeProvider);
    if (scope == null || !scope.isCurrentAccount) return const [];
    final cached = ref.watch(customLibraryListStoreProvider).read(scope);
    if (scope.remote != null) {
      unawaited(refreshFromServer(scope));
    }
    return cached;
  }

  /// Synchronizes custom lists from the AnimeWitcher Firestore server when the
  /// active scope is signed in.
  Future<void> refreshFromServer(
    CustomLibraryScope expected, {
    bool rethrowOnError = false,
  }) {
    final remote = expected.remote;
    if (remote == null) return Future<void>.value();
    final next = _writeTail.then((_) async {
      if (!_isStillExpected(expected)) return;
      final store = ref.read(customLibraryListStoreProvider);
      try {
        final remoteLists = List<CustomLibraryList>.unmodifiable(
          await remote.loadLists(),
        );
        if (!_isStillExpected(expected)) return;
        await store.write(expected, remoteLists);
        if (_isStillExpected(expected)) {
          state = AsyncData(remoteLists);
        }
      } catch (_) {
        if (rethrowOnError) rethrow;
      }
    });
    _writeTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<CustomLibraryList> createList(
    CustomLibraryScope scope, {
    required String name,
    required String description,
    CustomListCover cover = CustomListCover.defaultCover,
  }) => _edit(scope, (lists) async {
    _validateText(name, description);
    final random = Random.secure();
    String id;
    do {
      id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    } while (customListById(lists, id) != null);
    final list = CustomLibraryList(
      id: id,
      name: name.trim(),
      description: description.trim(),
      cover: cover,
    );
    await _runRemote(scope, (remote) => remote.createList(list));
    return (rows: [list, ...lists], result: list);
  });

  /// The original server treats cover edits as a separate mutation.
  Future<void> updateList(
    CustomLibraryScope scope,
    String id, {
    required String name,
    required String description,
  }) => _edit<void>(scope, (lists) async {
    _validateText(name, description);
    final index = _index(lists, id);
    final original = lists[index];
    final nextName = name.trim();
    final nextDescription = description.trim();
    final nameChanged = original.name != nextName;
    final descriptionChanged = original.description != nextDescription;
    if (!nameChanged && !descriptionChanged) {
      return (rows: lists, result: null);
    }
    await _runRemote(
      scope,
      (remote) => remote.updateList(
        id,
        name: nameChanged ? nextName : null,
        description: descriptionChanged ? nextDescription : null,
      ),
    );
    final updated = [...lists];
    updated[index] = original.copyWith(
      name: nextName,
      description: nextDescription,
    );
    return (rows: updated, result: null);
  });

  Future<void> updateCover(
    CustomLibraryScope scope,
    String id,
    CustomListCover cover,
  ) => _edit<void>(scope, (lists) async {
    final index = _index(lists, id);
    final original = lists[index];
    if (original.cover == cover) return (rows: lists, result: null);
    if (cover.isPoster &&
        !original.items.any(
          (item) => customListAnimeId(item) == cover.animeId,
        )) {
      throw const CustomListException('الأنمي المختار لم يعد في هذه القائمة.');
    }
    await _runRemote(scope, (remote) => remote.updateCover(id, cover));
    final updated = [...lists];
    updated[index] = original.copyWith(cover: cover);
    return (rows: updated, result: null);
  });

  Future<void> deleteList(
    CustomLibraryScope scope,
    String id, {
    required String confirmedName,
  }) => _edit<void>(scope, (lists) async {
    final index = _index(lists, id);
    if (lists[index].name != confirmedName) {
      throw const CustomListException(
        'تغيّر اسم القائمة. راجعها وحاول مجددًا.',
      );
    }
    await _runRemote(scope, (remote) => remote.deleteList(id));
    final updated = [...lists]..removeAt(index);
    return (rows: updated, result: null);
  });

  /// Returns false for an existing anime, even if another add just finished.
  Future<bool> addTitle(
    CustomLibraryScope scope,
    String id,
    MultimediaItem item,
  ) => _edit(scope, (lists) async {
    final index = _index(lists, id);
    final title = customListTitleSnapshot(item);
    if (title == null) {
      throw const CustomListException(
        'القوائم المخصصة تدعم الأنمي من كتالوج AnimeWitcher فقط.',
      );
    }
    final list = lists[index];
    if (list.containsTitle(title)) return (rows: lists, result: false);
    await _runRemote(scope, (remote) => remote.addAnime(id, title));
    final updated = [...lists];
    updated[index] = list.copyWith(items: [title, ...list.items]);
    return (rows: updated, result: true);
  });

  Future<bool> removeTitle(
    CustomLibraryScope scope,
    String id,
    MultimediaItem item,
  ) => _edit(scope, (lists) async {
    final index = _index(lists, id);
    final list = lists[index];
    final key = customListTitleKey(item);
    final animeId = customListAnimeId(item);
    if (key == null || animeId == null || !list.containsTitle(item)) {
      return (rows: lists, result: false);
    }
    final resetCover = list.cover.isPoster && list.cover.animeId == animeId;
    await _runRemote(
      scope,
      (remote) =>
          remote.removeAnime(id, animeId, resetCoverToDefault: resetCover),
    );
    final updated = [...lists];
    updated[index] = list.copyWith(
      cover: resetCover ? CustomListCover.defaultCover : list.cover,
      items: list.items.where((row) => row.url != key),
    );
    return (rows: updated, result: true);
  });

  Future<void> _runRemote(
    CustomLibraryScope expected,
    Future<void> Function(CustomListsRemote remote) operation,
  ) async {
    final remote = expected.remote;
    if (remote == null) return;
    try {
      await operation(remote);
    } catch (_) {
      throw const CustomListException('تعذّرت مزامنة التغيير مع السيرفر.');
    }
    _requireCurrent(expected);
  }

  Future<T> _edit<T>(
    CustomLibraryScope expected,
    Future<({List<CustomLibraryList> rows, T result})> Function(
      List<CustomLibraryList>,
    )
    edit,
  ) {
    final next = _writeTail.then((_) async {
      _requireCurrent(expected);
      final store = ref.read(customLibraryListStoreProvider);
      // Load within the serial operation, after all preceding saves. A bad
      // payload is never converted into empty writable data.
      final old = store.read(expected);
      final change = await edit(old);
      if (!identical(old, change.rows)) {
        final updated = List<CustomLibraryList>.unmodifiable(change.rows);
        await store.write(expected, updated);
        if (ref.mounted) {
          final current = ref.read(customListScopeProvider);
          if (current != null &&
              current.storageKey == expected.storageKey &&
              current.isCurrentAccount) {
            state = AsyncData(updated);
          }
        }
      }
      _requireCurrent(expected);
      return change.result;
    });
    // One rejected operation must not hold the next valid edit hostage.
    _writeTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  bool _isStillExpected(CustomLibraryScope expected) =>
      ref.mounted &&
      identical(ref.read(customListScopeProvider), expected) &&
      expected.isCurrentAccount;

  void _requireCurrent(CustomLibraryScope expected) {
    if (!_isStillExpected(expected)) {
      throw const CustomListException(
        'تغيّر الحساب أو المصدر. افتح قوائمك من جديد.',
      );
    }
  }

  int _index(List<CustomLibraryList> lists, String id) {
    final index = lists.indexWhere((list) => list.id == id);
    if (index < 0) throw const CustomListException('القائمة لم تعد موجودة.');
    return index;
  }

  void _validateText(String name, String description) {
    if (!isCustomListNameValid(name)) {
      throw const CustomListException('اكتب اسمًا صالحًا للقائمة.');
    }
    if (!isCustomListDescriptionValid(description)) {
      throw const CustomListException('وصف القائمة طويل جدًا.');
    }
  }
}
