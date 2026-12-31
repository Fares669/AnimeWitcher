import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/app_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/library_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../support/memory_storage_service.dart';

final class _Storage extends MemoryStorageService {
  bool highQualityPosters = false;

  @override
  bool isHighQualityPostersEnabled() => highQualityPosters;

  final Map<String, MultimediaItem> library = <String, MultimediaItem>{};
  final Map<String, String?> categories = <String, String?>{};
  final Map<String, bool> favorites = <String, bool>{};
  final Map<String, int> updatedAt = <String, int>{};
  final Map<String, int> syncedAt = <String, int>{};
  final Map<String, String?> syncedUid = <String, String?>{};

  @override
  String? getString(String key) => settings[key] as String?;

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      settings.remove(key);
    } else {
      settings[key] = value;
    }
  }

  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }

  @override
  Future<void> addToLibrary(
    MultimediaItem item, {
    String? category,
    bool replaceCategory = false,
    bool? favorite,
    int? updatedAt,
    String? syncedAccountUid,
    int? syncedAt,
  }) async {
    library[item.url] = item;
    if (replaceCategory || category != null) categories[item.url] = category;
    if (favorite != null) favorites[item.url] = favorite;
    this.updatedAt[item.url] =
        updatedAt ?? DateTime.now().millisecondsSinceEpoch;
    if (syncedAccountUid != null) syncedUid[item.url] = syncedAccountUid;
    if (syncedAt != null) this.syncedAt[item.url] = syncedAt;
  }

  @override
  List<MultimediaItem> getLibraryItems({String? category}) =>
      library.values.toList(growable: false);

  @override
  String? getLibraryItemCategory(String url) => categories[url];

  @override
  bool isLibraryItemFavorite(String url) => favorites[url] == true;

  @override
  int getLibraryItemUpdatedAt(String url) => updatedAt[url] ?? 0;

  @override
  int getLibraryItemSyncedAt(String url) => syncedAt[url] ?? 0;

  @override
  String? getLibraryItemSyncedAccountUid(String url) => syncedUid[url];

  @override
  Future<void> markLibraryItemSynced(
    String url, {
    required String accountUid,
    required int syncedAt,
  }) async {
    syncedUid[url] = accountUid;
    this.syncedAt[url] = syncedAt;
  }

  @override
  Future<void> removeFromLibrary(String url) async {
    library.remove(url);
    categories.remove(url);
    favorites.remove(url);
    updatedAt.remove(url);
    syncedAt.remove(url);
    syncedUid.remove(url);
  }

  @override
  List<Map<String, dynamic>> getContinueWatching() =>
      const <Map<String, dynamic>>[];

  @override
  List<Map<String, dynamic>> getWatchHistory() =>
      const <Map<String, dynamic>>[];
}

final class _SecureStorage extends SecureTokenStorage {
  _SecureStorage(super.storage);

  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

// First-page badge writes are deliberately unawaited by fetchLibraryPage.
// Await their actual Hive futures before reopening or signing out.
final class _HiveMangaFallbackStorage extends StorageService {
  final countWrites = <Future<void>>[];

  @override
  Future<void> setCachedLibraryCounts({
    required String providerKey,
    required String accountKey,
    required String mediaKindKey,
    required Map<String, int> counts,
    bool merge = true,
  }) {
    final write = super.setCachedLibraryCounts(
      providerKey: providerKey,
      accountKey: accountKey,
      mediaKindKey: mediaKindKey,
      counts: counts,
      merge: merge,
    );
    countWrites.add(write);
    return write;
  }
}

final class _ArrayTransform {
  const _ArrayTransform({
    required this.path,
    required this.field,
    required this.values,
    required this.append,
    required this.baseFields,
  });

  final String path;
  final String field;
  final List<dynamic> values;
  final bool append;
  final Map<String, dynamic> baseFields;
}

final class _Write {
  const _Write(this.path, this.fields, this.serverTimestampFields);

  final String path;
  final Map<String, dynamic> fields;
  final Set<String> serverTimestampFields;
}

final class _Firestore extends FirestoreRestClient {
  _Firestore({this.wireEncoder});

  final FirestoreRestClient? wireEncoder;
  final List<_Write> writes = <_Write>[];
  final List<String> queries = <String>[];
  bool offline = false;
  String? failedCollection;
  final stageError = StateError('private token https://private.example/uid-1');
  final List<_ArrayTransform> arrayTransforms = <_ArrayTransform>[];
  bool failArrayTransforms = false;
  Completer<void>? blockArrayTransforms;
  final List<String> deletes = <String>[];
  final Map<String, List<FirestoreDocument>> collections =
      <String, List<FirestoreDocument>>{};
  final Map<String, FirestoreDocument> documents =
      <String, FirestoreDocument>{};
  Completer<void>? blockDetails;
  Completer<void>? blockWrites;
  final List<String> detailRequests = <String>[];
  final List<List<String>> posterBatchRequests = <List<String>>[];
  final List<({bool manga, List<String> ids})> libraryBatchRequests =
      <({bool manga, List<String> ids})>[];
  bool failPosterBatch = false;
  bool failLibraryBatch = false;
  int countRequests = 0;

  @override
  Future<Map<String, Map<String, dynamic>>> fetchCatalogPosterFields(
    List<String> animeIds,
    String idToken,
  ) async {
    posterBatchRequests.add(List<String>.of(animeIds));
    if (failPosterBatch) throw StateError('poster endpoint unavailable');
    return {
      for (final id in animeIds)
        if (documents['anime_list/$id'] case final FirestoreDocument doc)
          id: doc.fields,
    };
  }

  @override
  Future<Map<String, Map<String, dynamic>>> fetchCatalogLibraryFields(
    List<String> ids,
    String idToken, {
    required bool manga,
  }) async {
    libraryBatchRequests.add((manga: manga, ids: List<String>.of(ids)));
    if (failLibraryBatch) throw StateError('library batch unavailable');
    final collection = manga ? 'manga_list' : 'anime_list';
    return {
      for (final id in ids)
        if (documents['$collection/$id'] case final FirestoreDocument doc)
          id: doc.fields,
    };
  }

  @override
  Future<void> setDocumentWithServerTimestamps(
    String path,
    Map<String, dynamic> fields,
    String idToken, {
    required Set<String> serverTimestampFields,
    bool merge = true,
  }) async {
    if (blockWrites != null) {
      await blockWrites!.future;
    }
    writes.add(
      _Write(
        path,
        Map<String, dynamic>.from(fields),
        Set<String>.from(serverTimestampFields),
      ),
    );
    await wireEncoder?.setDocumentWithServerTimestamps(
      path,
      fields,
      idToken,
      serverTimestampFields: serverTimestampFields,
      merge: merge,
    );
  }

  @override
  Future<void> patchDocument(
    String path,
    Map<String, dynamic> fields,
    String idToken, {
    Set<String> deleteFields = const <String>{},
    bool requireExisting = false,
  }) async {
    final encoder = wireEncoder;
    if (encoder == null) throw StateError('No synthetic PATCH encoder');
    await encoder.patchDocument(
      path,
      fields,
      idToken,
      deleteFields: deleteFields,
      requireExisting: requireExisting,
    );
  }

  @override
  Future<void> deleteDocument(String path, String idToken) async {
    deletes.add(path);
    final collection = path.substring(0, path.lastIndexOf('/'));
    collections[collection]?.removeWhere((doc) => doc.path == path);
  }

  @override
  Future<FirestoreDocument?> findLibraryDocument(
    String collectionPath,
    String id,
    String token, {
    required bool favorite,
    bool manga = false,
    bool canonicalKnownMissing = false,
  }) async {
    return collections[collectionPath]?.where((doc) {
      final ref = doc.fields['manga_doc_id'] ?? doc.fields['doc_ref'];
      return doc.id == id || ref == 'manga_list/$id';
    }).firstOrNull;
  }

  @override
  Future<List<FirestoreDocument>> queryOrderedDocuments(
    String collectionPath,
    String idToken, {
    String orderField = 'date',
    bool descending = true,
    int pageSize = 100,
  }) async {
    queries.add(collectionPath);
    if (offline) throw StateError('offline');
    return List<FirestoreDocument>.from(
      collections[collectionPath] ?? const <FirestoreDocument>[],
    );
  }

  final List<({String path, String? type, FirestoreDocument? cursor})>
  pageRequests = [];

  @override
  Future<List<FirestoreDocument>> queryLibraryDocumentsPage(
    String collectionPath,
    String idToken, {
    String? type,
    FirestoreDocument? startAfter,
    int limit = 30,
  }) async {
    pageRequests.add((path: collectionPath, type: type, cursor: startAfter));
    final docs = (collections[collectionPath] ?? [])
        .where((d) => type == null || d.fields['type'] == type)
        .toList();
    final start = startAfter == null
        ? 0
        : docs.indexWhere((d) => d.path == startAfter.path) + 1;
    return docs.skip(start).take(limit).toList();
  }

  @override
  Future<int> countLibraryDocuments(
    String collectionPath,
    String idToken, {
    String? type,
  }) async {
    countRequests++;
    return (collections[collectionPath] ?? [])
        .where((d) => type == null || d.fields['type'] == type)
        .length;
  }

  @override
  Future<void> transformArrayFieldValues(
    String path, {
    required String idToken,
    required String field,
    required Iterable<dynamic> values,
    required bool append,
    Map<String, dynamic> baseFields = const <String, dynamic>{},
  }) async {
    if (failArrayTransforms) {
      throw StateError('offline');
    }
    arrayTransforms.add(
      _ArrayTransform(
        path: path,
        field: field,
        values: values.toList(growable: false),
        append: append,
        baseFields: Map<String, dynamic>.from(baseFields),
      ),
    );
    await blockArrayTransforms?.future;
  }

  @override
  Future<List<FirestoreDocument>> listDocuments(
    String collectionPath,
    String idToken, {
    int pageSize = 100,
  }) async {
    if (collectionPath == failedCollection) throw stageError;
    return List<FirestoreDocument>.from(
      collections[collectionPath] ?? const <FirestoreDocument>[],
    );
  }

  @override
  Future<FirestoreDocument?> getDocument(String path, String idToken) async {
    detailRequests.add(path);
    if (blockDetails != null) await blockDetails!.future;
    return documents[path];
  }
}

Future<AnimeWitcherAccountService> _signedInService(
  _Firestore firestore, {
  StorageService? storage,
  AppDiagnostics? diagnostics,
  String uid = 'uid-1',
  String profileId = 'profile-1',
}) async {
  final backing = storage ?? _Storage();
  final secure = _SecureStorage(backing);
  final session = AnimeWitcherSession(
    uid: uid,
    idToken: 'token',
    refreshToken: 'refresh',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'reader@example.com',
  );
  final profile = AnimeWitcherProfile(
    documentId: profileId,
    uid: uid,
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'reader@example.com',
    userName: 'Reader',
  );
  secure.values['animewitcher_account_session_v1'] = jsonEncode(
    session.toJson(),
  );
  secure.values['animewitcher_account_profile_v1'] = jsonEncode(
    profile.toJson(),
  );

  final service = AnimeWitcherAccountService(
    storage: backing,
    secureStorage: secure,
    firestore: firestore,
    diagnostics: diagnostics,
  );
  await service.restoreCachedSession();
  expect(service.isSignedIn, isTrue);
  return service;
}

MultimediaItem _manga() => MultimediaItem(
  title: 'Manga One',
  url: 'https://animewitcher.com/manga/m1',
  posterUrl: 'https://img.example/m1.webp',
  contentType: MultimediaContentType.manga,
  provider: AnimeWitcherAccountService.animeWitcherProvider,
  syncData: const <String, String>{'mangaId': 'm1'},
);

FirestoreDocument _remote({
  required String path,
  required Map<String, dynamic> fields,
}) => FirestoreDocument(id: path.split('/').last, path: path, fields: fields);

// Exact previous extraction of a selected Firestore reference. This is a
// slash-delimited string, not a parsed URL. Keep the once-decoded last
// nonempty segment (including raw fallback on malformed percent encoding).
String _legacyReferenceLastSegment(String value) {
  final parts = value.split('/').where((part) => part.isNotEmpty).toList();
  if (parts.isEmpty) return value;
  final raw = parts.last;
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return raw;
  }
}

// Former implementation retained as an oracle, not used to obtain the
// measured result. Public mutation and real shelf page reads exercise the
// production helper independently.
String? _legacyMangaId(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.pathSegments.isEmpty) return null;
  final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
  if (segments.length < 2 || segments[segments.length - 2] != 'manga') {
    return null;
  }
  final raw = segments.last.trim();
  return raw.isEmpty ? null : raw;
}

String _fallbackMangaId(int i) => switch (i % 7) {
  3 => 'book-$i%20',
  5 => 'book/$i',
  _ => 'book-$i',
};

String _fallbackMangaUrl(int i) {
  final encoded = Uri.encodeComponent(_fallbackMangaId(i));
  return switch (i % 7) {
    1 => 'https://animewitcher.com/archive//manga//$encoded///?source=fixture',
    2 => 'https://legacy.fixture.invalid/manga/$encoded',
    4 => 'https://animewitcher.com/manga/%20$encoded%20/',
    6 => 'archive/manga/$encoded',
    _ => 'https://animewitcher.com/manga/$encoded',
  };
}

String _fallbackDigest(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

void main() {
  test('all four library collections preserve exact legacy reference selection and decoding', () async {
    final firestore = _Firestore();
    final storage = _Storage();
    final service = await _signedInService(firestore, storage: storage);
    // These are synthetic unresolved reference rows. The masked catalog
    // request exposes the exact decoded IDs before any card mapping or URL
    // encoding can normalize them. Keep both duplicate order and each
    // collection's original reference precedence observable.
    final cases = <Map<String, dynamic>>[
      {'doc_ref': 'direct-id'},
      {'doc_ref': 'catalog/direct-id/'},
      {'doc_ref': '//roots//tail///'},
      {'doc_ref': '/'}, {'doc_ref': '///'},
      {'doc_ref': ''}, {'doc_ref': '   '},
      {'doc_ref': 'root/a%2Fb///'},
      {'doc_ref': 'root/%2520/'},
      {'doc_ref': 'root/bad%zz//'},
      {'doc_ref': 'root/%FF/'},
      {'doc_ref': '%E2%98%83'},
      {'doc_ref': 'root/ عربي 🧙 /'},
      {'doc_ref': 'root/last?query=#fragment'},
      {'doc_ref': 'root/plus+value'},
      {'doc_ref': 'root/x${String.fromCharCode(0xd800)}y/'},
      {'doc_ref': 'root/../'},
      {'doc_ref': ' root//end  /// '},
      {'doc_ref': 7}, {'doc_ref': false},
      {'doc_ref': 'root/primary-doc-ref',
        'anime_doc_id': 'root/anime-priority',
        'manga_doc_id': 'root/manga-priority', 'manga_id': 'root/manga-other'},
      {'doc_ref': ' ', 'anime_doc_id': 'root/anime-fallback',
        'manga_doc_id': 'root/manga-fallback', 'manga_id': 'root/manga-alternate'},
      {'manga_doc_id': 'root/manga-only'},
      {'manga_id': 'root/legacy-only'},
      {'anime_doc_id': 'root/anime-only'},
      {},
      {'doc_ref': null, 'manga_doc_id': 'root/null-ref-manga',
        'anime_doc_id': 'root/null-ref-anime'},
      {'doc_ref': 'catalog/α'},
      {'doc_ref': 'catalog/%2F'},
    ];
    expect(cases, hasLength(29));

    // Mirror the old four *callers*, with their own nullable-field selection
    // and once-trimmed reference. The old terminal-segment oracle is isolated
    // above and never calls the production helper.
    String expectedId(FirestoreDocument doc, bool manga, bool favorite) {
      final fields = doc.fields;
      final rawReference = switch ((manga, favorite)) {
        (false, false) => fields['doc_ref'],
        (false, true) => fields['anime_doc_id'] ?? fields['doc_ref'],
        (true, false) => fields['doc_ref'] ?? fields['manga_doc_id'] ?? fields['manga_id'],
        (true, true) => fields['manga_doc_id'] ?? fields['doc_ref'] ?? fields['manga_id'],
      };
      final reference = rawReference?.toString().trim() ?? '';
      return reference.isEmpty ? doc.id : _legacyReferenceLastSegment(reference);
    }

    var requestedPages = 0;
    for (final (manga, favorite) in [
      (false, false), (false, true), (true, false), (true, true),
    ]) {
      final collection = '${favorite ? 'fav' : 'user'}_${manga ? 'manga' : 'anime'}';
      final path = 'users/profile-1/$collection';
      final docs = [for (var i = 0; i < cases.length; i++)
        _remote(path: '$path/fixture-$i', fields: {'type': 'watching', ...cases[i]}),
      ];
      firestore.collections[path] = docs;
      final expectedIds = <String>{
        for (final doc in docs) expectedId(doc, manga, favorite),
      }.toList(growable: false);
      expect(expectedIds.first, 'direct-id');
      expect(expectedIds.length, lessThan(docs.length));
      expect(expectedIds, containsAll(['tail', '/', '///', 'a/b', '%20',
        'bad%zz', '%FF', '☃', ' عربي 🧙 ', 'last?query=#fragment', 'plus+value']));
      expect(expectedIds, contains(favorite
          ? (manga ? 'manga-priority' : 'anime-priority')
          : 'primary-doc-ref'));
      expect(expectedIds, contains(favorite
          ? (manga ? 'manga-fallback' : 'anime-fallback')
          : 'fixture-21'));
      expect(expectedIds, isNot(contains('manga-other')));
      expect(expectedIds, isNot(contains('manga-alternate')));

      final category = favorite ? LibraryCategory.favorite : LibraryCategory.watching;
      final page = await service.fetchLibraryPage(category: category, manga: manga);
      requestedPages++;
      expect(firestore.pageRequests, hasLength(requestedPages));
      expect(firestore.pageRequests.last,
        (path: path, type: favorite ? null : 'watching', cursor: null));
      expect(firestore.libraryBatchRequests, hasLength(requestedPages));
      expect(firestore.libraryBatchRequests.last.manga, manga);
      expect(firestore.libraryBatchRequests.last.ids, expectedIds);
      expect(page.items, isEmpty);
      expect(page.incomplete, isTrue);
      expect(page.total, docs.length);
      expect(page.hasMore, isFalse);
      expect(page.nextCursor, isNull);
      final counts = storage.getCachedLibraryCounts(providerKey: 'native',
        accountKey: 'uid-1', mediaKindKey: manga ? 'manga' : 'anime');
      expect(counts[category.storageKey], docs.length);
    }
    expect(firestore.countRequests, 4);
    expect(firestore.detailRequests, isEmpty);
    expect(firestore.posterBatchRequests, isEmpty);
    expect(firestore.writes, isEmpty);
    expect(firestore.deletes, isEmpty);
    expect(storage.library, isEmpty);
    expect(storage.categories, isEmpty);
    expect(storage.favorites, isEmpty);
  });

  test('reopened native manga library projects ten locally resolved pages', () async {
    final root = await Directory.systemTemp.createTemp('native-manga-fallback-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    const rowCount = 1200;
    const remoteCount = 300;
    const pendingKey = 'animewitcher_account_pending_manga_library_deletes_v1';
    const countsKeyA = 'library_cached_counts_v1:native:uid-1:manga';
    const countsKeyB = 'library_cached_counts_v1:native:uid-2:manga';
    final ids = List<String>.generate(remoteCount, _fallbackMangaId);
    final pending = jsonEncode({
      Uri.encodeComponent(ids[0]): {
        'manga_id': ids[0],
        'owner_uid': 'uid-1',
        'keep_category': false,
      },
      Uri.encodeComponent(ids[31]): {
        'manga_id': ids[31],
        'owner_uid': 'uid-2',
        'keep_category': false,
      },
    });
    const aliasIndex = rowCount - 1;
    const aliasedRemoteIndex = 17;
    final rows = <String, Map<String, dynamic>>{
      for (var i = 0; i < rowCount; i++)
        'row-$i': {
          'url': i == aliasIndex
              ? 'https://legacy.fixture.invalid/archive//manga/${Uri.encodeComponent(ids[aliasedRemoteIndex])}/'
              : i < remoteCount
              ? _fallbackMangaUrl(i)
              : 'https://animewitcher.com/archive/Manga/unrelated-$i/',
          'title': 'Local manga $i',
          'posterUrl': 'https://img.fixture.invalid/$i.webp',
          'bannerUrl': 'https://img.fixture.invalid/$i-banner.webp',
          'description': 'Fixture synopsis $i',
          'type': 'manga',
          'catalogType': 'Manga',
          'provider': AnimeWitcherAccountService.animeWitcherProvider,
          'year': 2000 + i % 20,
          'isDubbed': i.isEven,
          'status': i.isEven ? 'ongoing' : 'completed',
          'category': i.isEven ? 'watching' : 'completed',
          'favorite': i.isEven,
          'updatedAt': i == aliasIndex ? 0 : i + 1,
          // A local card is only display metadata. The remote reference
          // determines the current shelf; don't reinterpret old owner fields.
          'animeWitcherSyncedUid': i.isEven ? 'uid-1' : 'uid-2',
        },
    };
    expect(ids.toSet(), hasLength(remoteCount));
    for (var i = 0; i < remoteCount; i++) {
      expect(_legacyMangaId(rows['row-$i']!['url'] as String), ids[i]);
    }
    expect(_legacyMangaId(rows['row-$aliasIndex']!['url'] as String),
        ids[aliasedRemoteIndex]);
    var library = await Hive.openBox<dynamic>('native_manga_fallback_library');
    var settings = await Hive.openBox<dynamic>('native_manga_fallback_settings');
    await library.putAll(rows);
    await settings.put(pendingKey, pending);
    await library.close();
    await settings.close();
    library = await Hive.openBox<dynamic>('native_manga_fallback_library');
    settings = await Hive.openBox<dynamic>('native_manga_fallback_settings');
    final storage = _HiveMangaFallbackStorage()
      ..debugBindLibraryBox(library)
      ..debugBindSettingsBox(settings);
    final firestore = _Firestore();
    const path = 'users/profile-1/user_manga';
    final documents = List<FirestoreDocument>.generate(remoteCount, (i) => _remote(
      path: '$path/remote-$i',
      fields: {
        'doc_ref': 'manga_list/${Uri.encodeComponent(ids[i])}',
        'type': 'watching',
      },
    ));
    firestore.collections[path] = documents;
    final service = await _signedInService(firestore, storage: storage);
    var hydrations = 0;
    storage.debugLibraryHydrate = () => hydrations++;
    final observed = <Map<String, dynamic>>[];
    final heldPages = <AnimeWitcherLibraryPage>[];
    AnimeWitcherLibraryCursor? cursor;

    // MANGA_FALLBACK_SEGMENTS_TRACE_BEGIN
    for (var pageIndex = 0; pageIndex < 10; pageIndex++) {
      final page = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
        manga: true,
        cursor: cursor,
      );
      final expectedIndices = [
        for (var i = pageIndex * 30; i < (pageIndex + 1) * 30; i++)
          if (i != 0) i == aliasedRemoteIndex ? aliasIndex : i,
      ];
      expect(page.items, hasLength(expectedIndices.length));
      expect(page.total, pageIndex == 0 ? remoteCount - 1 : remoteCount);
      expect(page.incomplete, isFalse);
      expect(page.hasMore, pageIndex < 9);
      if (page.hasMore) {
        expect(page.nextCursor!.loaded, (pageIndex + 1) * 30);
        expect(page.nextCursor!.document, same(documents[(pageIndex + 1) * 30 - 1]));
      }
      for (var i = 0; i < expectedIndices.length; i++) {
        final row = rows['row-${expectedIndices[i]}']!;
        final expected = MultimediaItem(
          title: row['title'] as String,
          url: row['url'] as String,
          posterUrl: row['posterUrl'] as String,
          bannerUrl: row['bannerUrl'] as String,
          description: row['description'] as String,
          contentType: MultimediaContentType.manga,
          catalogType: row['catalogType'] as String,
          provider: row['provider'] as String,
          year: row['year'] as int,
          isDubbed: row['isDubbed'] as bool,
          status: row['status'] == 'completed' ? ShowStatus.completed : ShowStatus.ongoing,
        );
        expect(page.items[i].toJson(), expected.toJson());
        observed.add(page.items[i].toJson());
      }
      heldPages.add(page);
      cursor = page.nextCursor;
    }
    // MANGA_FALLBACK_SEGMENTS_TRACE_END

    expect(hydrations, remoteCount - 1);
    expect(storage.countWrites, hasLength(1));
    await Future.wait(storage.countWrites);
    expect(settings.get(countsKeyA), jsonEncode({'watching': remoteCount - 1}));
    expect(settings.get(countsKeyB), isNull);
    expect(settings.get(pendingKey), pending);
    expect(library.toMap(), rows);
    expect(firestore.pageRequests, hasLength(10));
    for (var i = 0; i < 10; i++) {
      expect(firestore.pageRequests[i].path, path);
      expect(firestore.pageRequests[i].type, 'watching');
      expect(firestore.pageRequests[i].cursor, i == 0 ? isNull : same(documents[i * 30 - 1]));
    }
    expect(firestore.countRequests, 1);
    expect(firestore.queries, isEmpty);
    expect(firestore.libraryBatchRequests, isEmpty);
    expect(firestore.detailRequests, isEmpty);
    expect(firestore.posterBatchRequests, isEmpty);
    expect(firestore.writes, isEmpty);
    expect(firestore.deletes, isEmpty);
    debugPrint('MANGA_FALLBACK_SEGMENTS_WIRE rows=$rowCount pages=${heldPages.length} '
      'hydrations=$hydrations countWrites=${storage.countWrites.length} '
      'requests=${firestore.pageRequests.length} counts=${firestore.countRequests} '
      'details=${firestore.detailRequests.length} batches=${firestore.libraryBatchRequests.length} '
      'cardsSha=${_fallbackDigest(observed)} librarySha=${_fallbackDigest(library.toMap())} '
      'pendingSha=${_fallbackDigest(settings.get(pendingKey))} '
      'countsSha=${_fallbackDigest(settings.get(countsKeyA))}');

    // Direct changes must be visible without replacing the service. Already
    // displayed pages remain independent snapshots.
    final edited = {...rows['row-1']!, 'title': 'Edited local manga'};
    await library.put('row-1', edited);
    final updated = await service.fetchLibraryPage(
      category: LibraryCategory.watching, manga: true,
    );
    expect(updated.items.first.title, 'Edited local manga');
    expect(heldPages.first.items.first.title, 'Local manga 1');
    await Future.wait(storage.countWrites);
    await library.put('row-1', rows['row-1']!);
    final oldCursor = heldPages.first.nextCursor!;
    await service.signOut();
    await expectLater(service.fetchLibraryPage(
      category: LibraryCategory.watching, manga: true, cursor: oldCursor,
    ), throwsA(isA<AnimeWitcherAccountException>().having(
      (error) => error.code, 'code', 'not-signed-in',
    )));

    const pathB = 'users/profile-2/user_manga';
    firestore.collections[pathB] = [
      for (final i in [0, 31])
        _remote(path: '$pathB/remote-$i', fields: documents[i].fields),
    ];
    final serviceB = await _signedInService(
      firestore, storage: storage, uid: 'uid-2', profileId: 'profile-2',
    );
    await expectLater(serviceB.fetchLibraryPage(
      category: LibraryCategory.watching, manga: true, cursor: oldCursor,
    ), throwsArgumentError);
    final pageB = await serviceB.fetchLibraryPage(
      category: LibraryCategory.watching, manga: true,
    );
    expect(pageB.items.single.title, 'Local manga 0');
    expect(pageB.total, 1);
    expect(pageB.incomplete, isFalse);
    await Future.wait(storage.countWrites);
    expect(settings.get(countsKeyB), jsonEncode({'watching': 1}));
    expect(settings.get(countsKeyA), jsonEncode({'watching': remoteCount - 1}));
    expect(firestore.detailRequests, isEmpty);
    expect(firestore.writes, isEmpty);
    expect(firestore.deletes, isEmpty);
    await serviceB.signOut();
    await library.close();
    await settings.close();
    library = await Hive.openBox<dynamic>('native_manga_fallback_library');
    settings = await Hive.openBox<dynamic>('native_manga_fallback_settings');
    expect(library.toMap(), rows);
    expect(settings.get(pendingKey), pending);
    expect(settings.get(countsKeyA), jsonEncode({'watching': remoteCount - 1}));
    expect(settings.get(countsKeyB), jsonEncode({'watching': 1}));
  });

  test('manga progress deletion preserves the old decoded URL lenience and errors', () async {
    final firestore = _Firestore();
    final storage = _Storage();
    final service = await _signedInService(firestore, storage: storage);
    const key = 'animewitcher_account_pending_last_watched_manga_deletes_v1';
    final paths = <String>[
      '', '/', '///', 'manga', 'manga/', 'https://animewitcher.com',
      'https://[invalid/manga/book',
      'https://animewitcher.com/manga/%FF',
      'https://animewitcher.com/%FF/manga/book',
      'https://animewitcher.com/manga/%ZZ',
      'https://legacy.fixture.invalid/manga/book?query=/manga/other#fragment',
      'https://animewitcher.com/archive/manga/book/extra',
      'https://animewitcher.com/manga/%2F',
      'manga/book',
      ' //another.fixture.invalid/manga/book// ',
      for (final prefix in ['', '/', 'https://legacy.fixture.invalid/archive/'])
        for (final parent in ['manga', 'manga%2F', 'Manga', '%20manga', '%6Danga'])
          for (final raw in ['book', '%2520', '%20', 'a%2Fb', '%E5%AD%97', 'book%25'])
            '$prefix$parent//$raw///?q=x#tail',
    ];
    for (final url in paths) {
      String? id;
      Object? error;
      try {
        id = _legacyMangaId(url);
      } catch (caught) {
        error = caught;
      }
      final before = firestore.deletes.length;
      if (error != null) {
        final expectedType = error.runtimeType;
        await expectLater(service.removeLastWatchedManga(url),
          throwsA(predicate<Object>((caught) => caught.runtimeType == expectedType)),
          reason: url,
        );
        expect(firestore.deletes, hasLength(before));
      } else {
        await service.removeLastWatchedManga(url);
        if (id == null) {
          expect(firestore.deletes, hasLength(before), reason: url);
        } else {
          expect(firestore.deletes, hasLength(before + 1), reason: url);
          expect(firestore.deletes.last, 'users/profile-1/last_watched_manga/$id');
        }
      }
      expect(storage.getString(key), isNull, reason: url);
    }
    expect(firestore.deletes, isNotEmpty);
    expect(firestore.writes, isEmpty);
  });

  test('manga quick action fields and removal keep the literal document ID', () async {
    final firestore = _Firestore();
    final service = await _signedInService(firestore);
    const id = 'book%20name';
    const list = 'users/profile-1/user_manga';
    const favorites = 'users/profile-1/fav_manga';
    final manga = _manga().copyWith(
      url: 'https://animewitcher.com/manga/${Uri.encodeComponent(id)}',
      syncData: {'mangaId': id},
    );
    const membership = (category: LibraryCategory.watching, favorite: true);
    await service.saveLibraryField(manga, membership, changeFavorite: true);
    await service.saveLibraryField(manga, membership, changeFavorite: false);
    expect(firestore.writes.map((write) => write.path), [
      '$favorites/$id',
      '$list/$id',
    ]);
    expect(firestore.deletes, isEmpty);

    firestore.collections[list] = [
      _remote(
        path: '$list/$id',
        fields: {'doc_ref': 'manga_list/$id', 'type': 'watching'},
      ),
      _remote(
        path: '$list/book name',
        fields: {'doc_ref': 'manga_list/book name', 'type': 'watching'},
      ),
    ];
    await service.removeMangaLibraryItem(manga.url, keepFavorite: true);
    expect(firestore.deletes, isNotEmpty);
    expect(firestore.deletes, everyElement('$list/$id'));
    expect(firestore.collections[list]!.single.id, 'book name');
  });

  test('server-only manga removal stays hidden after restart and preserves favorites', () async {
    final storage = _Storage();
    final firestore = _Firestore();
    final manga = _manga();
    const list = 'users/profile-1/user_manga';
    const favorites = 'users/profile-1/fav_manga';
    firestore.collections[list] = [
      _remote(
        path: '$list/legacy',
        fields: {
          'doc_ref': 'manga_list/m1',
          'type': 'on_Hold',
          'name': manga.title,
          'image': manga.posterUrl,
        },
      ),
    ];
    firestore.collections[favorites] = [
      _remote(path: '$favorites/m1', fields: {'manga_doc_id': 'manga_list/m1'}),
    ];
    final account = await _signedInService(firestore, storage: storage);
    expect(await account.fetchMangaLibraryMembership(manga), (
      category: LibraryCategory.continueLater,
      favorite: true,
    ));

    firestore.failedCollection = list;
    await expectLater(
      account.removeMangaLibraryItem(manga.url, keepFavorite: true),
      throwsStateError,
    );
    final reopened = await _signedInService(firestore, storage: storage);
    expect(await reopened.fetchMangaLibraryMembership(manga), (
      category: null,
      favorite: true,
    ));
    final shelf = await reopened.fetchLibraryPage(
      category: LibraryCategory.continueLater,
      manga: true,
    );
    expect(shelf.items, isEmpty);
    expect(shelf.total, 0);

    firestore.failedCollection = null;
    await reopened.syncAll(includeLibrary: false);
    expect(firestore.collections[list], isEmpty);
    expect(firestore.collections[favorites], hasLength(1));
  });

  test('pending manga unfavorite keeps the reading list and retries the favorite removal', () async {
    final storage = _Storage();
    final firestore = _Firestore();
    final manga = _manga();
    const list = 'users/profile-1/user_manga';
    const favorites = 'users/profile-1/fav_manga';
    firestore.collections[list] = [
      _remote(path: '$list/m1', fields: {'type': 'watching'}),
    ];
    firestore.collections[favorites] = [
      _remote(path: '$favorites/m1', fields: {}),
    ];
    final account = await _signedInService(firestore, storage: storage);
    const desired = (category: LibraryCategory.watching, favorite: false);
    firestore.failedCollection = favorites;
    await expectLater(
      account.saveLibraryField(manga, desired, changeFavorite: true),
      throwsStateError,
    );

    final reopened = await _signedInService(firestore, storage: storage);
    expect(await reopened.fetchMangaLibraryMembership(manga), desired);
    firestore.failedCollection = null;
    await reopened.syncAll(includeLibrary: false);
    expect(firestore.collections[favorites], isEmpty);
    expect(firestore.collections[list], hasLength(1));
  });

  test('details edits write only the selected library field', () async {
    final firestore = _Firestore();
    final service = await _signedInService(firestore);
    final show = MultimediaItem(
      title: 'Show One',
      url: 'https://animewitcher.com/watch/show-1',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    );
    const membership = (
      category: LibraryCategory.continueLater,
      favorite: true,
    );
    await service.saveLibraryField(show, membership, changeFavorite: true);
    expect(firestore.writes.single.path, 'users/profile-1/fav_anime/show-1');
    expect(firestore.deletes, isEmpty);

    firestore.writes.clear();
    await service.saveLibraryField(show, membership, changeFavorite: false);
    final anime = firestore.writes.single;
    expect(anime.path, 'users/profile-1/user_anime/show-1');
    expect(
      FirestoreValueCodec.encode(anime.fields['doc_ref']),
      {'stringValue': 'anime_list/show-1'},
    );
    expect(anime.fields.containsKey('manga_id'), isFalse);
    expect(firestore.deletes, isEmpty);
  });

  test(
    'pending native list removal hides legacy rows and later deletes them',
    () async {
      final firestore = _Firestore();
      final storage = _Storage();
      final service = await _signedInService(firestore, storage: storage);
      const listPath = 'users/profile-1/user_anime';
      const favoritesPath = 'users/profile-1/fav_anime';
      const url = 'https://animewitcher.com/watch/show-1';
      const shelf = LibraryCategory.continueLater;
      final fields = {
        'doc_ref': 'anime_list/show-1',
        'name': 'Show One',
        'image': 'https://cdn.example/show-1.jpg',
        'type': 'on_Hold',
      };
      firestore.collections[listPath] = [
        _remote(path: '$listPath/legacy-row', fields: fields),
      ];
      firestore.collections[favoritesPath] = [
        _remote(path: '$favoritesPath/show-1', fields: fields),
      ];
      final before = await service.fetchLibraryPage(category: shelf);
      expect(before.items.single.url, url);

      firestore.failedCollection = listPath;
      await expectLater(
        service.removeLibraryItem(url, keepFavorite: true),
        throwsStateError,
      );
      final restored = await _signedInService(firestore, storage: storage);
      final pending = await restored.fetchLibraryPage(category: shelf);
      expect(pending.items, isEmpty);
      expect(pending.total, 0);
      expect(firestore.collections[listPath], hasLength(1));

      firestore.failedCollection = null;
      await restored.syncAll(includeLibrary: false);
      expect(firestore.deletes, contains('$listPath/legacy-row'));
      expect(firestore.collections[listPath], isEmpty);
      expect(firestore.collections[favoritesPath], hasLength(1));
    },
  );

  test(
    'saving after a failed list removal supersedes the pending delete',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);
      const listPath = 'users/profile-1/user_anime';
      final legacy = _remote(
        path: '$listPath/legacy-row',
        fields: {
          'doc_ref': 'anime_list/show-1',
          'name': 'Show One',
          'image': 'https://cdn.example/show-1.jpg',
          'type': 'on_Hold',
        },
      );
      firestore.collections[listPath] = [legacy];
      final page = await service.fetchLibraryPage(
        category: LibraryCategory.continueLater,
      );
      final show = page.items.single;
      firestore.failedCollection = listPath;
      await expectLater(
        service.removeLibraryItem(show.url, keepFavorite: true),
        throwsStateError,
      );

      firestore.failedCollection = null;
      await service.saveLibraryItem(show, LibraryCategory.planToWatch);
      final write = firestore.writes.single;
      firestore.collections[listPath]!.add(
        _remote(path: write.path, fields: write.fields),
      );
      await service.syncAll(includeLibrary: false);
      expect(firestore.collections[listPath]!.single.path, '$listPath/show-1');
    },
  );

  test('native library upgrades compact low-quality poster when HQ is on', () async {
    final firestore = _Firestore();
    final storage = _Storage()..highQualityPosters = true;
    const small = 'https://cdn.example/low-quality.jpg';
    const large = 'https://cdn.example/full-quality.jpg';
    firestore.collections['users/profile-1/user_anime'] = [
      _remote(
        path: 'users/profile-1/user_anime/show-1',
        fields: {
          'type': 'watching',
          'date': DateTime.utc(2026, 1, 1),
          'image': small,
          'animewitcher_item': {
            'title': 'Show One',
            'url': 'https://animewitcher.com/anime/show-1',
            'posterUrl': small,
            'type': 'anime',
          },
        },
      ),
    ];
    firestore.documents['anime_list/show-1'] = _remote(
      path: 'anime_list/show-1',
      fields: {
        'poster': {'large': large},
        'poster_uri': small,
      },
    );
    final service = await _signedInService(firestore, storage: storage);
    final result = await service.fetchLibraryPage(
      category: LibraryCategory.watching,
    );
    expect(result.items.single.posterUrl, large);
    expect(firestore.posterBatchRequests, [
      ['show-1'],
    ]);
    expect(
      firestore.detailRequests,
      isEmpty,
      reason:
          'Library poster quality must not trigger per-title full detail GETs',
    );
  });

  test('native library keeps compact poster with HQ disabled', () async {
    final firestore = _Firestore();
    final storage = _Storage()..highQualityPosters = false;
    const small = 'https://cdn.example/low-quality.jpg';
    firestore.collections['users/profile-1/user_anime'] = [
      _remote(
        path: 'users/profile-1/user_anime/show-1',
        fields: {
          'type': 'watching',
          'date': DateTime.utc(2026, 1, 1),
          'image': small,
          'animewitcher_item': {
            'title': 'Show One',
            'url': 'https://animewitcher.com/anime/show-1',
            'posterUrl': small,
            'type': 'anime',
          },
        },
      ),
    ];
    final service = await _signedInService(firestore, storage: storage);
    final result = await service.fetchLibraryPage(
      category: LibraryCategory.watching,
    );
    expect(result.items.single.posterUrl, small);
    expect(firestore.posterBatchRequests, isEmpty);
    expect(firestore.detailRequests, isEmpty);
  });

  test('native library does not query catalog when shelf already has a large poster', () async {
    final firestore = _Firestore();
    final storage = _Storage()..highQualityPosters = true;
    const small = 'https://cdn.example/low.jpg';
    const large = 'https://cdn.example/high.jpg';
    firestore.collections['users/profile-1/user_anime'] = [
      _remote(
        path: 'users/profile-1/user_anime/show-2',
        fields: {
          'type': 'watching',
          'date': DateTime.utc(2026, 1, 1),
          'image': small,
          'poster': {'large': large},
          'animewitcher_item': {
            'title': 'Show Two',
            'url': 'https://animewitcher.com/anime/show-2',
            'posterUrl': small,
            'type': 'anime',
          },
        },
      ),
    ];
    final service = await _signedInService(firestore, storage: storage);
    final page = await service.fetchLibraryPage(
      category: LibraryCategory.watching,
    );
    expect(page.items.single.posterUrl, large);
    expect(firestore.posterBatchRequests, isEmpty);
  });

  test('native library batches missing poster lookups and caches successful results', () async {
    final firestore = _Firestore();
    final storage = _Storage()..highQualityPosters = true;
    firestore.collections['users/profile-1/user_anime'] = [
      for (var i = 0; i < 3; i++)
        _remote(
          path: 'users/profile-1/user_anime/show-$i',
          fields: {
            'type': 'watching',
            'date': DateTime.utc(2026, 1, 1),
            'image': 'https://cdn.example/small-$i.jpg',
            'animewitcher_item': {
              'title': 'Show $i',
              'url': 'https://animewitcher.com/anime/show-$i',
              'posterUrl': 'https://cdn.example/small-$i.jpg',
              'type': 'anime',
            },
          },
        ),
    ];
    for (var i = 0; i < 3; i++) {
      firestore.documents['anime_list/show-$i'] = _remote(
        path: 'anime_list/show-$i',
        fields: {
          'poster': {'large': 'https://cdn.example/large-$i.jpg'},
        },
      );
    }
    final service = await _signedInService(firestore, storage: storage);
    for (var request = 0; request < 2; request++) {
      final page = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
      );
      expect(page.items.map((item) => item.posterUrl), [
        for (var i = 0; i < 3; i++) 'https://cdn.example/large-$i.jpg',
      ]);
    }
    expect(firestore.posterBatchRequests, hasLength(1));
    expect(firestore.posterBatchRequests.single, [
      'show-0',
      'show-1',
      'show-2',
    ]);
    expect(firestore.detailRequests, isEmpty);
  });

  test(
    'unavailable high-quality poster service keeps library thumbnails visible',
    () async {
      final firestore = _Firestore()..failPosterBatch = true;
      final storage = _Storage()..highQualityPosters = true;
      firestore.collections['users/profile-1/user_anime'] = [
        _remote(
          path: 'users/profile-1/user_anime/show-3',
          fields: {
            'type': 'watching',
            'date': DateTime.utc(2026, 1, 1),
            'image': 'https://cdn.example/small.jpg',
            'animewitcher_item': {
              'title': 'Show Three',
              'url': 'https://animewitcher.com/anime/show-3',
              'posterUrl': 'https://cdn.example/small.jpg',
              'type': 'anime',
            },
          },
        ),
      ];
      final service = await _signedInService(firestore, storage: storage);
      final page = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
      );
      expect(page.items.single.posterUrl, 'https://cdn.example/small.jpg');
      expect(firestore.detailRequests, isEmpty);
    },
  );

  test(
    'legacy library details are resolved in a single masked batchGet',
    () async {
      final firestore = _Firestore();
      firestore.collections['users/profile-1/user_anime'] = [
        for (var i = 0; i < 3; i++)
          _remote(
            path: 'users/profile-1/user_anime/a$i',
            fields: {'type': 'watching', 'date': DateTime.utc(2026, 1, 1)},
          ),
      ];
      for (var i = 0; i < 3; i++) {
        firestore.documents['anime_list/a$i'] = _remote(
          path: 'anime_list/a$i',
          fields: {
            'name': 'Anime $i',
            'poster': {'large': 'https://cdn.example/large-$i.jpg'},
          },
        );
      }
      final service = await _signedInService(firestore);
      final page = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
      );
      expect(firestore.libraryBatchRequests, hasLength(1));
      expect(firestore.libraryBatchRequests.single.manga, isFalse);
      expect(firestore.libraryBatchRequests.single.ids, ['a0', 'a1', 'a2']);
      expect(firestore.detailRequests, isEmpty);
      expect(firestore.posterBatchRequests, isEmpty);
      expect(page.items.map((item) => item.title), [
        'Anime 0',
        'Anime 1',
        'Anime 2',
      ]);
      expect(page.items.map((item) => item.posterUrl), [
        'https://cdn.example/large-0.jpg',
        'https://cdn.example/large-1.jpg',
        'https://cdn.example/large-2.jpg',
      ]);
      expect(page.total, 3);
      expect(page.hasMore, isFalse);
      expect(firestore.pageRequests, hasLength(1));
    },
  );

  test(
    'legacy library details fall back to concurrent GETs when batchGet fails',
    () async {
      final firestore = _Firestore()
        ..failLibraryBatch = true
        ..blockDetails = Completer<void>();
      firestore.collections['users/profile-1/user_anime'] = [
        for (var i = 0; i < 3; i++)
          _remote(
            path: 'users/profile-1/user_anime/a$i',
            fields: {'type': 'watching', 'date': DateTime.utc(2026, 1, 1)},
          ),
      ];
      for (var i = 0; i < 3; i++) {
        firestore.documents['anime_list/a$i'] = _remote(
          path: 'anime_list/a$i',
          fields: {'name': 'Anime $i', 'poster_uri': ''},
        );
      }
      final service = await _signedInService(firestore);
      final loading = service.fetchLibraryPage(
        category: LibraryCategory.watching,
      );
      try {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          firestore.detailRequests,
          hasLength(3),
          reason: 'Fallback starts all missing-detail tasks together',
        );
      } finally {
        firestore.blockDetails!.complete();
      }
      final page = await loading;
      expect(page.items.map((item) => item.title), [
        'Anime 0',
        'Anime 1',
        'Anime 2',
      ]);
      expect(page.total, 3);
      expect(page.hasMore, isFalse);
      expect(firestore.pageRequests, hasLength(1));
    },
  );

  test(
    'display page returns 30 shelf items and total without reconciliation',
    () async {
      final firestore = _Firestore();
      final storage = _Storage();
      final local = _manga();
      await storage.addToLibrary(
        local,
        category: 'completed',
        favorite: true,
        updatedAt: 10,
        syncedAccountUid: 'uid-1',
        syncedAt: 10,
      );
      firestore.collections['users/profile-1/user_manga'] = List.generate(
        65,
        (i) => _remote(
          path: 'users/profile-1/user_manga/m$i',
          fields: {
            'type': 'watching',
            'date': DateTime.utc(2026, 1, 1),
            'animewitcher_item': {
              'title': 'Manga $i',
              'url': 'https://animewitcher.com/manga/m$i',
              'posterUrl': '',
              'type': 'manga',
            },
          },
        ),
      );
      final service = await _signedInService(firestore, storage: storage);
      final first = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
        manga: true,
      );
      expect(first.items, hasLength(30));
      expect(first.total, 65);
      expect(first.hasMore, isTrue);
      final second = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
        manga: true,
        cursor: first.nextCursor,
      );
      expect(second.items, hasLength(30));
      expect(second.items.first.title, 'Manga 30');
      final last = await service.fetchLibraryPage(
        category: LibraryCategory.watching,
        manga: true,
        cursor: second.nextCursor,
      );
      expect(last.items, hasLength(5));
      expect(last.hasMore, isFalse);
      expect(firestore.pageRequests, hasLength(3));
      expect(firestore.queries, isEmpty);
      expect(firestore.writes, isEmpty);
      expect(firestore.deletes, isEmpty);
      expect(storage.library.keys, [local.url]);
      expect(storage.categories[local.url], 'completed');
      expect(storage.favorites[local.url], isTrue);
      await expectLater(
        service.fetchLibraryPage(
          category: LibraryCategory.completed,
          manga: true,
          cursor: first.nextCursor,
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'automatic sync uploads dirty library entries without snapshot reads',
    () async {
      final firestore = _Firestore();
      final storage = _Storage();
      await storage.addToLibrary(
        _manga(),
        category: 'watching',
        updatedAt: 20,
        syncedAccountUid: 'uid-1',
        syncedAt: 10,
      );
      final service = await _signedInService(firestore, storage: storage);
      await service.syncAll(includeLibrary: false);
      expect(firestore.queries, isEmpty);
      expect(
        firestore.writes.any((w) => w.path == 'users/profile-1/user_manga/m1'),
        isTrue,
      );
      expect(storage.library, hasLength(1));
    },
  );

  test(
    'syncAll records five successful stages with only safe fields',
    () async {
      final sink = InMemoryDownloadDiagnosticsV2();
      final service = await _signedInService(
        _Firestore(),
        diagnostics: AppDiagnostics(sink: sink),
      );

      await service.syncAll();

      expect(sink.transportEvents, hasLength(5));
      expect(
        sink.transportEvents.map((event) => event['status']),
        unorderedEquals([
          'animeLibrary',
          'mangaLibrary',
          'watchedEpisodes',
          'watchedManga',
          'continueWatching',
        ]),
      );
      for (final event in sink.transportEvents) {
        expect(event, {
          'event': 'native.sync.stage',
          'status': isA<String>(),
          'durationMs': isNonNegative,
          'result': true,
        });
      }
    },
  );

  test('syncAll identifies failed stage and preserves its error', () async {
    final sink = InMemoryDownloadDiagnosticsV2();
    final firestore = _Firestore()
      ..failedCollection = 'users/profile-1/chapters_watched';
    final service = await _signedInService(
      firestore,
      diagnostics: AppDiagnostics(sink: sink),
    );

    await expectLater(service.syncAll(), throwsA(same(firestore.stageError)));

    expect(sink.transportEvents, hasLength(5));
    final failed = sink.transportEvents.where(
      (event) => event['result'] == false,
    );
    expect(failed.single, {
      'event': 'native.sync.stage',
      'status': 'watchedManga',
      'durationMs': isNonNegative,
      'result': false,
    });
    expect(
      sink.transportEvents.where((event) => event['result'] == true),
      hasLength(4),
    );
    expect(sink.transportEvents.toString(), isNot(contains('private')));
    expect(sink.transportEvents.toString(), isNot(contains('uid-1')));
    expect(service.snapshot.lastSyncAt, isNull);
  });

  test(
    'opening Witcher anime library requests only native anime shelves',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);

      await service.refreshLibraryForDisplay();

      expect(firestore.queries, [
        'users/profile-1/fav_anime',
        'users/profile-1/user_anime',
      ]);
      expect(firestore.writes, isEmpty);
    },
  );

  test(
    'opening Witcher manga library does not synchronize unrelated account data',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);

      await service.refreshLibraryForDisplay(manga: true);

      expect(firestore.queries, [
        'users/profile-1/fav_manga',
        'users/profile-1/user_manga',
      ]);
      expect(firestore.writes, isEmpty);
    },
  );

  test(
    'repeated Witcher shelf requests coalesce onto one cloud read',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);
      await Future.wait([
        service.refreshLibraryForDisplay(),
        service.refreshLibraryForDisplay(),
      ]);
      expect(firestore.queries, [
        'users/profile-1/fav_anime',
        'users/profile-1/user_anime',
      ]);
    },
  );

  test(
    'Witcher library cache stays intact when the network is offline',
    () async {
      final firestore = _Firestore()..offline = true;
      final storage = _Storage();
      final cached = _manga();
      await storage.addToLibrary(
        cached,
        category: LibraryCategory.watching.storageKey,
      );
      final service = await _signedInService(firestore, storage: storage);
      await expectLater(
        service.refreshLibraryForDisplay(manga: true),
        throwsStateError,
      );
      expect(storage.library[cached.url], cached);
      expect(
        storage.categories[cached.url],
        LibraryCategory.watching.storageKey,
      );
    },
  );
  test(
    'manga list writes the legacy ID and string path without changing the status',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);

      await service.saveMangaLibraryItem(
        _manga(),
        LibraryCategory.watching,
        favorite: false,
      );

      final listWrite = firestore.writes.singleWhere(
        (write) => write.path == 'users/profile-1/user_manga/m1',
      );
      expect(listWrite.fields['type'], 'watching');
      expect(listWrite.fields['views'], 0);
      expect(listWrite.fields['manga_id'], 'm1');
      expect(listWrite.fields['doc_ref'], 'manga_list/m1');
      expect(listWrite.serverTimestampFields, <String>{'date'});
      expect(
        firestore.writes.any((write) => write.path.contains('user_anime')),
        isFalse,
      );
    },
  );

  test(
    'same-category manga repair patches only legacy identity fields and never recreates a row',
    () async {
      const row = 'users/profile-1/user_manga/m1';
      final originalDate = DateTime.utc(2025, 6, 15);
      final old = <String, dynamic>{
        'doc_ref': const FirestoreReference('manga_list/m1'),
        'type': 'watching',
        'date': originalDate,
        'views': 87,
        'retained': 'unrelated metadata',
      };
      final merged = FirestoreValueCodec.encodeFields(old);
      expect(merged['doc_ref'], contains('referenceValue'));

      final requests = <RequestOptions>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              // No request continues to any socket. Accept either shape so
              // the stock full write can fail the narrow repair assertion.
              final path = options.uri.path;
              final isPatch =
                  options.method == 'PATCH' && path.endsWith('/documents/$row');
              final isCommit =
                  options.method == 'POST' && path.endsWith('/documents:commit');
              if (!isPatch && !isCommit) {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    message: 'Unexpected request in the synthetic repair fixture',
                  ),
                );
                return;
              }
              requests.add(options);
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: <String, dynamic>{},
                ),
              );
            },
          ),
        );
      final firestore = _Firestore(
        wireEncoder: FirestoreRestClient(dio: dio),
      );
      firestore.documents[row] = _remote(path: row, fields: old);
      firestore.collections['users/profile-1/user_manga'] = [
        firestore.documents[row]!,
      ];
      final storage = _Storage();
      final item = _manga();
      await storage.addToLibrary(
        item,
        category: 'watching',
        favorite: true,
        updatedAt: 1234,
        syncedAt: 2345,
      );
      final service = await _signedInService(firestore, storage: storage);
      final repository = LibraryRepository(storage, service);

      // Manga Details passes the selected category and existing membership.
      Future<void> saveSameCategory() async {
        await repository.addToLibrary(
          item,
          category: LibraryCategory.watching,
          membership: (category: LibraryCategory.watching, favorite: true),
        );
        // Wait for a queued writer from the stock implementation as well.
        await service.fetchMangaLibraryMembership(item);
      }

      await saveSameCategory();
      final request = requests.single;
      expect(request.method, 'PATCH');
      expect(request.uri.path, endsWith('/documents/$row'));
      expect(request.queryParameters['currentDocument.exists'], isTrue);
      final mask = request.queryParameters['updateMask.fieldPaths'] as List;
      expect(mask, ['doc_ref', 'manga_id']);
      final fields = (request.data as Map)['fields'] as Map;
      expect(fields.keys, unorderedEquals(mask));

      // Simulate that one merge against an already incompatible record.
      for (final field in mask.cast<String>()) {
        merged[field] = fields[field];
      }
      expect(merged['doc_ref'], {'stringValue': 'manga_list/m1'});
      expect(merged['manga_id'], {'stringValue': 'm1'});
      for (final key in ['type', 'date', 'views', 'retained']) {
        expect(merged[key], FirestoreValueCodec.encode(old[key]));
      }
      expect(storage.getLibraryItemUpdatedAt(item.url), 1234);
      expect(storage.getLibraryItemSyncedAt(item.url), 2345);
      expect(storage.isLibraryItemFavorite(item.url), isTrue);
      expect(storage.getLibraryItemCategory(item.url), 'watching');
      expect(firestore.deletes, isEmpty);
      expect(firestore.writes, isEmpty);

      // A stale sheet must not update a row moved to a different list,
      // or recreate one removed by another session.
      requests.clear();
      firestore.documents[row] = _remote(
        path: row,
        fields: {...old, 'type': 'pin'},
      );
      await saveSameCategory();
      expect(requests, isEmpty);
      firestore.documents.remove(row);
      await saveSameCategory();
      expect(requests, isEmpty);
      expect(firestore.deletes, isEmpty);
      expect(firestore.writes, isEmpty);
    },
  );

  test(
    'manga favorite write uses fav_manga and manga_doc_id reference',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);

      await service.saveMangaLibraryItem(
        _manga(),
        LibraryCategory.planToWatch,
        favorite: true,
      );

      final favorite = firestore.writes.singleWhere(
        (write) => write.path == 'users/profile-1/fav_manga/m1',
      );
      expect(favorite.fields['views'], 0);
      expect(favorite.fields.containsKey('manga_id'), isFalse);
      final reference = favorite.fields['manga_doc_id'];
      expect(reference, isA<FirestoreReference>());
      expect((reference as FirestoreReference).path, 'manga_list/m1');
      expect(FirestoreValueCodec.encode(reference), contains('referenceValue'));
      expect(favorite.serverTimestampFields, <String>{'date'});
      expect(
        firestore.writes.any((write) => write.path.contains('fav_anime')),
        isFalse,
      );
    },
  );

  test('removing manga deletes both official manga documents only', () async {
    final firestore = _Firestore();
    final service = await _signedInService(firestore);

    await service.removeMangaLibraryItem(_manga().url);

    expect(
      firestore.deletes,
      containsAll(<String>[
        'users/profile-1/user_manga/m1',
        'users/profile-1/fav_manga/m1',
      ]),
    );
    expect(
      firestore.deletes.any(
        (path) => path.contains('user_anime') || path.contains('fav_anime'),
      ),
      isFalse,
    );
  });

  test(
    'manga library round-trips from cloud across relaunch and remote delete',
    () async {
      final firestore = _Firestore();
      final storage = _Storage();
      final remoteDate = DateTime.utc(2026, 9, 20, 12);
      firestore.collections['users/profile-1/user_manga'] = <FirestoreDocument>[
        _remote(
          path: 'users/profile-1/user_manga/m1',
          fields: <String, dynamic>{
            'doc_ref': 'manga_list/m1',
            'type': 'watching',
            'views': 0,
            'date': remoteDate,
          },
        ),
      ];
      firestore.collections['users/profile-1/fav_manga'] = <FirestoreDocument>[
        _remote(
          path: 'users/profile-1/fav_manga/m1',
          fields: <String, dynamic>{
            'manga_doc_id': 'manga_list/m1',
            'views': 0,
            'date': remoteDate,
          },
        ),
      ];
      firestore.documents['manga_list/m1'] = _remote(
        path: 'manga_list/m1',
        fields: <String, dynamic>{
          'name': 'Manga One',
          'type': 'مانهوا',
          'poster_uri': 'https://img.example/m1.webp',
          'story': 'Story',
        },
      );

      var service = await _signedInService(firestore, storage: storage);
      await service.syncAll();

      var manga = storage.library.values.single;
      expect(manga.contentType, MultimediaContentType.manga);
      expect(manga.title, 'Manga One');
      expect(
        storage.categories[manga.url],
        LibraryCategory.watching.storageKey,
      );
      expect(storage.favorites[manga.url], isTrue);
      expect(storage.syncedUid[manga.url], 'uid-1');

      service = await _signedInService(firestore, storage: storage);
      await service.syncAll();
      expect(storage.library.values.single.title, 'Manga One');

      firestore.collections['users/profile-1/user_manga'] =
          const <FirestoreDocument>[];
      firestore.collections['users/profile-1/fav_manga'] =
          const <FirestoreDocument>[];

      service = await _signedInService(firestore, storage: storage);
      await service.syncAll();
      expect(storage.library, isEmpty);
    },
  );
  test(
    'manga read selection uses APK chapters_watched array contract',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);

      await service.setMangaChaptersWatched(
        mangaId: 'm1',
        chapterIds: const <String>['5', '6'],
        watched: true,
      );

      final transform = firestore.arrayTransforms.single;
      expect(transform.path, 'users/profile-1/chapters_watched/m1');
      expect(transform.field, 'chapters_watched');
      expect(transform.values, <String>['5', '6']);
      expect(transform.append, isTrue);
      expect(transform.baseFields['user_id'], 'profile-1');
      expect(transform.baseFields['last_chapter_watched_id'], '6');
      expect(service.isMangaChapterWatchedCached('m1', '5'), isTrue);
      expect(service.isMangaChapterWatchedCached('m1', '6'), isTrue);
    },
  );

  test(
    'manga unread selection removes chapters without extra field writes',
    () async {
      final firestore = _Firestore();
      final service = await _signedInService(firestore);

      await service.setMangaChaptersWatched(
        mangaId: 'm1',
        chapterIds: const <String>['5', '6'],
        watched: false,
      );

      final transform = firestore.arrayTransforms.single;
      expect(transform.path, 'users/profile-1/chapters_watched/m1');
      expect(transform.field, 'chapters_watched');
      expect(transform.values, <String>['5', '6']);
      expect(transform.append, isFalse);
      expect(transform.baseFields, isEmpty);
    },
  );

  test('syncAll loads APK chapters_watched state for manga', () async {
    final firestore = _Firestore();
    firestore.collections['users/profile-1/chapters_watched'] =
        <FirestoreDocument>[
          _remote(
            path: 'users/profile-1/chapters_watched/m1',
            fields: <String, dynamic>{
              'chapters_watched': <String>['12', '13'],
              'last_chapter_watched_id': '13',
              'user_id': 'profile-1',
            },
          ),
        ];
    final service = await _signedInService(firestore);

    await service.syncAll();

    expect(service.isMangaChapterWatchedCached('m1', '12'), isTrue);
    expect(service.isMangaChapterWatchedCached('m1', '13'), isTrue);
    expect(service.isMangaChapterWatchedCached('m1', '14'), isFalse);
  });

  test(
    'reader watched writes queue durably, submit in order and retry failure',
    () async {
      const pending = 'animewitcher_account_pending_manga_watched_v1';
      final storage = _Storage();
      final gate = Completer<void>();
      final firestore = _Firestore()..blockArrayTransforms = gate;
      final service = await _signedInService(firestore, storage: storage);

      Future<void> queue(String id) => service
          .setMangaChaptersWatched(
            mangaId: 'm1',
            chapterIds: [id],
            watched: true,
            waitForRemoteAck: false,
          )
          .timeout(const Duration(seconds: 2));
      List<Map<String, dynamic>> outbox() =>
          (jsonDecode(storage.getString(pending)!) as Map<String, dynamic>)
              .values
              .cast<Map<String, dynamic>>()
              .toList();
      List<String> sent() => firestore.arrayTransforms
          .map((write) => write.values.single as String)
          .toList();

      try {
        await queue('a');
        await queue('b');
        // Both calls returned after durable enqueue; neither can overtake a.
        expect(gate.isCompleted, isFalse);
        expect(sent(), ['a']);
        expect(service.isMangaChapterWatchedCached('m1', 'a'), isTrue);
        expect(service.isMangaChapterWatchedCached('m1', 'b'), isTrue);
        final before = outbox();
        expect(before.map((mutation) => mutation['chapter_ids']), [
          ['a'],
          ['b'],
        ]);
        expect(before.map((mutation) => mutation['owner_uid']), [
          'uid-1',
          'uid-1',
        ]);
        expect(
          before.map((mutation) => mutation['revision']).toSet(),
          hasLength(2),
        );

        firestore.blockArrayTransforms = null;
        gate.completeError(StateError('offline ACK unavailable'));
        await Future<void>.delayed(Duration.zero);
        expect(sent(), ['a', 'b']);
        expect(outbox(), [before.first]);

        await service.syncAll(includeLibrary: false);
        expect(sent(), ['a', 'b', 'a']);
        expect(storage.getString(pending), isNull);
      } finally {
        if (!gate.isCompleted) gate.complete();
      }
    },
  );

  test(
    'manga read cache updates optimistically while cloud is offline',
    () async {
      final firestore = _Firestore()..failArrayTransforms = true;
      final service = await _signedInService(firestore);

      await expectLater(
        service.setMangaChaptersWatched(
          mangaId: 'm1',
          chapterIds: const <String>['7'],
          watched: true,
        ),
        throwsStateError,
      );

      expect(service.isMangaChapterWatchedCached('m1', '7'), isTrue);
    },
  );

  test('fetchLibraryPage resolves official v1.4.9 embedded anime and manga fields without detail GETs and caches counts', () async {
    final firestore = _Firestore();
    final storage = _Storage();
    final remoteDate = DateTime.utc(2026, 10, 1, 12);
    firestore.collections['users/profile-1/user_anime'] = <FirestoreDocument>[
      _remote(
        path: 'users/profile-1/user_anime/a1',
        fields: <String, dynamic>{
          'doc_ref': 'anime_list/a1',
          'name': 'Bleach TYBW',
          'image': 'https://img.example/a1.webp',
          'anime_type': 'TV',
          'year': 2022,
          'type': 'completed',
          'views': 0,
          'date': remoteDate,
        },
      ),
    ];
    firestore.collections['users/profile-1/user_manga'] = <FirestoreDocument>[
      _remote(
        path: 'users/profile-1/user_manga/m1',
        fields: <String, dynamic>{
          'doc_ref': 'manga_list/m1',
          'name': 'Solo Leveling',
          'image': 'https://img.example/m1.webp',
          'manga_type': 'مانهوا',
          'type': 'watching',
          'views': 0,
          'date': remoteDate,
        },
      ),
    ];

    final service = await _signedInService(firestore, storage: storage);
    firestore.detailRequests.clear();

    final animePage = await service.fetchLibraryPage(
      category: LibraryCategory.completed,
      manga: false,
    );
    final mangaPage = await service.fetchLibraryPage(
      category: LibraryCategory.watching,
      manga: true,
    );

    expect(firestore.detailRequests, isEmpty);
    expect(animePage.items.single.title, 'Bleach TYBW');
    expect(animePage.items.single.posterUrl, 'https://img.example/a1.webp');
    expect(animePage.items.single.year, 2022);
    expect(mangaPage.items.single.title, 'Solo Leveling');
    expect(mangaPage.items.single.posterUrl, 'https://img.example/m1.webp');
    expect(
      storage.getCachedLibraryCounts(
        providerKey: 'native',
        accountKey: 'uid-1',
        mediaKindKey: 'anime',
      )['completed'],
      1,
    );
    expect(
      storage.getCachedLibraryCounts(
        providerKey: 'native',
        accountKey: 'uid-1',
        mediaKindKey: 'manga',
      )['watching'],
      1,
    );
  });

  test(
    'fetchLibraryPage and fetchLibraryCounts wait for in-flight library writes',
    () async {
      final firestore = _Firestore();
      final storage = _Storage();
      final service = await _signedInService(firestore, storage: storage);
      final show = MultimediaItem(
        title: 'Dekisokonai',
        url: 'https://animewitcher.com/watch/show-99',
        posterUrl: 'https://img.example/show-99.webp',
        contentType: MultimediaContentType.anime,
      );
      firestore.collections['users/profile-1/user_anime'] = <FirestoreDocument>[
        _remote(
          path: 'users/profile-1/user_anime/show-99',
          fields: <String, dynamic>{
            'doc_ref': 'anime_list/show-99',
            'name': 'Dekisokonai',
            'image': 'https://img.example/show-99.webp',
            'anime_type': 'TV',
            'type': 'pin',
            'views': 0,
            'date': DateTime.utc(2026, 10, 1, 12),
          },
        ),
      ];

      firestore.blockWrites = Completer<void>();
      final writeFuture = service.saveLibraryItem(
        show,
        LibraryCategory.notInterested,
      );
      await Future<void>.delayed(Duration.zero);

      final pageFuture = service.fetchLibraryPage(
        category: LibraryCategory.notInterested,
      );
      final countsFuture = service.fetchLibraryCounts();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Before the write completes, reads must not query Firestore yet.
      expect(firestore.pageRequests, isEmpty);
      expect(firestore.countRequests, 0);

      // Update mock collection to reflect the write as it lands.
      firestore.collections['users/profile-1/user_anime'] = <FirestoreDocument>[
        _remote(
          path: 'users/profile-1/user_anime/show-99',
          fields: <String, dynamic>{
            'doc_ref': 'anime_list/show-99',
            'name': 'Dekisokonai',
            'image': 'https://img.example/show-99.webp',
            'anime_type': 'TV',
            'type': 'no_watching',
            'views': 0,
            'date': DateTime.utc(2026, 10, 2, 12),
          },
        ),
      ];
      firestore.blockWrites!.complete();

      await writeFuture;
      final page = await pageFuture;
      final counts = await countsFuture;

      expect(page.total, 1);
      expect(page.items.single.title, 'Dekisokonai');
      expect(counts[LibraryCategory.planToWatch], 0);
      expect(counts[LibraryCategory.notInterested], 1);
    },
  );
}
