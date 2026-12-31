import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';

import '../../features/library/domain/custom_library_list.dart';
import '../domain/entity/multimedia_item.dart';
import '../extensions/providers/animewitcher_manga_mapping.dart';
import '../services/app_diagnostics.dart';
import '../storage/library_category.dart';
import '../storage/secure_token_storage.dart';
import '../storage/storage_service.dart';
import '../utils/artwork_host_fallback.dart';
import '../utils/digit_normalization.dart';
import '../utils/episode_label.dart';
import 'animewitcher_account_config.dart';
import 'animewitcher_account_models.dart';
import 'animewitcher_account_payload.dart';
import 'animewitcher_character_models.dart';
import 'animewitcher_comment_models.dart';
import 'animewitcher_discussion_report.dart';
import 'animewitcher_episode_rating.dart';
import 'animewitcher_notification_models.dart';
import 'animewitcher_profile_document_id.dart';
import 'animewitcher_sync_conflict.dart';
import 'animewitcher_sync_ids.dart';
import 'animewitcher_title_report.dart';
import 'firebase_auth_rest_client.dart';
import 'firebase_functions_rest_client.dart';
import 'firebase_storage_rest_client.dart';
import 'firestore_rest_client.dart';

part 'animewitcher_public_profile.dart';

/// Opaque, account- and shelf-bound position in a remote library.
class AnimeWitcherLibraryCursor {
  const AnimeWitcherLibraryCursor._(
    this.document,
    this.uid,
    this.profileId,
    this.generation,
    this.category,
    this.manga,
    this.total,
    this.loaded,
    this.totalIsConfirmed,
  );
  final FirestoreDocument document;
  final String uid;
  final String profileId;
  final int generation;
  final LibraryCategory category;
  final bool manga;
  final int total;
  final int loaded;
  final bool totalIsConfirmed;
}

class AnimeWitcherLibraryPage {
  const AnimeWitcherLibraryPage({
    required this.items,
    required this.total,
    required this.nextCursor,
    this.incomplete = false,
  });
  final List<MultimediaItem> items;
  final int total;
  final AnimeWitcherLibraryCursor? nextCursor;
  final bool incomplete;
  bool get hasMore => nextCursor != null;
}

typedef _AnimeMembershipOwner = ({
  String uid,
  String documentId,
  int generation,
});
typedef _AnimeMembershipKey = ({_AnimeMembershipOwner owner, String id});

/// The list answer can be known while the independent favorite read is pending.
/// A record with a null category is confirmed absence, not an unknown answer.
typedef AnimeLibraryCategoryAnswer = ({LibraryCategory? category});
typedef AnimeLibraryRead = ({
  Future<AnimeLibraryCategoryAnswer?> category,
  Future<LibraryMembership?> membership,
});
typedef AnimePageRead = ({
  Future<Map<String, dynamic>?> catalog,
  Future<AnimeLibraryCategoryAnswer?> category,
  Future<LibraryMembership?> membership,
});

class AnimeWitcherAccountService {
  AnimeWitcherAccountService({
    required StorageService storage,
    required SecureTokenStorage secureStorage,
    FirebaseAuthRestClient? auth,
    FirestoreRestClient? firestore,
    FirebaseStorageRestClient? cloudStorage,
    FirebaseFunctionsRestClient? functions,
    AppDiagnostics? diagnostics,
    JsonDecoder pendingWatchedDecoder = const JsonDecoder(),
  }) : _storage = storage,
       _secureStorage = secureStorage,
       _auth = auth ?? FirebaseAuthRestClient(),
       _firestore = firestore ?? FirestoreRestClient(),
       _cloudStorage = cloudStorage ?? FirebaseStorageRestClient(),
       _functions = functions ?? FirebaseFunctionsRestClient(),
       _diagnostics = diagnostics ?? appDiagnostics,
       _pendingWatchedDecoder = pendingWatchedDecoder;

  static const String _sessionKey = 'animewitcher_account_session_v1';
  static const String _profileKey = 'animewitcher_account_profile_v1';
  static const String _legacyLastSyncKey = 'animewitcher_account_last_sync_v1';
  static const String _pendingWatchedKey =
      'animewitcher_account_pending_watched_v1';
  static const String _pendingLibraryDeletesKey =
      'animewitcher_account_pending_library_deletes_v1';
  static const String _pendingMangaLibraryDeletesKey =
      'animewitcher_account_pending_manga_library_deletes_v1';
  static const String _pendingMangaWatchedKey =
      'animewitcher_account_pending_manga_watched_v1';
  static const String _pendingContinueDeletesKey =
      'animewitcher_account_pending_continue_deletes_v1';
  static const String _pendingLastWatchedDeletesKey =
      'animewitcher_account_pending_last_watched_deletes_v1';
  static const String _pendingLastWatchedMangaDeletesKey =
      'animewitcher_account_pending_last_watched_manga_deletes_v1';
  static const String animeWitcherProvider = 'com.fares669.animewitcher.native';

  final StorageService _storage;
  final SecureTokenStorage _secureStorage;
  final FirebaseAuthRestClient _auth;
  final FirestoreRestClient _firestore;
  final FirebaseStorageRestClient _cloudStorage;
  final FirebaseFunctionsRestClient _functions;
  final AppDiagnostics _diagnostics;
  final JsonDecoder _pendingWatchedDecoder;
  static const _maxPendingWatchedRows = 2048;
  static const _maxPendingWatchedRawLength = 1024 * 1024;
  ({_AnimeMembershipOwner owner, String raw, Set<String> ids})?
      _pendingWatchedProjection;
  AnimeWitcherSession? _session;
  AnimeWitcherProfile? _profile;
  DateTime? _lastSyncAt;
  int _sessionGeneration = 0;
  ({int generation, Future<AnimeWitcherSession> operation})? _refreshInFlight;
  Future<void>? _syncInFlight;
  final Map<String, Future<void>> _displayLibraryInFlight = {};
  DateTime? _lastVerificationEmailSentAt;

  final Map<String, Set<String>> _watchedEpisodeCache = <String, Set<String>>{};
  final Map<String, Set<String>> _watchedMangaChapterCache =
      <String, Set<String>>{};
  final Set<String> _loadedWatchedManga = <String>{};
  final Map<String, Future<void>> _mangaWatchedWriteQueues =
      <String, Future<void>>{};
  final Set<String> _ownedProfileDocumentIds = <String>{};
  final Set<String> _allEpisodesWatchedAnime = <String>{};
  final Set<String> _loadedWatchedAnime = <String>{};
  final Map<String, int> _stopTimeCache = <String, int>{};
  final Map<String, Future<void>> _watchedWriteQueues =
      <String, Future<void>>{};
  final Map<String, Future<void>> _progressWriteQueues =
      <String, Future<void>>{};
  final Map<String, Future<void>> _libraryWriteQueues =
      <String, Future<void>>{};
  final _animeMembershipValues =
      <_AnimeMembershipKey, ({LibraryMembership value, DateTime expiresAt})>{};
  final _animeMembershipReads = <_AnimeMembershipKey, AnimeLibraryRead>{};
  final _animePageReads = <_AnimeMembershipKey, AnimePageRead>{};
  final _animeLibraryRevision = ValueNotifier<int>(0);
  String? _lastAnimeLibraryChangedId;
  final Map<String, MultimediaItem> _resolvedAnimeCache =
      <String, MultimediaItem>{};
  final Map<String, String?> _libraryLargePosterCache = <String, String?>{};
  final Map<String, MultimediaItem> _resolvedMangaCache =
      <String, MultimediaItem>{};
  Future<void> _pendingStorageWrite = Future<void>.value();
  int _mutationSerial = 0;

  AnimeWitcherAccountSnapshot get snapshot =>
      AnimeWitcherAccountSnapshot(profile: _profile, lastSyncAt: _lastSyncAt);

  bool get isSignedIn => _session != null && _profile != null;

  /// Read after cached restore. A session without a cached profile still
  /// needs verification and can recover its profile on this launch.
  bool get hasRestorableSession => _session != null;

  String? get accountUid => _profile?.uid;

  _AnimeMembershipOwner? get _animeMembershipOwner {
    final profile = _profile;
    if (profile == null || _session?.uid != profile.uid) return null;
    return (
      uid: profile.uid,
      documentId: profile.documentId,
      generation: _sessionGeneration,
    );
  }

  /// Changes with the native profile document or sign-in session, not a token refresh.
  Object? get animeLibrarySessionIdentity => _animeMembershipOwner;

  /// Notifies listeners when a native anime list/favorite write starts or settles.
  ValueListenable<int> get animeLibraryRevision => _animeLibraryRevision;
  String? get lastAnimeLibraryChangedId => _lastAnimeLibraryChangedId;

  /// Whether [comment] belongs to the active AnimeWitcher account.
  ///
  /// Some legacy AnimeWitcher accounts have duplicate `users` documents for
  /// the same Firebase UID. The official client warns about that condition,
  /// but comments keep the concrete user document ID that created them. Keep
  /// all verified aliases so those comments remain manageable.
  bool ownsComment(AnimeWitcherComment comment) {
    if (_session == null || _profile == null || comment.userId.isEmpty) {
      return false;
    }
    return comment.userId == _profile!.documentId ||
        _ownedProfileDocumentIds.contains(comment.userId);
  }

  /// Match the native profile document ID, including verified legacy aliases.
  /// A name, email or Firebase Auth UID is not a profile lookup key.
  bool ownsProfileDocument(String documentId) =>
      _animeMembershipOwner != null &&
      isAnimeWitcherProfileDocumentId(documentId) &&
      (_profile!.documentId == documentId ||
          _ownedProfileDocumentIds.contains(documentId));

  /// Read the original app's public profile projection without exposing the
  /// account document or combining records by a guessed identity.
  Future<AnimeWitcherPublicProfile?> loadPublicProfile(String documentId) async {
    _checkPublicProfileId(documentId);
    final viewer = _animeMembershipOwner;
    try {
      return await _publicProfileRequest(
        (token, check) => _readPublicProfile(documentId, token, check),
      );
    } on AnimeWitcherAccountException {
      final owner = _profile;
      // An offline owner may still open their own page from cached profile
      // fields. Never fall back to a previously seen visitor's details.
      if (viewer != null &&
          viewer == _animeMembershipOwner &&
          owner?.documentId == documentId) {
        return AnimeWitcherPublicProfile.fromCachedOwner(owner!);
      }
      rethrow;
    }
  }

  Future<AnimeWitcherPublicFavoritesPage> loadPublicProfileFavorites(
    String documentId, {
    FirestoreDocument? cursor,
  }) async {
    _checkPublicProfileId(documentId);
    const pageSize = 12;
    final collection = 'users/$documentId/fav_anime';
    bool matchesCollection(FirestoreDocument row) =>
        _publicProfileCatalogSegment(row.id) &&
        row.path == '$collection/${row.id}';
    if (cursor != null && !matchesCollection(cursor)) {
      throw ArgumentError('Favorites cursor belongs to another profile.');
    }
    return _publicProfileSectionRequest((token, check) async {
      await _requirePublicProfileSection(
        documentId,
        token,
        check,
        (profile) => profile.showFavorites,
      );
      final rows = await _firestore.queryPublicProfileFavorites(
        collection,
        token,
        startAfter: cursor,
        limit: pageSize,
      );
      check();
      if (rows.any((row) => !matchesCollection(row))) {
        throw const FormatException('Unexpected public favorites collection');
      }
      final ids = <String>{
        for (final row in rows)
          if (_publicProfileFavoriteId(row) case final String id) id,
      };
      final items = <MultimediaItem>[];
      if (ids.isNotEmpty) {
        final catalog = await _firestore.batchGetPublicProfileCatalog(
          [for (final id in ids) 'anime_list/$id'],
          token,
        );
        check();
        final hideEcchi = _profile?.privacySettings.hideEcchiAnime == true;
        for (final id in ids) {
          final raw = catalog['anime_list/$id'];
          if (raw == null) continue;
          final fields = FirestoreValueCodec.decodeFields(raw)
            ..remove('animewitcher_item');
          if (hideEcchi && _publicProfileHasEcchiTag(fields['tags'])) continue;
          final mapped = _animeItemFromCatalogFields(fields, id);
          if (mapped == null) continue;
          // Only catalog rows may supply poster metadata. Always link to the
          // validated anime document, never to a favorite row's copied URL.
          items.add(
            mapped.copyWith(
              url: AnimeWitcherSyncIds.mainUrl(id),
              posterUrl: _publicProfileImageUrl(mapped.posterUrl) ?? '',
              bannerUrl: _publicProfileImageUrl(mapped.bannerUrl) ?? '',
            ),
          );
        }
      }
      return AnimeWitcherPublicFavoritesPage(
        items: List.unmodifiable(items),
        cursor: rows.isEmpty
            ? cursor
            : FirestoreDocument(
                id: rows.last.id,
                path: rows.last.path,
                fields: {'date': rows.last.fields['date']},
              ),
        hasMore: rows.length == pageSize && rows.last.path != cursor?.path,
      );
    });
  }

  Future<AnimeWitcherPublicActivityPage> loadPublicProfileActivity(
    String documentId, {
    required AnimeWitcherSocialKind kind,
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    AnimeWitcherPublicActivityCursor? cursor,
  }) async {
    _checkPublicProfileId(documentId);
    if (cursor != null &&
        (cursor._target != documentId ||
            cursor._kind != kind ||
            cursor._sort != sort)) {
      throw ArgumentError('Activity cursor belongs to another query.');
    }
    final reviews = kind == AnimeWitcherSocialKind.reviews;
    final pageSize = reviews ? kAnimeWitcherReviewsPageSize : 20;
    return _publicProfileSectionRequest((token, check) async {
      final profile = await _requirePublicProfileSection(
        documentId,
        token,
        check,
        (profile) => reviews ? profile.showReviews : profile.showComments,
      );
      final rows = await _firestore.queryPublicProfileActivityCandidates(
        collectionId: kind.name,
        userId: documentId,
        idToken: token,
        orderField: sort.orderField,
        descending: sort.descending,
        startAfter: cursor?._boundary,
        limit: pageSize,
      );
      check();
      final publicRows = rows.where(
        (row) =>
            row.fields['user_id'] == documentId &&
            row.fields['published'] == true &&
            _publicProfileActivityPath(row, kind),
      );
      final byPath = {for (final row in publicRows) row.path: row};
      final items = <AnimeWitcherComment>[];
      if (byPath.isNotEmpty) {
        final content = await _firestore.batchGetPublicProfileActivity(
          byPath.keys.toList(growable: false),
          token,
        );
        check();
        for (final row in byPath.values) {
          final raw = content[row.path];
          if (raw == null) continue;
          final fields = FirestoreValueCodec.decodeFields(raw);
          if (fields['published'] != true || fields['user_id'] != documentId) {
            continue;
          }
          final comment = AnimeWitcherComment.fromDocument(
            FirestoreDocument(
              id: row.id,
              path: row.path,
              // Never let a returned denormalized user map replace the safe
              // public header's identity (especially a legacy email name).
              fields: {...fields}..remove('user'),
            ),
            fallbackUserName: profile.userName,
            fallbackUserPhotoUrl: profile.photoUrl,
          );
          if (comment.text.isNotEmpty) items.add(comment);
        }
      }
      return AnimeWitcherPublicActivityPage(
        items: List.unmodifiable(items),
        cursor: rows.isEmpty
            ? cursor
            : AnimeWitcherPublicActivityCursor._(
                documentId,
                kind,
                sort,
                rows.last,
              ),
        hasMore: rows.length == pageSize &&
            rows.last.path != cursor?._boundary.path,
      );
    });
  }

  void _checkPublicProfileId(String documentId) {
    if (!isAnimeWitcherProfileDocumentId(documentId)) {
      throw const AnimeWitcherAccountException(
        'invalid-profile-id',
        'This profile link is invalid.',
      );
    }
  }

  Future<T> _publicProfileRequest<T>(
    Future<T> Function(String? token, void Function() check) read,
  ) async {
    final generation = _sessionGeneration;
    final uid = _session?.uid;
    final viewerDocumentId = _profile?.documentId;
    void check() {
      if (generation != _sessionGeneration ||
          uid != _session?.uid ||
          viewerDocumentId != _profile?.documentId) {
        throw const AnimeWitcherAccountException(
          'session-changed',
          'The active account changed.',
        );
      }
    }

    Future<T> guardedRead(String? token) async {
      check();
      final result = await read(token, check);
      check();
      return result;
    }

    // The original client also opens a profile from guest comments.
    // Firestore still decides whether a guest can read each public path.
    return uid == null ? guardedRead(null) : _authenticated(guardedRead);
  }

  Future<AnimeWitcherPublicProfile?> _readPublicProfile(
    String documentId,
    String? token,
    void Function() check,
  ) async {
    final path = 'users/$documentId';
    final document = await _firestore.getPublicProfileDocument(path, token);
    check();
    if (document == null || document.path != path) return null;
    return AnimeWitcherPublicProfile._fromFields(
      documentId,
      document.fields,
      owner: ownsProfileDocument(documentId),
    );
  }

  Future<AnimeWitcherPublicProfile> _requirePublicProfileSection(
    String documentId,
    String? token,
    void Function() check,
    bool Function(AnimeWitcherPublicProfile) isVisible,
  ) async {
    // Read the live visibility flags before every page. Neither an avatar
    // payload nor a previously visible profile is authorization for a read.
    final profile = await _readPublicProfile(documentId, token, check);
    if (profile == null) {
      throw const AnimeWitcherAccountException(
        'profile-unavailable',
        'This profile is not available.',
      );
    }
    if (!isVisible(profile)) throw _publicProfileSectionPrivate;
    return profile;
  }

  Future<T> _publicProfileSectionRequest<T>(
    Future<T> Function(String? token, void Function() check) read,
  ) async {
    try {
      return await _publicProfileRequest(read);
    } on AnimeWitcherAccountException catch (error) {
      if (error.code == 'permission-denied') {
        throw _publicProfileSectionPrivate;
      }
      rethrow;
    }
  }

  /// Restores only the locally cached account state.
  ///
  /// This deliberately performs no network I/O so app startup can render the
  /// signed-in account immediately instead of waiting for Firebase/profile
  /// verification and a full sync on every launch.
  Future<AnimeWitcherAccountSnapshot> restoreCachedSession() async {
    final rawSession = await _secureStorage.read(_sessionKey);
    if (rawSession == null || rawSession.isEmpty) return snapshot;

    try {
      final restoredSession = AnimeWitcherSession.fromJson(
        Map<String, dynamic>.from(jsonDecode(rawSession) as Map),
      );
      AnimeWitcherProfile? restoredProfile;
      final rawProfile = await _secureStorage.read(_profileKey);
      if (rawProfile != null && rawProfile.isNotEmpty) {
        restoredProfile = AnimeWitcherProfile.fromJson(
          Map<String, dynamic>.from(jsonDecode(rawProfile) as Map),
        );
      }

      _session = restoredSession;
      _profile = restoredProfile;
      _sessionGeneration++;
      _pendingWatchedProjection = null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[AnimeWitcherAccount] Cached restore failed: $error');
      }
      await _clearLocalSession();
      return snapshot;
    }

    final cachedProfile = _profile;
    try {
      _lastSyncAt = DateTime.tryParse(
        _storage.getString(
              cachedProfile == null
                  ? _legacyLastSyncKey
                  : _lastSyncKey(cachedProfile.uid),
            ) ??
            '',
      );
    } catch (error) {
      // The secure account cache is authoritative for startup. A settings-box
      // failure must not make a valid signed-in account disappear.
      _lastSyncAt = null;
      if (kDebugMode) {
        debugPrint(
          '[AnimeWitcherAccount] Cached sync timestamp unavailable: $error',
        );
      }
    }
    return snapshot;
  }

  /// Verifies a previously restored account and refreshes cloud-backed state.
  ///
  /// Callers may run this in the background after [restoreCachedSession].
  /// Generation checks prevent an old startup refresh from overwriting a user
  /// who signs out or switches accounts while network requests are in flight.
  Future<AnimeWitcherAccountSnapshot> refreshRestoredSession() async {
    if (_session == null) return snapshot;
    final generation = _sessionGeneration;

    try {
      final session = await _authorizedSession();
      if (generation != _sessionGeneration || _session == null) {
        return snapshot;
      }

      final user = await _auth.lookup(session.idToken);
      if (generation != _sessionGeneration || _session == null) {
        return snapshot;
      }

      if (session.signInMethod == AnimeWitcherSignInMethod.email &&
          user['emailVerified'] != true) {
        if (generation == _sessionGeneration) {
          await _clearLocalSession();
        }
        return snapshot;
      }

      final refreshedSession = session.copyWith(
        email: _optionalString(user['email']),
        displayName: _optionalString(user['displayName']),
        photoUrl: _optionalString(user['photoUrl']),
        providerIds: readFirebaseProviderIds(user['providerUserInfo']),
      );
      final resolvedProfile = await _resolveProfile(
        refreshedSession,
        createIfMissing: false,
      );
      if (generation != _sessionGeneration || _session == null) {
        return snapshot;
      }

      _session = refreshedSession;
      _profile = resolvedProfile;
      _pendingWatchedProjection = null;
      await _persistSession();
      if (generation != _sessionGeneration || _session == null) {
        return snapshot;
      }
      _syncNewAuthEmailBestEffort(refreshedSession);
      await syncAll(includeLibrary: false);
    } on AnimeWitcherAccountException catch (error) {
      if (error.code == 'invalid-session' ||
          error.code == 'account-not-found' ||
          error.code == 'profile-not-found' ||
          error.code == 'account-banned') {
        if (generation == _sessionGeneration) {
          await _clearLocalSession();
        }
      } else if (kDebugMode) {
        debugPrint('[AnimeWitcherAccount] Restore deferred: $error');
      }
    } catch (error) {
      // Keep a valid cached account visible while offline. All local features
      // remain available and the next manual/automatic sync retries safely.
      if (kDebugMode) {
        debugPrint('[AnimeWitcherAccount] Offline restore: $error');
      }
    }
    return snapshot;
  }

  /// Compatibility path for callers that explicitly require a fully verified
  /// restore before continuing.
  Future<AnimeWitcherAccountSnapshot> restoreSession() async {
    await restoreCachedSession();
    return refreshRestoredSession();
  }

  Future<AnimeWitcherAccountSnapshot> signInWithEmail({
    required String email,
    required String password,
  }) async {
    final session = await _auth.signInWithEmail(
      email: email,
      password: password,
    );
    return _completeSignIn(session);
  }

  Future<void> createEmailAccount({
    required String userName,
    required String email,
    required String password,
  }) async {
    final normalizedName = userName.trim();
    if (normalizedName.length < 5 || normalizedName.length > 25) {
      throw const AnimeWitcherAccountException(
        'invalid-user-name',
        'The user name must contain 5 to 25 characters.',
      );
    }
    if (!AnimeWitcherAccountConfig.isTrustedRegistrationEmail(email)) {
      throw const AnimeWitcherAccountException(
        'untrusted-email-domain',
        'Use a Gmail, Outlook, or Yahoo email address.',
      );
    }
    if (password.length < 6) {
      throw const AnimeWitcherAccountException(
        'weak-password',
        'The password must contain at least six characters.',
      );
    }
    final session = await _auth.createEmailAccount(
      email: email,
      password: password,
    );
    _session = session;
    _sessionGeneration++;
    _pendingWatchedProjection = null;
    try {
      try {
        await _resolveProfile(
          session,
          createIfMissing: true,
          requestedUserName: normalizedName,
        );
      } catch (_) {
        // AnimeWitcher removes the Firebase Auth user if its Firestore profile
        // cannot be created. Mirror that behavior so retrying registration does
        // not fail with an orphaned "email already in use" account.
        try {
          await _auth.deleteAccount(session.idToken);
        } catch (_) {}
        rethrow;
      }
      await _auth.sendEmailVerification(session.idToken);
    } finally {
      await _clearLocalSession();
    }
  }

  Future<void> resendEmailVerification({
    required String email,
    required String password,
  }) async {
    const cooldown = Duration(seconds: 60);
    final sentAt = _lastVerificationEmailSentAt;
    if (sentAt != null) {
      final elapsed = DateTime.now().difference(sentAt);
      if (elapsed < cooldown) {
        final secondsLeft = ((cooldown - elapsed).inMilliseconds / 1000).ceil();
        throw AnimeWitcherAccountException(
          'verification-cooldown',
          'Request a new verification email after $secondsLeft seconds.',
        );
      }
    }
    final session = await _auth.signInWithEmail(
      email: email,
      password: password,
      requireVerified: false,
    );
    await _auth.sendEmailVerification(session.idToken);
    _lastVerificationEmailSentAt = DateTime.now();
  }

  Future<void> sendPasswordResetEmail(String email) {
    return _auth.sendPasswordResetEmail(email);
  }

  Future<AnimeWitcherAccountSnapshot> updateProfile({
    required String userName,
    required String bio,
    required String country,
    required String birthYear,
    Uint8List? avatarBytes,
    Uint8List? coverBytes,
  }) async {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in before editing the account profile.',
      );
    }
    final normalizedName = userName.trim();
    final normalizedBio = bio.trim();
    final normalizedCountry = country.trim();
    final normalizedBirthYear = birthYear.trim();
    if (normalizedName.length < 5 || normalizedName.length > 25) {
      throw const AnimeWitcherAccountException(
        'invalid-user-name',
        'The user name must contain 5 to 25 characters.',
      );
    }
    if (normalizedBio.length > 200) {
      throw const AnimeWitcherAccountException(
        'bio-too-long',
        'The profile bio must contain no more than 200 characters.',
      );
    }
    if (normalizedCountry.length > 30) {
      throw const AnimeWitcherAccountException(
        'country-too-long',
        'The country must contain no more than 30 characters.',
      );
    }
    if (normalizedBirthYear.isNotEmpty) {
      final parsed = int.tryParse(normalizedBirthYear);
      if (parsed == null || parsed < 1970 || parsed > 2020) {
        throw const AnimeWitcherAccountException(
          'invalid-birth-year',
          'The birth year must be between 1970 and 2020.',
        );
      }
    }
    const maximumImageBytes = 10 * 1024 * 1024;
    if ((avatarBytes?.length ?? 0) > maximumImageBytes ||
        (coverBytes?.length ?? 0) > maximumImageBytes) {
      throw const AnimeWitcherAccountException(
        'image-too-large',
        'The selected image is too large.',
      );
    }

    var avatarUrl = profile.photoUrl;
    var coverUrl = profile.coverUrl;
    final nameChanged = normalizedName != (profile.userName?.trim() ?? '');
    await _authenticated((token) async {
      if (avatarBytes != null) {
        avatarUrl = await _cloudStorage.uploadAccountImage(
          idToken: token,
          documentId: profile.documentId,
          kind: AnimeWitcherProfileImageKind.avatar,
          bytes: avatarBytes,
        );
      }
      if (coverBytes != null) {
        coverUrl = await _cloudStorage.uploadAccountImage(
          idToken: token,
          documentId: profile.documentId,
          kind: AnimeWitcherProfileImageKind.cover,
          bytes: coverBytes,
        );
      }

      final fields = <String, dynamic>{};
      final deleteFields = <String>{};
      if (nameChanged) fields['user_name'] = normalizedName;

      void setOptional(String field, String value, String existing) {
        if (value == existing) return;
        if (value.isEmpty) {
          if (existing.isNotEmpty) deleteFields.add(field);
        } else {
          fields[field] = value;
        }
      }

      setOptional('bio', normalizedBio, profile.bio?.trim() ?? '');
      setOptional('country', normalizedCountry, profile.country?.trim() ?? '');
      setOptional(
        'birth_date',
        normalizedBirthYear,
        profile.birthYear?.trim() ?? '',
      );
      if (avatarUrl != profile.photoUrl && avatarUrl != null) {
        fields['pic_uri'] = avatarUrl;
      }
      if (coverUrl != profile.coverUrl && coverUrl != null) {
        fields['cover_uri'] = coverUrl;
      }
      if (fields.isNotEmpty || deleteFields.isNotEmpty) {
        await _firestore.patchDocument(
          'users/${profile.documentId}',
          fields,
          token,
          deleteFields: deleteFields,
          // DocumentReference.update() in the official client never creates a
          // missing user document. Match that precondition on the REST API.
          requireExisting: true,
        );
      }
    });

    if (!_isCurrentProfile(profile)) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed while updating the profile.',
      );
    }
    _profile = profile.copyWith(
      userName: normalizedName,
      photoUrl: avatarUrl,
      coverUrl: coverUrl,
      bio: normalizedBio.isEmpty ? null : normalizedBio,
      country: normalizedCountry.isEmpty ? null : normalizedCountry,
      birthYear: normalizedBirthYear.isEmpty ? null : normalizedBirthYear,
      clearBio: normalizedBio.isEmpty,
      clearCountry: normalizedCountry.isEmpty,
      clearBirthYear: normalizedBirthYear.isEmpty,
    );
    if (nameChanged) {
      _signalUserNameUpdateBestEffort(_profile!, normalizedName);
    }
    await _persistSession();
    return snapshot;
  }

  /// Updates only the documented visibility/content keys. Each key uses a
  /// nested update mask, so unrelated notification and playback preferences in
  /// the remote `settings` map are preserved.
  Future<AnimeWitcherAccountSnapshot> updatePrivacySettings(
    AnimeWitcherPrivacySettings settings,
  ) async {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in before updating privacy settings.',
      );
    }
    await _authenticated(
      (token) => _firestore.patchDocument(
        'users/${profile.documentId}',
        <String, dynamic>{
          for (final entry in settings.toFirestoreJson().entries)
            'settings.${entry.key}': entry.value,
        },
        token,
        requireExisting: true,
      ),
    );
    if (!_isCurrentProfile(profile)) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed while updating privacy settings.',
      );
    }
    _profile = profile.copyWith(privacySettings: settings);
    await _persistSession();
    return snapshot;
  }

  Future<AnimeWitcherAccountSnapshot> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final profile = _profile;
    final activeSession = _session;
    if (profile == null || activeSession == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in before changing the password.',
      );
    }
    if (newPassword.length < 6) {
      throw const AnimeWitcherAccountException(
        'weak-password',
        'The password must contain at least six characters.',
      );
    }

    final usesPassword =
        profile.hasPasswordProvider ||
        (profile.providerIds.isEmpty &&
            profile.signInMethod == AnimeWitcherSignInMethod.email);
    if (!usesPassword) {
      throw const AnimeWitcherAccountException(
        'unsupported-sign-in-provider',
        'This account does not support password changes.',
      );
    }
    final email = profile.email ?? activeSession.email;
    if (email == null || currentPassword.length < 6) {
      throw const AnimeWitcherAccountException(
        'invalid-credentials',
        'Enter the current password.',
      );
    }
    var reauthenticated = await _auth.signInWithEmail(
      email: email,
      password: currentPassword,
      requireVerified: false,
    );
    _ensureSameAccount(profile, reauthenticated);
    reauthenticated = reauthenticated.copyWith(
      signInMethod: activeSession.signInMethod,
    );
    final updated = await _auth.updatePassword(
      previous: reauthenticated,
      newPassword: newPassword,
    );
    _session = updated.copyWith(signInMethod: activeSession.signInMethod);
    _profile = profile.copyWith(providerIds: _session!.providerIds);
    await _persistSession();
    return snapshot;
  }

  Future<AnimeWitcherAccountSnapshot> requestEmailChange({
    required String newEmail,
    required String currentPassword,
  }) async {
    final profile = _profile;
    final activeSession = _session;
    if (profile == null || activeSession == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in before changing the email address.',
      );
    }
    final normalizedEmail = newEmail.trim();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(normalizedEmail)) {
      throw const AnimeWitcherAccountException(
        'invalid-email',
        'Enter a valid email address.',
      );
    }
    if (normalizedEmail.toLowerCase() ==
        (profile.email ?? activeSession.email ?? '').toLowerCase()) {
      throw const AnimeWitcherAccountException(
        'same-email',
        'This is already the current email address.',
      );
    }

    final usesPassword =
        profile.hasPasswordProvider ||
        (profile.providerIds.isEmpty &&
            profile.signInMethod == AnimeWitcherSignInMethod.email);
    if (!usesPassword) {
      throw const AnimeWitcherAccountException(
        'unsupported-sign-in-provider',
        'This account does not support email changes.',
      );
    }
    final currentEmail = profile.email ?? activeSession.email;
    if (currentEmail == null || currentPassword.length < 6) {
      throw const AnimeWitcherAccountException(
        'invalid-credentials',
        'Enter the current password.',
      );
    }
    final reauthenticated = await _auth.signInWithEmail(
      email: currentEmail,
      password: currentPassword,
      requireVerified: false,
    );
    _ensureSameAccount(profile, reauthenticated);
    await _auth.sendEmailChangeVerification(
      idToken: reauthenticated.idToken,
      newEmail: normalizedEmail,
    );
    await signOut();
    return snapshot;
  }

  Future<AnimeWitcherAccountSnapshot> deleteAccount() async {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in before deleting the account.',
      );
    }
    await _authenticated(
      (token) => _firestore.patchDocument(
        'users/${profile.documentId}',
        const <String, dynamic>{'delete_account': true},
        token,
      ),
    );
    await signOut();
    return snapshot;
  }

  void _ensureSameAccount(
    AnimeWitcherProfile profile,
    AnimeWitcherSession session,
  ) {
    if (session.uid != profile.uid) {
      throw const AnimeWitcherAccountException(
        'invalid-credentials',
        'The credentials do not match the active account.',
      );
    }
  }

  void _syncNewAuthEmailBestEffort(AnimeWitcherSession session) {
    if (session.email == null || session.email!.trim().isEmpty) return;
    unawaited(() async {
      try {
        await _functions.syncNewAuthEmailToFirestore(session.idToken);
      } catch (error) {
        if (kDebugMode) {
          debugPrint('[AnimeWitcherAccount] Email sync deferred: $error');
        }
      }
    }());
  }

  void _signalUserNameUpdateBestEffort(
    AnimeWitcherProfile profile,
    String userName,
  ) {
    unawaited(() async {
      try {
        await _authenticated(
          (token) => _firestore.setDocumentWithServerTimestamps(
            'users/${profile.documentId}/settings/user_data_update',
            <String, dynamic>{'name': userName},
            token,
            serverTimestampFields: const <String>{'date'},
          ),
        );
      } catch (error) {
        // AnimeWitcher treats this document as a background propagation
        // signal. A failure must not turn an already successful profile write
        // into a visible save error.
        if (kDebugMode) {
          debugPrint(
            '[AnimeWitcherAccount] User-name propagation deferred: $error',
          );
        }
      }
    }());
  }

  Future<void> signOut() async {
    await _clearLocalSession();
  }

  Future<AnimeWitcherAccountSnapshot> _completeSignIn(
    AnimeWitcherSession session,
  ) async {
    _session = session;
    _sessionGeneration++;
    _pendingWatchedProjection = null;
    try {
      _profile = await _resolveProfile(session, createIfMissing: false);
      await _persistSession();
      _syncNewAuthEmailBestEffort(session);
    } catch (_) {
      await _clearLocalSession();
      rethrow;
    }
    try {
      await syncAll(includeLibrary: false);
    } catch (error) {
      // Authentication and profile loading have already succeeded. A
      // temporary sync failure must not log the user out; manual sync retries
      // it from the account screen and all writes stay local-first meanwhile.
      if (kDebugMode) {
        debugPrint('[AnimeWitcherAccount] Initial sync deferred: $error');
      }
    }
    return snapshot;
  }

  /// Resolves AnimeWitcher's numeric relation IDs with the same single public
  /// Firestore `whereIn("mal_id", ...)` request used by the official app.
  /// Catalog reads must not depend on account restoration or sign-in.
  Future<List<Map<String, dynamic>>> resolveAnimeByMalIds(
    Iterable<int> malIds,
  ) async {
    final ids = malIds
        .where((id) => id > 0)
        .toSet()
        .take(10)
        .toList(growable: false);
    if (ids.isEmpty) return const <Map<String, dynamic>>[];

    final documents = await _firestore.queryByStringValues(
      collectionId: 'anime_list',
      field: 'mal_id',
      values: ids.map((id) => '$id'),
    );
    return documents
        .map((document) {
          final hit = Map<String, dynamic>.from(document.fields);
          hit.putIfAbsent('objectID', () => document.id);
          hit.putIfAbsent('anime_id', () => document.id);
          hit.putIfAbsent('path', () => document.id);
          return hit;
        })
        .toList(growable: false);
  }

  // Notification operations stay bound to the session that started them,
  // including the token-refresh await inside _authenticated.
  Future<T> _notificationRequest<T>(
    Future<T> Function(AnimeWitcherProfile profile, String token) operation,
  ) async {
    final profile = _profile;
    final generation = _sessionGeneration;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to view notifications.',
      );
    }
    void check() {
      if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
        throw const AnimeWitcherAccountException(
          'session-changed',
          'The active account changed.',
        );
      }
    }

    final result = await _authenticated((token) async {
      check();
      final result = await operation(profile, token);
      check();
      return result;
    });
    check();
    return result;
  }

  void _checkNotificationPath(String path, AnimeWitcherProfile profile) {
    if (!animeWitcherOwnsNotificationPath(path, profile.documentId)) {
      throw const AnimeWitcherAccountException(
        'invalid-notification',
        'This notification does not belong to the active account.',
      );
    }
  }

  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) {
    return _notificationRequest((profile, token) async {
      final collection = 'users/${profile.documentId}/notifications';
      _checkNotificationPath('$collection/_', profile);
      if (cursor != null) _checkNotificationPath(cursor.path, profile);
      final documents = await _firestore.queryOrderedDocumentsPage(
        collection,
        token,
        startAfter: cursor,
        limit: animeWitcherNotificationPageSize,
        cancelToken: cancelToken,
      );
      for (final document in documents) {
        _checkNotificationPath(document.path, profile);
      }
      return AnimeWitcherNotificationPage(
        items: documents
            .map(AnimeWitcherNotification.fromDocument)
            .toList(growable: false),
        cursor: documents.isEmpty ? cursor : documents.last,
        hasMore: documents.length == animeWitcherNotificationPageSize,
      );
    });
  }

  Future<int> loadNotificationCount() async {
    if (!isSignedIn) return 0;
    return _notificationRequest((profile, token) async {
      _checkNotificationPath(
        'users/${profile.documentId}/notifications/_',
        profile,
      );
      final document = await _firestore.getNotificationCountDocument(
        'users/${profile.documentId}',
        token,
      );
      final statistics = document?.fields['statistics'];
      final count = statistics is Map ? statistics['not_seen_notif'] : null;
      return count is int && count > 0 ? count : 0;
    });
  }

  Future<void> markNotificationsSeen(String profileId) {
    return _notificationRequest((profile, token) {
      _checkNotificationPath('users/$profileId/notifications/_', profile);
      return _firestore.patchDocument(
        'users/$profileId',
        const {'statistics.not_seen_notif': 0},
        token,
        requireExisting: true,
      );
    });
  }

  Future<void> markNotificationClicked(String path) {
    return _notificationRequest((profile, token) {
      _checkNotificationPath(path, profile);
      return _firestore.patchDocument(
        path,
        const {'clicked': true},
        token,
        requireExisting: true,
      );
    });
  }

  Future<void> deleteNotification(String path) {
    return _notificationRequest((profile, token) {
      _checkNotificationPath(path, profile);
      return _firestore.deleteDocument(path, token);
    });
  }

  Future<AnimeWitcherComment?> loadNotificationTarget(
    AnimeWitcherNotification notification,
  ) {
    return _notificationRequest((profile, token) async {
      _checkNotificationPath(notification.path, profile);
      final target = animeWitcherNotificationTargetPath(
        notification.targetPath,
      );
      if (target == null) {
        throw const AnimeWitcherAccountException(
          'notification-target-reference',
          'رابط الإشعار غير صالح أو غير مدعوم',
        );
      }
      final document = await _firestore.getDocument(target, token);
      if (document == null) return null;
      if (document.path != target) {
        throw const AnimeWitcherAccountException(
          'notification-target-content',
          'تعذر قراءة محتوى التعليق أو المراجعة',
        );
      }
      if (document.fields['published'] == false) {
        throw const AnimeWitcherAccountException(
          'notification-target-hidden',
          'هذا المحتوى غير متاح للعرض حالياً',
        );
      }
      final comment = AnimeWitcherComment.fromDocument(document);
      if (comment.text.isEmpty) {
        throw const AnimeWitcherAccountException(
          'notification-target-content',
          'تعذر قراءة محتوى التعليق أو المراجعة',
        );
      }
      return comment;
    });
  }

  /// Read the same parent field displayed by the comments list after a
  /// confirmed reply. The child write does not return this aggregate.
  Future<int?> loadCommentReplyCount(AnimeWitcherComment parent) async {
    final path = animeWitcherNotificationTargetPath(parent.path);
    final owner = _animeMembershipOwner;
    if (path == null || path != parent.path || owner == null) return null;
    return _authenticated((token) async {
      if (_animeMembershipOwner != owner) return null;
      final doc = await _firestore.getCommentReplyCountDocument(path, token);
      if (_animeMembershipOwner != owner || doc == null || doc.path != path) {
        return null;
      }
      final fields = doc.fields;
      if (fields.containsKey('published') && fields['published'] != true) {
        return null;
      }
      final raw = fields.containsKey('replies')
          ? fields['replies']
          : fields['comments'];
      final count = switch (raw) {
        int value => value,
        String value => int.tryParse(value),
        _ => null,
      };
      return count != null && count >= 0 ? count : null;
    });
  }

  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    final documents = await _firestore.queryPublishedComments(
      target.collectionPath,
      orderField: sort.orderField,
      descending: sort.descending,
      startAfter: cursor,
      limit: limit,
    );
    final comments = documents
        .map(AnimeWitcherComment.fromDocument)
        .where((comment) => comment.text.isNotEmpty)
        .toList(growable: false);
    final hydrated = await _hydrateCommentLikes(comments);
    return AnimeWitcherCommentPage(
      items: hydrated,
      cursor: documents.isEmpty ? cursor : documents.last,
      hasMore: documents.length >= limit,
    );
  }

  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    final documents = await _firestore.queryReplies(
      parent.repliesCollectionPath,
      orderField: sort.orderField,
      descending: sort.descending,
      startAfter: cursor,
      limit: limit,
    );
    final replies = documents
        .map(AnimeWitcherComment.fromDocument)
        .where((reply) => reply.text.isNotEmpty)
        .toList(growable: false);
    final hydrated = await _hydrateCommentLikes(replies);
    return AnimeWitcherCommentPage(
      items: hydrated,
      cursor: documents.isEmpty ? cursor : documents.last,
      hasMore: documents.length >= limit,
    );
  }

  Future<AnimeWitcherCommentPage> loadMyComments({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher to manage your comments.',
      );
    }
    final documents = await _authenticated(
      (token) => _firestore.queryUserComments(
        userId: profile.documentId,
        idToken: token,
        orderField: sort.orderField,
        descending: sort.descending,
        startAfter: cursor,
        limit: limit,
      ),
    );
    final comments = documents
        .map(
          (document) => AnimeWitcherComment.fromDocument(
            document,
            fallbackUserName: profile.userName,
            fallbackUserPhotoUrl: profile.photoUrl,
          ),
        )
        .where((comment) => comment.text.isNotEmpty)
        .toList(growable: false);
    return AnimeWitcherCommentPage(
      items: comments,
      cursor: documents.isEmpty ? cursor : documents.last,
      hasMore: documents.length >= limit,
    );
  }

  Future<AnimeWitcherCommentPage> loadMyReviews({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = kAnimeWitcherReviewsPageSize,
  }) async {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher to manage your reviews.',
      );
    }
    final documents = await _authenticated(
      (token) => _firestore.queryUserReviews(
        userId: profile.documentId,
        idToken: token,
        orderField: sort.orderField,
        descending: sort.descending,
        startAfter: cursor,
        limit: limit,
      ),
    );
    final reviews = documents
        .map(
          (document) => AnimeWitcherComment.fromDocument(
            document,
            fallbackUserName: profile.userName,
            fallbackUserPhotoUrl: profile.photoUrl,
          ),
        )
        .where((review) => review.text.isNotEmpty)
        .toList(growable: false);
    return AnimeWitcherCommentPage(
      items: reviews,
      cursor: documents.isEmpty ? cursor : documents.last,
      hasMore: documents.length >= limit,
    );
  }

  Future<AnimeWitcherComment> updateOwnComment(
    AnimeWitcherComment comment,
    String rawText, {
    required bool spoiler,
  }) async {
    final text = rawText.trim();
    if (text.isEmpty) {
      throw const AnimeWitcherAccountException(
        'comment-empty',
        'Enter a comment before saving.',
      );
    }
    if (text.length > 500) {
      throw const AnimeWitcherAccountException(
        'comment-too-long',
        'Comments can contain at most 500 characters.',
      );
    }
    final profile = _ownedCommentProfile(comment);
    await _authenticated((token) async {
      final userDocument = await _firestore.getDocument(
        'users/${profile.documentId}',
        token,
      );
      if (userDocument?.fields['banned'] == true) {
        throw const AnimeWitcherAccountException(
          'comment-banned',
          'This account is blocked from commenting.',
        );
      }
      final registrationDate = _dateValue(
        userDocument?.fields['registration_date'],
      );
      if (registrationDate != null &&
          DateTime.now().toUtc().difference(registrationDate.toUtc()) <
              const Duration(days: 7)) {
        throw const AnimeWitcherAccountException(
          'comment-account-too-new',
          'The account must be at least seven days old before editing comments.',
        );
      }
      await _firestore.patchDocument(
        comment.path,
        comment.isReview
            ? <String, dynamic>{'review_text': text}
            : <String, dynamic>{'comment': text, 'spoiler': spoiler},
        token,
        requireExisting: true,
      );
    });
    return comment.copyWith(
      text: text,
      spoiler: comment.isReview ? false : spoiler,
    );
  }

  Future<void> deleteOwnComment(AnimeWitcherComment comment) async {
    _ownedCommentProfile(comment);
    await _authenticated(
      (token) => _firestore.deleteDocument(comment.path, token),
    );
  }

  Future<AnimeWitcherComment> closeOwnCommentReplies(
    AnimeWitcherComment comment,
  ) async {
    _ownedCommentProfile(comment);
    if (comment.repliesClosed) return comment;
    await _authenticated(
      (token) => _firestore.patchDocument(
        comment.path,
        const <String, dynamic>{'replies_closed': true},
        token,
        requireExisting: true,
      ),
    );
    return comment.copyWith(repliesClosed: true);
  }

  AnimeWitcherProfile _ownedCommentProfile(AnimeWitcherComment comment) {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher to manage your comments.',
      );
    }
    final pathSegments = comment.path
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (!ownsComment(comment) ||
        !(pathSegments.contains('comments') ||
            pathSegments.contains('reviews'))) {
      throw const AnimeWitcherAccountException(
        'permission-denied',
        'Only the comment author can modify this comment.',
      );
    }
    return comment.userId == profile.documentId
        ? profile
        : profile.copyWith(documentId: comment.userId);
  }

  Future<List<AnimeWitcherComment>> _hydrateCommentLikes(
    List<AnimeWitcherComment> comments,
  ) async {
    final profile = _profile;
    if (comments.isEmpty || profile == null || _session == null)
      return comments;
    final generation = _sessionGeneration;
    bool current() =>
        _sessionGeneration == generation && _isCurrentProfile(profile);
    try {
      return await _authenticated((token) async {
        if (!current()) return comments;
        final paths = <String?>[
          for (final comment in comments)
            ownsComment(comment)
                ? null
                : '${comment.path}/likes/${profile.documentId}',
        ];
        final requested = paths.whereType<String>().toSet();
        ({int index, bool? liked})? probe;
        if (requested.length > 1 && requested.length <= 100) {
          try {
            final liked = await _firestore.batchGetCommentLikePaths(
              requested,
              token,
            );
            if (!current()) return comments;
            return List<AnimeWitcherComment>.generate(comments.length, (i) {
              final path = paths[i];
              final comment = comments[i];
              if (path == null) return comment;
              final isLiked = liked.contains(path);
              return comment.likedByMe == isLiked
                  ? comment
                  : comment.copyWith(likedByMe: isLiked);
            });
          } on AnimeWitcherAccountException catch (error) {
            if (!current()) return comments;
            if (error.code == 'invalid-session') {
              // Some transports reject batch reads even with a valid token.
              // Confirm the 401 on a direct marker before fanning out or
              // asking _authenticated to refresh the session once.
              final index = paths.indexWhere((path) => path != null);
              bool? liked;
              try {
                liked =
                    await _firestore.getDocument(paths[index]!, token) != null;
              } on AnimeWitcherAccountException catch (error) {
                if (error.code == 'invalid-session') rethrow;
              } catch (_) {
                // As in the individual fallback, keep an unavailable marker.
              }
              if (!current()) return comments;
              probe = (index: index, liked: liked);
            }
          } catch (_) {
            // Malformed results and unavailable batches still use isolated
            // lookups for this account.
            if (!current()) return comments;
          }
        }
        final checked = probe;
        final hydrated = await Future.wait<AnimeWitcherComment>(
          Iterable<Future<AnimeWitcherComment>>.generate(comments.length, (
            i,
          ) async {
            final comment = comments[i];
            final path = paths[i];
            if (path == null) return comment;
            if (checked != null && checked.index == i) {
              final liked = checked.liked;
              return liked == null
                  ? comment
                  : comment.copyWith(likedByMe: liked);
            }
            try {
              final like = await _firestore.getDocument(path, token);
              return comment.copyWith(likedByMe: like != null);
            } catch (_) {
              // Reading comments must never fail just because the optional
              // per-user like marker could not be fetched.
              return comment;
            }
          }),
        );
        return current() ? hydrated : comments;
      });
    } catch (_) {
      // Nor because the session behind those markers could not be authorised.
      // Getting a token is part of fetching them, and it fails for reasons
      // that have nothing to do with the comments: an account this build has
      // no keys for, a refresh that did not go through, a moment offline.
      // The list is public and was already fetched; losing the "you liked
      // this" markers is a smaller loss than losing every comment.
      return comments;
    }
  }

  Future<AnimeWitcherComment> toggleCommentLike(
    AnimeWitcherComment comment,
  ) async {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher before liking comments.',
      );
    }
    // AnimeWitcher does not let a user like their own comment/reply.
    if (ownsComment(comment)) return comment;

    final likePath = '${comment.path}/likes/${profile.documentId}';
    await _authenticated((token) async {
      if (comment.likedByMe) {
        await _firestore.deleteDocument(likePath, token);
      } else {
        // The official client writes a document whose only field is a
        // Firestore server timestamp named `date`.
        await _firestore.setDocumentWithServerTimestamps(
          likePath,
          const <String, dynamic>{},
          token,
          serverTimestampFields: const <String>{'date'},
          merge: false,
        );
      }
    });

    return comment.copyWith(
      likedByMe: !comment.likedByMe,
      likes: comment.likedByMe
          ? (comment.likes - 1).clamp(0, 1 << 31).toInt()
          : comment.likes + 1,
    );
  }

  Future<void> publishReply(
    AnimeWitcherComment parent,
    String rawReply, {
    String? userTagId,
  }) async {
    final reply = rawReply.trim();
    if (reply.isEmpty) {
      throw const AnimeWitcherAccountException(
        'comment-empty',
        'Enter a reply before publishing.',
      );
    }
    if (reply.length > 500) {
      throw const AnimeWitcherAccountException(
        'comment-too-long',
        'Replies can contain at most 500 characters.',
      );
    }
    if (parent.repliesClosed) {
      throw const AnimeWitcherAccountException(
        'replies-closed',
        'Replies are disabled for this comment.',
      );
    }

    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher before publishing replies.',
      );
    }

    await _authenticated((token) async {
      final userDocument = await _firestore.getDocument(
        'users/${profile.documentId}',
        token,
      );
      if (userDocument?.fields['banned'] == true) {
        throw const AnimeWitcherAccountException(
          'comment-banned',
          'This account is blocked from commenting.',
        );
      }
      final registrationDate = _dateValue(
        userDocument?.fields['registration_date'],
      );
      if (registrationDate != null &&
          DateTime.now().toUtc().difference(registrationDate.toUtc()) <
              const Duration(days: 7)) {
        throw const AnimeWitcherAccountException(
          'comment-account-too-new',
          'The account must be at least seven days old before replying.',
        );
      }
      final latestReply = await _firestore.latestReplyByUser(
        userId: profile.documentId,
        idToken: token,
      );
      final latestDate = _dateValue(latestReply?.fields['date']);
      if (latestDate != null) {
        final elapsed = DateTime.now().toUtc().difference(latestDate.toUtc());
        if (!elapsed.isNegative && elapsed < const Duration(minutes: 1)) {
          throw const AnimeWitcherAccountException(
            'comment-cooldown',
            'Wait a moment before publishing another reply.',
          );
        }
      }
      await _firestore.createDocument(
        parent.repliesCollectionPath,
        animeWitcherReplyWriteFields(
          comment: reply,
          userId: profile.documentId,
          userTagId: userTagId,
        ),
        token,
      );
    });
  }

  Future<void> publishComment(
    AnimeWitcherCommentTarget target,
    String rawComment, {
    bool spoiler = false,
  }) async {
    final comment = rawComment.trim();
    if (comment.isEmpty) {
      throw const AnimeWitcherAccountException(
        'comment-empty',
        'Enter a comment before publishing.',
      );
    }
    if (comment.length > 500) {
      throw const AnimeWitcherAccountException(
        'comment-too-long',
        'Comments can contain at most 500 characters.',
      );
    }

    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher before publishing comments.',
      );
    }

    await _authenticated((token) async {
      final sourceDocument = await _firestore.getDocument(
        target.sourceDocumentPath,
        token,
      );
      if (target.isReviews) {
        if (sourceDocument?.fields['reviews_closed'] == true) {
          throw const AnimeWitcherAccountException(
            'reviews-closed',
            'Reviews are disabled for this anime.',
          );
        }
      } else if (sourceDocument?.fields['comments_closed'] == true) {
        throw const AnimeWitcherAccountException(
          'comments-closed',
          'Comments are disabled for this item.',
        );
      }

      final userDocument = await _firestore.getDocument(
        'users/${profile.documentId}',
        token,
      );
      if (userDocument == null) {
        throw const AnimeWitcherAccountException(
          'profile-not-found',
          'The AnimeWitcher profile could not be found.',
        );
      }
      if (userDocument.fields['banned'] == true) {
        throw const AnimeWitcherAccountException(
          'comment-banned',
          'This account is blocked from commenting.',
        );
      }

      final registrationDate = _dateValue(
        userDocument.fields['registration_date'],
      );
      if (registrationDate != null &&
          DateTime.now().toUtc().difference(registrationDate.toUtc()) <
              const Duration(days: 7)) {
        throw const AnimeWitcherAccountException(
          'comment-account-too-new',
          'The account must be at least seven days old before commenting.',
        );
      }

      if (target.isReviews) {
        await _publishReviewDocument(
          target: target,
          reviewText: comment,
          userId: profile.documentId,
          token: token,
        );
        return;
      }

      var commentsLimit = 1;
      final constants = await _firestore.getDocument(
        'Settings/constants',
        token,
      );
      final commentsSettingsRaw = constants?.fields['comments'];
      if (commentsSettingsRaw is Map) {
        final commentsSettings = commentsSettingsRaw.map<String, dynamic>(
          (key, value) => MapEntry(key.toString(), value),
        );
        if (commentsSettings.containsKey('limit')) {
          commentsLimit = _intValue(commentsSettings['limit']);
        }
      }
      if (commentsLimit <= 0) {
        throw const AnimeWitcherAccountException(
          'comment-limit',
          'Comments are not available for this item.',
        );
      }
      final ownComments = await _firestore.queryCommentsByUserInCollection(
        collectionPath: target.collectionPath,
        userId: profile.documentId,
        idToken: token,
        limit: commentsLimit,
      );
      if (ownComments.length >= commentsLimit) {
        throw const AnimeWitcherAccountException(
          'comment-limit',
          'You reached the maximum number of comments for this item.',
        );
      }

      final latestComment = await _firestore.latestCommentByUser(
        userId: profile.documentId,
        idToken: token,
      );
      final latestDate = _dateValue(latestComment?.fields['date']);
      if (latestDate != null) {
        final elapsed = DateTime.now().toUtc().difference(latestDate.toUtc());
        if (!elapsed.isNegative && elapsed < const Duration(minutes: 1)) {
          throw const AnimeWitcherAccountException(
            'comment-cooldown',
            'Wait a moment before publishing another comment.',
          );
        }
      }

      await _firestore.createDocument(target.collectionPath, <String, dynamic>{
        'comment': comment,
        'likes': 0,
        'replies': 0,
        'user_id': profile.documentId,
        ...target.publishFields,
        if (spoiler) 'spoiler': true,
      }, token);
    });
  }

  Future<void> _publishReviewDocument({
    required AnimeWitcherCommentTarget target,
    required String reviewText,
    required String userId,
    required String token,
  }) async {
    final ownReviews = await _firestore.queryCommentsByUserInCollection(
      collectionPath: target.collectionPath,
      userId: userId,
      idToken: token,
      limit: 1,
    );
    if (ownReviews.isNotEmpty) {
      throw const AnimeWitcherAccountException(
        'review-exists',
        'You already wrote a review for this anime.',
      );
    }
    final animeId = (target.animeId ?? '').trim();
    await _firestore.createDocument(
      target.collectionPath,
      animeWitcherReviewWriteFields(
        reviewText: reviewText,
        userId: userId,
        animeId: animeId,
      ),
      token,
    );
  }

  /// Opens a report form bound to the viewer who selected the content.
  ///
  /// The original app writes one report per viewer under the discussion
  /// document. Using the same path on retry avoids creating duplicate reports.
  Future<void> Function(AnimeWitcherDiscussionReportReason) beginDiscussionReport(
    AnimeWitcherComment comment,
  ) {
    final profile = _profile;
    final generation = _sessionGeneration;
    if (profile == null || _session?.uid != profile.uid) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher to report a discussion.',
      );
    }
    if (!animeWitcherCanReportDiscussion(comment) ||
        !animeWitcherValidDiscussionReportId(profile.documentId) ||
        ownsComment(comment)) {
      throw const AnimeWitcherAccountException(
        'invalid-report-target',
        'This discussion cannot be reported.',
      );
    }

    void requireCurrentReporter() {
      if (_sessionGeneration != generation || !_isCurrentProfile(profile)) {
        throw const AnimeWitcherAccountException(
          'session-changed',
          'Your account changed. Close and reopen the report.',
        );
      }
    }

    return (reason) async {
      requireCurrentReporter();
      await _authenticated((token) async {
        requireCurrentReporter();
        // Ownership aliases may finish loading while the sheet is open.
        if (ownsComment(comment)) {
          throw const AnimeWitcherAccountException(
            'invalid-report-target',
            'You cannot report your own discussion.',
          );
        }
        await _firestore.setDocument(
          '${comment.path}/reports/${profile.documentId}',
          {'report': reason.name},
          token,
          merge: false,
        );
      });
      requireCurrentReporter();
    };
  }

  /// Prepares one form submission. No network call is made until the returned
  /// callback runs. Even after a lost response, retrying the form writes the
  /// same report ID rather than posting a second report.
  Future<void> Function(String) beginTitleReport(
    AnimeWitcherTitleReportTarget target,
  ) {
    final profile = _profile;
    final generation = _sessionGeneration;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'سجّل الدخول لإرسال بلاغ.',
      );
    }
    final reportId = randomFirestoreDocumentId();
    return (raw) async {
      final error = animeWitcherReportProblemError(raw);
      if (error != null) {
        throw AnimeWitcherAccountException('invalid-problem', error);
      }
      await _authenticated((token) {
        if (_sessionGeneration != generation || !_isCurrentProfile(profile)) {
          throw const AnimeWitcherAccountException(
            'session-changed',
            'تغيّر الحساب. افتح البلاغ من جديد.',
          );
        }
        return _firestore.setDocumentWithServerTimestamps(
          '${target.collection}/$reportId',
          {
            'id': reportId,
            target.catalogIdField: target.catalogId,
            'problem': raw.trim(),
          },
          token,
          serverTimestampFields: const {'date'},
          merge: false,
        );
      });
    };
  }

  // -------------------------------------------------------------------------
  // Anime ratings (`anime_list/{id}/ratings/{userDocId}`)
  // -------------------------------------------------------------------------

  Future<int?> loadAnimeUserRating(String animeId) async {
    final id = animeId.trim();
    final profile = _profile;
    if (id.isEmpty || profile == null || _session == null) return null;
    final document = await _authenticated(
      (token) => _firestore.getDocument(
        animeWitcherAnimeRatingPath(id, profile.documentId),
        token,
      ),
    );
    return _ratingValue(document?.fields['rate']);
  }

  Future<int?> saveAnimeUserRating(String animeId, int rate) async {
    final id = animeId.trim();
    if (id.isEmpty) {
      throw const AnimeWitcherAccountException(
        'invalid-anime',
        'Anime id is missing.',
      );
    }
    if (rate < 1 || rate > 10) {
      throw const AnimeWitcherAccountException(
        'invalid-rating',
        'Rating must be an integer from 1 to 10.',
      );
    }
    final profile = _requireSignedInProfile();
    final path = animeWitcherAnimeRatingPath(id, profile.documentId);
    await _authenticated(
      (token) => _firestore.setDocument(
        path,
        <String, dynamic>{'rate': rate},
        token,
        merge: true,
      ),
    );
    return rate;
  }

  Future<void> clearAnimeUserRating(String animeId) async {
    final id = animeId.trim();
    if (id.isEmpty) return;
    final profile = _requireSignedInProfile();
    final path = animeWitcherAnimeRatingPath(id, profile.documentId);
    await _authenticated((token) async {
      final existing = await _firestore.getDocument(path, token);
      if (existing == null) return;
      await _firestore.deleteDocument(path, token);
    });
  }

  // Episode reactions use rates, not the per-title ratings collection.
  // Bind reads and mutations to the same account across asynchronous refreshes.
  String _episodeVotePath(EpisodeRatingTarget target, Object owner) {
    final current = _animeMembershipOwner;
    if (current == null || current != owner) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The rating account has changed.',
      );
    }
    return target.votePath(current.documentId);
  }

  Future<EpisodeRating> loadEpisodeRating(
    EpisodeRatingTarget target, {
    required Object owner,
    CancelToken? cancelToken,
  }) async {
    final votePath = _episodeVotePath(target, owner);
    final rows = await _authenticated((token) {
      _episodeVotePath(target, owner);
      return _firestore.batchGetEpisodeRating(
        target.path,
        votePath,
        token,
        cancelToken: cancelToken,
      );
    });
    _episodeVotePath(target, owner);
    final episode = rows[target.path];
    final personal = rows[votePath];
    final vote = FirestoreValueCodec.decode(personal?['rate']);
    if (episode == null || (personal != null && vote == null)) {
      throw const FormatException('Missing episode or invalid vote');
    }
    return EpisodeRating.fromServer(
      FirestoreValueCodec.decode(episode['rate']),
      vote,
    );
  }

  Future<void> saveEpisodeRating(
    EpisodeRatingTarget target, {
    required Object owner,
    required int? rating,
  }) {
    if (rating != null) RangeError.checkValueInInterval(rating, 1, 5);
    return _authenticated((token) {
      final path = _episodeVotePath(target, owner);
      if (rating == null) return _firestore.deleteDocument(path, token);
      return _firestore.setDocumentWithServerTimestamps(
        path,
        {'rate': rating},
        token,
        serverTimestampFields: const {'date'},
        merge: false,
      );
    });
  }

  Future<int?> loadMangaUserRating(String mangaId) async {
    final id = mangaId.trim();
    final profile = _profile;
    if (id.isEmpty || profile == null || _session == null) return null;
    final document = await _authenticated(
      (token) => _firestore.getDocument(
        animeWitcherMangaRatingPath(id, profile.documentId),
        token,
      ),
    );
    return _ratingValue(document?.fields['rate']);
  }

  Future<int?> saveMangaUserRating(String mangaId, int rate) async {
    final id = mangaId.trim();
    if (id.isEmpty) {
      throw const AnimeWitcherAccountException(
        'invalid-manga',
        'Manga id is missing.',
      );
    }
    if (rate < 1 || rate > 10) {
      throw const AnimeWitcherAccountException(
        'invalid-rating',
        'Rating must be an integer from 1 to 10.',
      );
    }
    final profile = _requireSignedInProfile();
    final path = animeWitcherMangaRatingPath(id, profile.documentId);
    await _authenticated(
      (token) => _firestore.setDocument(
        path,
        <String, dynamic>{'rate': rate},
        token,
        merge: true,
      ),
    );
    return rate;
  }

  Future<void> clearMangaUserRating(String mangaId) async {
    final id = mangaId.trim();
    if (id.isEmpty) return;
    final profile = _requireSignedInProfile();
    final path = animeWitcherMangaRatingPath(id, profile.documentId);
    await _authenticated((token) async {
      final existing = await _firestore.getDocument(path, token);
      if (existing == null) return;
      await _firestore.deleteDocument(path, token);
    });
  }

  Future<bool> isAnimeReviewsClosed(String animeId) async {
    final id = animeId.trim();
    if (id.isEmpty) return false;
    try {
      if (_session != null) {
        final document = await _authenticated(
          (token) => _firestore.getDocument('anime_list/$id', token),
        );
        return document?.fields['reviews_closed'] == true;
      }
    } catch (_) {
      // Fall through to the details-document fields already on screen.
    }
    return false;
  }

  AnimeWitcherProfile _requireSignedInProfile() {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher before rating.',
      );
    }
    return profile;
  }

  int? _ratingValue(dynamic raw) {
    if (raw is num) {
      final value = raw.toInt();
      if (value < 1 || value > 10) return null;
      return value;
    }
    final parsed = int.tryParse(raw?.toString() ?? '');
    if (parsed == null || parsed < 1 || parsed > 10) return null;
    return parsed;
  }

  // -------------------------------------------------------------------------
  // Favorite characters
  // -------------------------------------------------------------------------

  Future<bool> isFavoriteCharacter(String characterId) async {
    final id = characterId.trim();
    final profile = _profile;
    if (id.isEmpty || profile == null || _session == null) return false;
    final document = await _authenticated(
      (token) => _firestore.getDocument(
        animeWitcherFavCharacterPath(profile.documentId, id),
        token,
      ),
    );
    return document != null;
  }

  Future<bool> toggleFavoriteCharacter(String characterId) async {
    final id = characterId.trim();
    final profile = _requireCharacterFavoriteProfile();
    if (id.isEmpty) {
      throw const AnimeWitcherAccountException(
        'invalid-character',
        'Character id is missing.',
      );
    }
    final path = animeWitcherFavCharacterPath(profile.documentId, id);
    return _authenticated((token) async {
      final existing = await _firestore.getDocument(path, token);
      if (existing != null) {
        await _firestore.deleteDocument(path, token);
        return false;
      }
      await _firestore.setDocumentWithServerTimestamps(
        path,
        animeWitcherFavoriteCharacterWriteFields(id),
        token,
        serverTimestampFields: const <String>{'date'},
        merge: true,
      );
      return true;
    });
  }

  Future<AnimeWitcherFavoriteCharacterPage> loadFavoriteCharacters({
    FirestoreDocument? cursor,
    int limit = animeWitcherFavoriteCharactersPageSize,
  }) async {
    final profile = _requireCharacterFavoriteProfile();
    return _authenticated((token) async {
      final documents = await _firestore.queryOrderedDocumentsPage(
        animeWitcherFavCharactersCollectionPath(profile.documentId),
        token,
        startAfter: cursor,
        limit: limit,
      );
      final items = <AnimeWitcherFavoriteCharacter>[];
      for (final document in documents) {
        var favorite = AnimeWitcherFavoriteCharacter.fromFields(
          document.id,
          document.fields,
        );
        if (favorite.needsDenorm) {
          favorite = await _hydrateFavoriteCharacter(
            favorite,
            token: token,
            userId: profile.documentId,
          );
        }
        items.add(favorite);
      }
      return AnimeWitcherFavoriteCharacterPage(
        items: items,
        cursor: documents.isEmpty ? cursor : documents.last,
        hasMore: documents.length >= limit,
      );
    });
  }

  Future<AnimeWitcherFavoriteCharacter> _hydrateFavoriteCharacter(
    AnimeWitcherFavoriteCharacter favorite, {
    required String token,
    required String userId,
  }) async {
    final character = await _firestore.getDocument(
      animeWitcherCharactersListPath(favorite.malId),
      token,
    );
    var hydrated = favorite;
    if (character != null) {
      final parsed = AnimeWitcherCharacterDocument.fromFields(
        favorite.malId,
        character.fields,
      );
      hydrated = favorite.copyWith(
        name: parsed.name.isNotEmpty ? parsed.name : favorite.name,
        imageUrl: parsed.imageUrl ?? favorite.imageUrl,
        likes: parsed.likes > 0 ? parsed.likes : favorite.likes,
        needsDenorm: false,
      );
    }
    await _firestore.patchDocument(
      animeWitcherFavCharacterPath(userId, favorite.malId),
      Map<String, dynamic>.from(animeWitcherFavoriteCharacterDenormTrigger),
      token,
    );
    return hydrated;
  }

  AnimeWitcherProfile _requireCharacterFavoriteProfile() {
    final profile = _profile;
    if (profile == null || _session == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to AnimeWitcher before managing favorite characters.',
      );
    }
    return profile;
  }

  /// Refreshes the Recently Watched list from AnimeWitcher's cloud data.
  ///
  /// The official app keeps playback state in continue_watching/stop_times and
  /// records the latest anime visit separately in last_watched.  Continue
  /// watching remains the authoritative source for the episode and resume
  /// position; last_watched supplies the ordering/date for this screen.
  Future<void> syncRecentWatched() async {
    if (!isSignedIn) return;
    final profile = _profile!;
    final generation = _sessionGeneration;
    bool isCurrent() =>
        generation == _sessionGeneration && _isCurrentProfile(profile);
    await _pendingStorageWrite;
    if (!isCurrent()) return;
    await _flushPendingLastWatchedDeletes(profile);
    if (!isCurrent()) return;

    // AnimeWitcher keeps last_watched as its own collection. It is the only
    // server source for Recently Watched; removing a continue_watching document
    // must never remove or reorder this history.
    final recentDocs = await _authenticated(
      (token) => _firestore.listDocuments(
        'users/${profile.documentId}/last_watched',
        token,
      ),
    );
    if (!isCurrent()) return;
    final ordered = _sortRecentHistoryDocuments(recentDocs);

    final localByAnime = <String, Map<String, dynamic>>{};
    for (final raw in _storage.getWatchHistory()) {
      final animeId = AnimeWitcherSyncIds.animeIdFromUrl(
        (raw['url'] ?? '').toString(),
      );
      if (animeId != null) localByAnime[animeId] = raw;
    }

    final known = <RecentHistoryUpdate>[];
    Future<void> applyKnown() async {
      if (known.isEmpty) return;
      await _storage.syncKnownRecentHistoryRows(
        known,
        accountUid: profile.uid,
        isCurrent: isCurrent,
      );
      known.clear();
    }

    for (final (recent, timestamp) in ordered) {
      if (!isCurrent()) return;
      final animeId = _optionalString(recent.fields['anime_id']) ?? recent.id;
      if (animeId.isEmpty) continue;
      final local = localByAnime[animeId];
      if (local != null) {
        final url = _optionalString(local['url']);
        if (url != null && timestamp > 0) {
          known.add((
            url: url,
            episodeUrl: _optionalString(local['lastEpisodeUrl']),
            timestamp: timestamp,
            position: _intValue(local['position']),
          ));
        }
        continue;
      }

      // Don't move local writes across a missing item's awaited catalog fetch.
      await applyKnown();
      if (!isCurrent()) return;
      final item = await _itemForAnimeId(animeId);
      if (item == null || !isCurrent()) continue;
      await _storage.saveProgress(
        item,
        0,
        0,
        timestamp: timestamp > 0
            ? timestamp
            : DateTime.now().millisecondsSinceEpoch,
        syncedAccountUid: profile.uid,
        syncedAt: timestamp > 0
            ? timestamp
            : DateTime.now().millisecondsSinceEpoch,
      );
    }
    await applyKnown();
  }

  Future<void> recordLastWatched({required MultimediaItem item}) async {
    if (!isSignedIn) return;
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    final profile = _profile;
    if (animeId == null || profile == null) return;
    await _enqueueProgressWrite(animeId, () async {
      if (!_isCurrentProfile(profile)) return;
      await _authenticated(
        (token) => _firestore.setDocumentWithServerTimestamps(
          'users/${profile.documentId}/last_watched/$animeId',
          <String, dynamic>{'anime_id': animeId},
          token,
          serverTimestampFields: const <String>{'date'},
        ),
      );
      if (!_isCurrentProfile(profile)) return;
      await _storage.markHistoryItemSynced(
        item.url,
        accountUid: profile.uid,
        syncedAt: DateTime.now().millisecondsSinceEpoch,
      );
    });
  }

  Future<void> removeLastWatched(String mainUrl) async {
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final profile = _profile;
    if (animeId == null || profile == null) return;
    final mutationId = _pendingMutationId(animeId);
    final revision = _nextMutationRevision();
    await _mutatePending(_pendingLastWatchedDeletesKey, (values) {
      values[mutationId] = <String, dynamic>{
        'anime_id': animeId,
        'owner_uid': profile.uid,
        'revision': revision,
      };
    });
    if (!isSignedIn) return;
    await _deleteLastWatchedRemote(animeId, profile);
    await _removePendingMutation(
      _pendingLastWatchedDeletesKey,
      mutationId,
      revision,
    );
  }

  Future<void> _deleteLastWatchedRemote(
    String animeId,
    AnimeWitcherProfile profile,
  ) {
    return _enqueueProgressWrite(animeId, () async {
      if (!_isCurrentProfile(profile)) return;
      await _authenticated(
        (token) => _firestore.deleteDocument(
          'users/${profile.documentId}/last_watched/$animeId',
          token,
        ),
      );
    });
  }

  Future<void> _flushPendingLastWatchedDeletes(
    AnimeWitcherProfile profile,
  ) async {
    final pending = _readPendingMutations(_pendingLastWatchedDeletesKey);
    for (final entry in pending.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mutation = entry.value;
      if (!_mutationBelongsToProfile(mutation, profile)) continue;
      final animeId = _optionalString(mutation['anime_id']);
      final revision = _optionalString(mutation['revision']);
      if (animeId == null || revision == null) continue;
      await _deleteLastWatchedRemote(animeId, profile);
      await _removePendingMutation(
        _pendingLastWatchedDeletesKey,
        entry.key,
        revision,
      );
    }
  }

  /// Refreshes the Recently Read manga list from AnimeWitcher's cloud
  /// `users/{profileId}/last_watched_manga` collection, matching Android v1.5.1.
  Future<void> syncRecentManga() async {
    if (!isSignedIn) return;
    final profile = _profile!;
    final generation = _sessionGeneration;
    bool isCurrent() =>
        generation == _sessionGeneration && _isCurrentProfile(profile);
    await _pendingStorageWrite;
    if (!isCurrent()) return;
    await _flushPendingLastWatchedMangaDeletes(profile);
    if (!isCurrent()) return;

    final recentDocs = await _authenticated(
      (token) => _firestore.listDocuments(
        'users/${profile.documentId}/last_watched_manga',
        token,
      ),
    );
    if (!isCurrent()) return;
    final ordered = _sortRecentHistoryDocuments(recentDocs);

    final localByManga = <String, Map<String, dynamic>>{};
    for (final raw in _storage.getWatchHistory()) {
      final url = (raw['url'] ?? '').toString();
      final mangaId = _mangaIdFromUrl(url);
      if (mangaId != null) localByManga[mangaId] = raw;
    }

    final known = <RecentHistoryUpdate>[];
    final missingDocs = <(FirestoreDocument doc, String mangaId, int timestamp)>[];
    for (final (recent, timestamp) in ordered) {
      final mangaId = _mangaIdFromListDocument(recent)?.trim() ?? '';
      if (mangaId.isEmpty) continue;
      final local = localByManga[mangaId];
      if (local != null) {
        final url = _optionalString(local['url']);
        if (url != null && timestamp > 0) {
          known.add((
            url: url,
            episodeUrl: _optionalString(local['lastEpisodeUrl']),
            timestamp: timestamp,
            position: _intValue(local['position']),
          ));
        }
        continue;
      }
      missingDocs.add((recent, mangaId, timestamp));
    }

    if (known.isNotEmpty) {
      await _storage.syncKnownRecentHistoryRows(
        known,
        accountUid: profile.uid,
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return;
    }

    if (missingDocs.isEmpty) return;

    // Resolve embedded manga data first; batch-fetch only un-migrated docs
    // from manga_list in a single :batchGet call.
    final resolvedById = <String, MultimediaItem>{};
    final uncachedIds = <String>[];
    for (final (doc, mangaId, _) in missingDocs) {
      final embedded = _mangaItemFromRemoteDocument(
        doc,
        mangaId,
        cached: _resolvedMangaCache[mangaId],
      );
      if (embedded != null) {
        resolvedById[mangaId] = embedded;
      } else {
        uncachedIds.add(mangaId);
      }
    }

    if (uncachedIds.isNotEmpty) {
      final fetched = await _authenticated(
        (token) => _firestore.fetchCatalogLibraryFields(
          uncachedIds,
          token,
          manga: true,
        ),
      );
      if (!isCurrent()) return;
      for (final entry in fetched.entries) {
        final mapped = _mangaItemFromFields(entry.value, entry.key);
        if (mapped != null) {
          _resolvedMangaCache[entry.key] = mapped;
          resolvedById[entry.key] = mapped;
        }
      }
    }

    for (final (_, mangaId, timestamp) in missingDocs) {
      if (!isCurrent()) return;
      final item = resolvedById[mangaId] ?? await _itemForMangaId(mangaId);
      if (item == null || !isCurrent()) continue;
      final effectiveTs = timestamp > 0
          ? timestamp
          : DateTime.now().millisecondsSinceEpoch;
      await _storage.saveProgress(
        item,
        0,
        0,
        timestamp: effectiveTs,
        syncedAccountUid: profile.uid,
        syncedAt: effectiveTs,
      );
    }
  }

  /// Records a manga visit in `users/{profileId}/last_watched_manga/{mangaId}`
  /// with a Firestore server timestamp `date`, matching Android v1.5.1.
  Future<void> recordLastWatchedManga({required MultimediaItem item}) async {
    if (!isSignedIn) return;
    final mangaId = _mangaIdFromItem(item);
    final profile = _profile;
    if (mangaId.isEmpty || profile == null) return;
    await _enqueueProgressWrite('manga:$mangaId', () async {
      if (!_isCurrentProfile(profile)) return;
      await _authenticated(
        (token) => _firestore.setDocumentWithServerTimestamps(
          'users/${profile.documentId}/last_watched_manga/$mangaId',
          const <String, dynamic>{},
          token,
          serverTimestampFields: const <String>{'date'},
          merge: false,
        ),
      );
      if (!_isCurrentProfile(profile)) return;
      await _storage.markHistoryItemSynced(
        item.url,
        accountUid: profile.uid,
        syncedAt: DateTime.now().millisecondsSinceEpoch,
      );
    });
  }

  Future<void> removeLastWatchedManga(String mainUrl) async {
    final mangaId = _mangaIdFromUrl(mainUrl);
    final profile = _profile;
    if (mangaId == null || profile == null) return;
    final mutationId = _pendingMutationId(mangaId);
    final revision = _nextMutationRevision();
    await _mutatePending(_pendingLastWatchedMangaDeletesKey, (values) {
      values[mutationId] = <String, dynamic>{
        'manga_id': mangaId,
        'owner_uid': profile.uid,
        'revision': revision,
      };
    });
    if (!isSignedIn) return;
    await _deleteLastWatchedMangaRemote(mangaId, profile);
    await _removePendingMutation(
      _pendingLastWatchedMangaDeletesKey,
      mutationId,
      revision,
    );
  }

  Future<void> _deleteLastWatchedMangaRemote(
    String mangaId,
    AnimeWitcherProfile profile,
  ) {
    return _enqueueProgressWrite('manga:$mangaId', () async {
      if (!_isCurrentProfile(profile)) return;
      await _authenticated(
        (token) => _firestore.deleteDocument(
          'users/${profile.documentId}/last_watched_manga/$mangaId',
          token,
        ),
      );
    });
  }

  Future<void> _flushPendingLastWatchedMangaDeletes(
    AnimeWitcherProfile profile,
  ) async {
    final pending = _readPendingMutations(_pendingLastWatchedMangaDeletesKey);
    for (final entry in pending.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mutation = entry.value;
      if (!_mutationBelongsToProfile(mutation, profile)) continue;
      final mangaId = _optionalString(mutation['manga_id']);
      final revision = _optionalString(mutation['revision']);
      if (mangaId == null || revision == null) continue;
      await _deleteLastWatchedMangaRemote(mangaId, profile);
      await _removePendingMutation(
        _pendingLastWatchedMangaDeletesKey,
        entry.key,
        revision,
      );
    }
  }

  Future<void> _observeSyncStage(
    String stage,
    Future<void> Function() operation,
  ) async {
    final elapsed = Stopwatch()..start();
    var succeeded = false;
    try {
      await operation();
      succeeded = true;
    } finally {
      _diagnostics.record('native.sync.stage', {
        'status': stage,
        'durationMs': elapsed.elapsedMilliseconds,
        'result': succeeded,
      });
    }
  }

  Future<void> syncAll({bool includeLibrary = true}) {
    if (!isSignedIn) return Future<void>.value();
    final active = _syncInFlight;
    if (active != null) return active;
    final profile = _profile!;

    final operation = () async {
      await Future.wait<void>(<Future<void>>[
        _observeSyncStage(
          'animeLibrary',
          includeLibrary
              ? _syncLibrary
              : () => _uploadPendingLibraryChanges(manga: false),
        ),
        _observeSyncStage(
          'mangaLibrary',
          includeLibrary
              ? _syncMangaLibrary
              : () => _uploadPendingLibraryChanges(manga: true),
        ),
        _observeSyncStage('watchedEpisodes', _syncWatchedEpisodes),
        _observeSyncStage('watchedManga', _syncWatchedMangaChapters),
        _observeSyncStage('continueWatching', _syncContinueWatching),
      ]);
      if (!_isCurrentProfile(profile)) return;
      _lastSyncAt = DateTime.now();
      await _storage.setString(
        _lastSyncKey(profile.uid),
        _lastSyncAt!.toUtc().toIso8601String(),
      );
    }();
    _syncInFlight = operation;
    return operation.whenComplete(() {
      if (identical(_syncInFlight, operation)) _syncInFlight = null;
    });
  }

  /// True while the native category update for a preview card is in flight.
  bool hasPendingAnimeLibraryChange(String id) =>
      _libraryWriteQueues.containsKey(id);

  /// Only the canonical list categories for the displayed Home preview.
  /// Do not hydrate library cards or infer favorites from these documents.
  Future<Set<String>> fetchWatchingAnimeIds(
    Set<String> animeIds, {
    required CancelToken cancelToken,
  }) async {
    final profile = _profile;
    final owner = _animeMembershipOwner;
    if (profile == null || owner == null || cancelToken.isCancelled) {
      return const {};
    }
    final watching = <String>{};
    final missing = <String>[];
    final inFlight = <String, Future<AnimeLibraryCategoryAnswer?>>{};
    // The existing Home preview contains at most ten distinct titles. Keep
    // this lookup bounded if another presentation caller grows that list.
    for (final id
        in animeIds
            .where((id) => id.isNotEmpty && !id.contains('/'))
            .take(30)) {
      if (hasPendingAnimeLibraryChange(id)) continue;
      final cached = peekAnimeLibraryMembership(
        AnimeWitcherSyncIds.mainUrl(id),
      );
      if (cached != null) {
        if (cached.category == LibraryCategory.watching) watching.add(id);
      } else if (_animeMembershipReads[(owner: owner, id: id)]
          case final read?) {
        // A Details page already has this category on the way. Do not fetch
        // it twice or wait for its separate favorite lookup.
        inFlight[id] = read.category;
      } else {
        missing.add(id);
      }
    }
    if (missing.isEmpty && inFlight.isEmpty) return watching;

    bool isCurrent() =>
        owner == _animeMembershipOwner && !cancelToken.isCancelled;
    void addWatching(String id, LibraryCategory? category) {
      if (isCurrent() &&
          category == LibraryCategory.watching &&
          !hasPendingAnimeLibraryChange(id)) {
        watching.add(id);
      }
    }

    Future<void> readCanonicalBatch() async {
      final prefix = 'users/${profile.documentId}/user_anime/';
      final documents = await _authenticated((token) {
        if (!isCurrent()) {
          return Future.value(const <String, Map<String, dynamic>?>{});
        }
        return _firestore.batchGetAnimeLibraryCategories(
          [for (final id in missing) '$prefix$id'],
          token,
          cancelToken: cancelToken,
        );
      });
      if (!isCurrent()) return;
      // Every title still reads the current pending-delete journal. This
      // synchronous batch can reuse its decoded rows only while the exact
      // text stays unchanged, without retaining them across requests.
      String? lastJournalRaw;
      Map<String, Map<String, dynamic>>? lastJournalRows;
      Map<String, Map<String, dynamic>> readPendingRows() {
        final raw = _storage.getString(_pendingLibraryDeletesKey);
        if (raw == lastJournalRaw) {
          final cached = lastJournalRows;
          if (cached != null) return cached;
        }
        lastJournalRows = null;
        lastJournalRaw = null;
        final rows = _tryDecodePendingMutations(raw) ??
            <String, Map<String, dynamic>>{};
        lastJournalRaw = raw;
        return lastJournalRows = rows;
      }

      for (final id in missing) {
        final fields = documents['$prefix$id'];
        if (fields == null) continue;
        final answer = _resolveLibraryMembership(
          id,
          profile,
          manga: false,
          categoryFields: FirestoreValueCodec.decodeFields(fields),
          favoriteExists: false,
          readPendingRows: readPendingRows,
        );
        addWatching(id, answer.category);
      }
    }

    try {
      await Future.wait<void>([
        if (missing.isNotEmpty) readCanonicalBatch(),
        for (final MapEntry(key: id, value: read) in inFlight.entries)
          read.then((answer) => addWatching(id, answer?.category)),
      ]).timeout(const Duration(seconds: 5));
    } on TimeoutException {
      if (!cancelToken.isCancelled) {
        cancelToken.cancel('Home list lookup timed out.');
      }
      return owner == _animeMembershipOwner
          ? Set.unmodifiable(watching)
          : const {};
    } catch (_) {
      // An unavailable membership lookup is not a Home loading/error state.
    }
    return isCurrent() ? Set.unmodifiable(watching) : const {};
  }

  /// Read counts independently of library posters. Hide-empty filters need
  /// confirmed server totals even for shelves the user has never opened.
  Future<Map<LibraryCategory, int>> fetchLibraryCounts({
    bool manga = false,
  }) async {
    final profile = _profile;
    if (!isSignedIn || profile == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to load the library.',
      );
    }
    final generation = _sessionGeneration;
    await _awaitPendingLibraryWrites();
    if (!_isCurrentProfile(profile) || generation != _sessionGeneration) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed.',
      );
    }
    final mediaKindKey = manga ? 'manga' : 'anime';
    final cachedCounts = _storage.getCachedLibraryCounts(
      providerKey: 'native',
      accountKey: profile.uid,
      mediaKindKey: mediaKindKey,
    );
    final values = await _authenticated<List<int?>>((token) async {
      var anySucceeded = false;
      Object? lastError;
      final results = await Future.wait([
        for (final category in LibraryCategory.values)
          _firestore
              .countLibraryDocuments(
                'users/${profile.documentId}/'
                '${category == LibraryCategory.favorite ? 'fav' : 'user'}_'
                '${manga ? 'manga' : 'anime'}',
                token,
                type: category == LibraryCategory.favorite
                    ? null
                    : _cloudType(category),
              )
              .then<int?>((count) {
                anySucceeded = true;
                return count;
              })
              .catchError((Object error) {
                lastError = error;
                return cachedCounts[category.storageKey];
              }),
      ]);
      if (!anySucceeded && lastError != null) {
        throw lastError!;
      }
      return results;
    });
    if (!_isCurrentProfile(profile) || generation != _sessionGeneration) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed.',
      );
    }
    final counts = <LibraryCategory, int>{
      for (var index = 0; index < LibraryCategory.values.length; index++)
        if (values[index] case final int total)
          LibraryCategory.values[index]: total,
    };
    if (counts.isNotEmpty) {
      await _storage.setCachedLibraryCounts(
        providerKey: 'native',
        accountKey: profile.uid,
        mediaKindKey: mediaKindKey,
        counts: {
          for (final entry in counts.entries) entry.key.storageKey: entry.value,
        },
      );
    }
    return counts;
  }

  /// Reads one shelf without interpreting absent documents as deletions or
  /// changing local category/favorite state. Full reconciliation stays explicit.
  Future<AnimeWitcherLibraryPage> fetchLibraryPage({
    required LibraryCategory category,
    bool manga = false,
    AnimeWitcherLibraryCursor? cursor,
  }) async {
    final profile = _profile;
    if (profile == null || !isSignedIn) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to load the library.',
      );
    }
    final generation = _sessionGeneration;
    if (cursor != null &&
        (cursor.uid != profile.uid ||
            cursor.profileId != profile.documentId ||
            cursor.generation != generation ||
            cursor.category != category ||
            cursor.manga != manga)) {
      throw ArgumentError('Cursor belongs to another account or shelf');
    }
    await _awaitPendingLibraryWrites();
    if (!_isCurrentProfile(profile) || generation != _sessionGeneration) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed.',
      );
    }
    final favorite = category == LibraryCategory.favorite;
    final collection =
        '${favorite ? 'fav' : 'user'}_${manga ? 'manga' : 'anime'}';
    final path = 'users/${profile.documentId}/$collection';
    final type = favorite ? null : _cloudType(category);
    final (total, docs, totalIsConfirmed) = await _authenticated((
      token,
    ) async {
      final docsFuture = _firestore.queryLibraryDocumentsPage(
        path,
        token,
        type: type,
        startAfter: cursor?.document,
        limit: 30,
      );
      if (cursor != null) {
        return (cursor.total, await docsFuture, cursor.totalIsConfirmed);
      }
      final countFuture = _firestore
          .countLibraryDocuments(path, token, type: type)
          .then<int?>((value) => value)
          .catchError((Object _) => null);
      final pageDocs = await docsFuture;
      if (pageDocs.length < 30) {
        // The first page already contains the entire shelf; avoid waiting on
        // the aggregation round-trip.
        unawaited(countFuture);
        return (pageDocs.length, pageDocs, true);
      }
      final counted = await countFuture;
      final effectiveTotal =
          counted ??
          (_storage.getCachedLibraryCounts(
                providerKey: 'native',
                accountKey: profile.uid,
                mediaKindKey: manga ? 'manga' : 'anime',
              )[category.storageKey] ??
              pageDocs.length);
      return (effectiveTotal, pageDocs, counted != null);
    });
    final pendingDeletes = {
      for (final mutation in _readPendingMutations(
        manga ? _pendingMangaLibraryDeletesKey : _pendingLibraryDeletesKey,
      ).values)
        if (_mutationBelongsToProfile(mutation, profile) &&
            mutation[favorite ? 'keep_favorite' : 'keep_category'] != true)
          if (mutation[manga ? 'manga_id' : 'anime_id'] case final String id)
            id,
    };
    String? mediaIdFromDocument(FirestoreDocument doc) => manga
        ? (favorite ? _mangaIdFromFavorite(doc) : _mangaIdFromListDocument(doc))
        : (favorite
              ? _animeIdFromFavorite(doc)
              : _animeIdFromListDocument(doc));
    final visibleDocs = pendingDeletes.isEmpty
        ? docs
        : docs
              .where(
                (doc) => !pendingDeletes.contains(mediaIdFromDocument(doc)),
              )
              .toList();
    final visibleTotal = (total - (docs.length - visibleDocs.length)).clamp(
      0,
      total,
    );
    final localById =
        _storage.tryProjectLibraryFallbackCards(
          neededIds: visibleDocs.map(mediaIdFromDocument),
          idFor: (url, type) {
            if ((type == MultimediaContentType.manga) != manga) return null;
            // Persisted card hydration has no syncData; the legacy fallback below
            // still reads that field for other StorageService implementations.
            return manga
                ? _mangaIdFromUrl(url)
                : AnimeWitcherSyncIds.animeIdFromUrl(url);
          },
        ) ??
        _fullLocalLibraryFallbacks(manga: manga);
    final hqPosters = !manga && _storage.isHighQualityPostersEnabled();
    final resolvedById = <String, MultimediaItem>{};
    final largePosters = <String, String>{};
    final unresolvedIds = <String>{};
    final missingPosterIds = <String>{};

    for (final doc in visibleDocs) {
      final id = mediaIdFromDocument(doc);
      if (id == null) continue;
      final item = manga
          ? _mangaItemFromRemoteDocument(
              doc,
              id,
              isFavorite: favorite,
              cached: localById[id] ?? _resolvedMangaCache[id],
            )
          : _animeItemFromRemoteDocument(
              doc,
              id,
              isFavorite: favorite,
              cached: localById[id] ?? _resolvedAnimeCache[id],
            );
      if (item != null) {
        resolvedById[id] = item;
        if (hqPosters) {
          final embedded = _largeLibraryPoster(doc.fields);
          if (embedded.isNotEmpty) {
            largePosters[id] = embedded;
          } else if (_libraryLargePosterCache.containsKey(id)) {
            if (_libraryLargePosterCache[id] case final String cached) {
              largePosters[id] = cached;
            }
          } else {
            missingPosterIds.add(id);
          }
        }
      } else {
        unresolvedIds.add(id);
      }
    }

    // Run legacy catalog card resolution and HQ poster upgrades in parallel
    // using single masked Firestore :batchGet requests instead of up to 30
    // full-document GETs.
    final parallelLookups = <Future<void>>[];
    if (unresolvedIds.isNotEmpty) {
      parallelLookups.add(() async {
        final ids = unresolvedIds.toList(growable: false);
        try {
          final catalog = await _authenticated(
            (token) => _firestore.fetchCatalogLibraryFields(
              ids,
              token,
              manga: manga,
            ),
          );
          if (!_isCurrentProfile(profile) || generation != _sessionGeneration) {
            throw const AnimeWitcherAccountException(
              'session-changed',
              'The active account changed.',
            );
          }
          for (final id in ids) {
            final fields = catalog[id];
            if (fields == null) continue;
            final mapped = manga
                ? _mangaItemFromFields(fields, id)
                : _animeItemFromCatalogFields(fields, id);
            if (mapped != null) {
              if (manga) {
                _resolvedMangaCache[id] = mapped;
              } else {
                _resolvedAnimeCache[id] = mapped;
                if (hqPosters) {
                  final poster = _largeLibraryPoster(fields);
                  _libraryLargePosterCache[id] = poster.isEmpty ? null : poster;
                  if (poster.isNotEmpty) largePosters[id] = poster;
                }
              }
              resolvedById[id] = mapped;
            }
          }
        } on AnimeWitcherAccountException {
          rethrow;
        } catch (_) {
          // Fallback to concurrent individual GETs if batchGet is unavailable.
          final fallback = await Future.wait(
            ids.map((id) async {
              final item = manga
                  ? await _itemForMangaId(id)
                  : await _itemForAnimeId(id);
              return (id, item);
            }),
          );
          for (final (id, item) in fallback) {
            if (item != null) resolvedById[id] = item;
          }
        }
      }());
    }
    if (missingPosterIds.isNotEmpty) {
      parallelLookups.add(() async {
        try {
          // One masked catalog read for the visible cards; keep the timeout
          // short so a slow poster endpoint never delays the library page.
          final catalog = await _authenticated(
            (token) => _firestore.fetchCatalogPosterFields(
              missingPosterIds.toList(growable: false),
              token,
            ),
          ).timeout(const Duration(seconds: 2));
          if (!_isCurrentProfile(profile) || generation != _sessionGeneration) {
            throw const AnimeWitcherAccountException(
              'session-changed',
              'The active account changed.',
            );
          }
          for (final id in missingPosterIds) {
            final poster = _largeLibraryPoster(catalog[id] ?? const {});
            _libraryLargePosterCache[id] = poster.isEmpty ? null : poster;
            if (poster.isNotEmpty) largePosters[id] = poster;
          }
        } on AnimeWitcherAccountException {
          rethrow;
        } catch (_) {
          // Offline or slow: use the shelf's embedded poster immediately.
        }
      }());
    }
    if (parallelLookups.isNotEmpty) {
      await Future.wait(parallelLookups);
    }

    final resolved = <MultimediaItem>[];
    for (final doc in visibleDocs) {
      final id = mediaIdFromDocument(doc);
      if (id == null) continue;
      final item = resolvedById[id];
      if (item == null) continue;
      final poster = largePosters[id];
      if (!manga && poster != null) {
        final upgraded = item.copyWith(
          posterUrl: poster,
          fullPosterUrl: poster,
        );
        _resolvedAnimeCache[id] = upgraded;
        resolved.add(upgraded);
      } else {
        resolved.add(item);
      }
    }
    if (!_isCurrentProfile(profile) || generation != _sessionGeneration) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed.',
      );
    }
    if (cursor == null) {
      unawaited(
        _storage.setCachedLibraryCounts(
          providerKey: 'native',
          accountKey: profile.uid,
          mediaKindKey: manga ? 'manga' : 'anime',
          counts: {category.storageKey: visibleTotal},
        ),
      );
    }
    return AnimeWitcherLibraryPage(
      items: List.unmodifiable(resolved),
      total: visibleTotal,
      incomplete: resolved.length < visibleDocs.length,
      nextCursor:
          docs.length < 30 ||
              ((manga || category != LibraryCategory.watching || totalIsConfirmed) &&
                  (cursor?.loaded ?? 0) + docs.length >= total)
          ? null
          : AnimeWitcherLibraryCursor._(
              docs.last,
              profile.uid,
              profile.documentId,
              generation,
              category,
              manga,
              total,
              (cursor?.loaded ?? 0) + docs.length,
              totalIsConfirmed,
            ),
    );
  }

  _AnimeMembershipKey? _animeMembershipKey(String? id) {
    final owner = _animeMembershipOwner;
    return id == null || owner == null ? null : (owner: owner, id: id);
  }

  /// Already known membership for this active account and title only. A null
  /// result means unknown, while a non-null empty result was confirmed by a read.
  LibraryMembership? peekAnimeLibraryMembership(String url) {
    final key = _animeMembershipKey(AnimeWitcherSyncIds.animeIdFromUrl(url));
    if (key == null || _libraryWriteQueues.containsKey(key.id)) return null;
    final known = _animeMembershipValues[key];
    if (known != null) {
      if (known.expiresAt.isAfter(DateTime.now())) return known.value;
      _animeMembershipValues.remove(key);
    }
    // Older disk rows record the UID but not which legacy profile document
    // supplied them. Don't guess when more than one is known for the UID.
    if (_ownedProfileDocumentIds.length > 1) return null;
    try {
      final local = _storage.peekOwnedAnimeLibraryMembership(
        AnimeWitcherSyncIds.mainUrl(key.id),
        accountUid: key.owner.uid,
      );
      if (local == null) return null;
      final pending = _readPendingMutations(
        _pendingLibraryDeletesKey,
      )[_pendingMutationId(key.id)];
      return pending != null && _mutationBelongsToProfile(pending, _profile!)
          ? null
          : local;
    } catch (_) {
      // A damaged/closing local store is a cache miss, not a route error.
      return null;
    }
  }

  AnimeLibraryRead _trackAnimeMembershipRead(
    _AnimeMembershipKey key,
    Future<LibraryMembership?> Function(
      void Function(AnimeLibraryCategoryAnswer) onCategory,
    )
    load,
  ) {
    final running = _animeMembershipReads[key];
    if (running != null) return running;
    final category = Completer<AnimeLibraryCategoryAnswer?>();
    late final Future<LibraryMembership?> operation;
    bool ownsRead() =>
        identical(_animeMembershipReads[key]?.membership, operation);
    bool canPublish() => _animeMembershipOwner == key.owner && ownsRead();
    void publishCategory(AnimeLibraryCategoryAnswer value) {
      if (!category.isCompleted && canPublish()) category.complete(value);
    }

    operation =
        Future<LibraryMembership?>.microtask(() => load(publishCategory))
            .then<LibraryMembership?>(
              (value) {
                if (!canPublish()) return null;
                if (value != null) {
                  publishCategory((category: value.category));
                  _animeMembershipValues.remove(key);
                  _animeMembershipValues[key] = (
                    value: value,
                    expiresAt: DateTime.now().add(const Duration(minutes: 2)),
                  );
                  if (_animeMembershipValues.length > 128) {
                    _animeMembershipValues.remove(
                      _animeMembershipValues.keys.first,
                    );
                  }
                }
                return value;
              },
              onError: (Object error, StackTrace stack) {
                if (!canPublish()) return null;
                Error.throwWithStackTrace(error, stack);
              },
            )
            .whenComplete(() {
              if (!category.isCompleted) category.complete(null);
              if (ownsRead()) {
                _animeMembershipReads.remove(key);
                _animePageReads.remove(key);
              }
            });
    return _animeMembershipReads[key] = (
      category: category.future,
      membership: operation,
    );
  }

  void _reportAnimeListCategory(
    void Function(AnimeLibraryCategoryAnswer) report,
    String id,
    AnimeWitcherProfile profile,
    Map<String, dynamic>? fields,
  ) {
    final answer = _resolveLibraryMembership(
      id,
      profile,
      manga: false,
      categoryFields: fields,
      favoriteExists: false,
    );
    report((category: answer.category));
  }

  /// The catalog future is independent from any legacy membership probes.
  AnimePageRead? startAnimePageRead(String url) {
    final key = _animeMembershipKey(AnimeWitcherSyncIds.animeIdFromUrl(url));
    if (key == null) return null;
    final running = _animePageReads[key];
    if (running != null) return running;
    // Do not duplicate the private reads when a point lookup started first.
    // The caller can load the public catalog normally and join that lookup.
    if (_animeMembershipReads.containsKey(key)) return null;
    final id = key.id;
    final profile = _profile!;
    bool isCurrent() => _animeMembershipOwner == key.owner;
    Future<T> authenticatedForPage<T>(Future<T> Function(String) read) =>
        _authenticated((token) {
          if (!isCurrent()) {
            throw const AnimeWitcherAccountException(
              'session-changed',
              'The active account changed.',
            );
          }
          return read(token);
        });
    final catalog = 'anime_list/$id';
    final lists = 'users/${profile.documentId}/user_anime';
    final favorites = 'users/${profile.documentId}/fav_anime';
    final listDoc = '$lists/$id';
    final favoriteDoc = '$favorites/$id';
    final pendingAtStart = _libraryWriteQueues[id] != null;
    final cancel = CancelToken();
    final batch = () async {
      try {
        return await authenticatedForPage(
          (token) => _firestore.batchGetAnimePage(
            [catalog, listDoc, favoriteDoc],
            token,
            cancelToken: cancel,
          ),
        ).timeout(const Duration(seconds: 5));
      } on TimeoutException {
        cancel.cancel('Anime details batch timed out.');
        return null;
      } catch (_) {
        // Keep the existing public details and private lookup as fallbacks.
        return null;
      }
    }();
    final read = _trackAnimeMembershipRead(key, (publishCategory) async {
      final rows = await batch;
      if (!isCurrent()) return null;
      if (rows == null || pendingAtStart || _libraryWriteQueues[id] != null) {
        return _fetchLibraryMembership(
          id,
          manga: false,
          onAnimeCategory: publishCategory,
        );
      }
      final category = rows[listDoc];
      final favorite = rows[favoriteDoc];
      // Match AnimeWitcher Android v1.5.1: user_anime uses the anime doc ID
      // directly (users/{uid}/user_anime/{id}), while fav_anime may use an
      // auto-generated ID with anime_doc_id = "anime_list/{id}".
      final favoriteExists = favorite != null
          ? Future<bool>.value(true)
          : authenticatedForPage(
              (token) => _firestore.findLibraryDocument(
                favorites,
                id,
                token,
                favorite: true,
                canonicalKnownMissing: true,
              ),
            ).then((doc) => doc != null);
      final fields = category == null
          ? null
          : FirestoreValueCodec.decodeFields(category);
      final categoryFields = Future<Map<String, dynamic>?>.value(fields).then((
        resolved,
      ) {
        if (isCurrent()) {
          _reportAnimeListCategory(publishCategory, id, profile, resolved);
        }
        return resolved;
      });
      final (resolvedFields, hasFavorite) = await (
        categoryFields,
        favoriteExists,
      ).wait;
      if (!isCurrent()) return null;
      return _resolveLibraryMembership(
        id,
        profile,
        manga: false,
        categoryFields: resolvedFields,
        favoriteExists: hasFavorite,
      );
    });
    return _animePageReads[key] = (
      catalog: batch.then((rows) => rows?[catalog]),
      category: read.category,
      membership: read.membership,
    );
  }

  Map<String, MultimediaItem> _fullLocalLibraryFallbacks({
    required bool manga,
  }) {
    final result = <String, MultimediaItem>{};
    for (final item in _storage.getLibraryItems()) {
      if ((item.contentType == MultimediaContentType.manga) != manga) continue;
      final id = manga
          ? _mangaIdFromItem(item)
          : AnimeWitcherSyncIds.animeIdFromUrl(item.url);
      if (id != null && id.isNotEmpty) result[id] = item;
    }
    return result;
  }

  AnimeLibraryRead? startAnimeLibraryRead(String url) {
    final key = _animeMembershipKey(AnimeWitcherSyncIds.animeIdFromUrl(url));
    if (key == null) return null;
    return _trackAnimeMembershipRead(
      key,
      (publishCategory) => _fetchLibraryMembership(
        key.id,
        manga: false,
        onAnimeCategory: publishCategory,
      ),
    );
  }

  Future<LibraryMembership?> fetchAnimeLibraryMembership(String url) =>
      startAnimeLibraryRead(url)?.membership ??
      Future<LibraryMembership?>.value();

  Future<LibraryMembership?> fetchMangaLibraryMembership(MultimediaItem item) =>
      _fetchLibraryMembership(_mangaIdFromItem(item), manga: true);

  Future<LibraryMembership?> _fetchLibraryMembership(
    String? id, {
    required bool manga,
    void Function(AnimeLibraryCategoryAnswer)? onAnimeCategory,
  }) async {
    final profile = _profile;
    if (id == null || id.isEmpty || profile == null || !isSignedIn) return null;
    final generation = _sessionGeneration;
    final pendingWrite = _libraryWriteQueues[manga ? 'manga:$id' : id];
    if (pendingWrite != null) {
      try {
        await pendingWrite.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        return null;
      } catch (_) {
        // Read the server state after a failed write.
      }
    }
    if (!_isCurrentProfile(profile) || generation != _sessionGeneration)
      return null;
    final media = manga ? 'manga' : 'anime';
    final root = 'users/${profile.documentId}';
    final docs = await _authenticated((token) {
      final category = _firestore.findLibraryDocument(
        '$root/user_$media',
        id,
        token,
        favorite: false,
        manga: manga,
      );
      return Future.wait([
        if (onAnimeCategory == null)
          category
        else
          category.then((doc) {
            if (_isCurrentProfile(profile) &&
                generation == _sessionGeneration) {
              _reportAnimeListCategory(
                onAnimeCategory,
                id,
                profile,
                doc?.fields,
              );
            }
            return doc;
          }),
        _firestore.findLibraryDocument(
          '$root/fav_$media',
          id,
          token,
          favorite: true,
          manga: manga,
        ),
      ]);
    });
    if (!_isCurrentProfile(profile) || generation != _sessionGeneration)
      return null;
    return _resolveLibraryMembership(
      id,
      profile,
      manga: manga,
      categoryFields: docs.first?.fields,
      favoriteExists: docs.last != null,
    );
  }

  LibraryMembership _resolveLibraryMembership(
    String id,
    AnimeWitcherProfile profile, {
    required bool manga,
    required Map<String, dynamic>? categoryFields,
    required bool favoriteExists,
    Map<String, Map<String, dynamic>> Function()? readPendingRows,
  }) {
    final pending = (readPendingRows?.call() ??
        _readPendingMutations(
          manga ? _pendingMangaLibraryDeletesKey : _pendingLibraryDeletesKey,
        ))[_pendingMutationId(id)];
    final deleting =
        pending != null && _mutationBelongsToProfile(pending, profile);
    return (
      category:
          (deleting && pending['keep_category'] != true) ||
              categoryFields == null
          ? null
          : _categoryFromCloudType(categoryFields['type']),
      favorite:
          favoriteExists && (!deleting || pending['keep_favorite'] == true),
    );
  }

  /// Fetches only the cloud-backed library collection for the visible media
  /// type, not the entire account (watched chapters, history, progress, etc).
  /// The existing conflict resolver, pending deletes and local cache remain
  /// in charge of protecting offline edits and account changes.
  Future<void> refreshLibraryForDisplay({bool manga = false}) {
    if (!isSignedIn || _profile == null) return Future<void>.value();
    final accountSync = _syncInFlight;
    if (accountSync != null) return accountSync;
    // Never reuse a previous account's unfinished GET after an account switch.
    final key = '${_profile!.uid}:${manga ? 'manga' : 'anime'}';
    final running = _displayLibraryInFlight[key];
    if (running != null) return running;
    final operation = manga ? _syncMangaLibrary() : _syncLibrary();
    _displayLibraryInFlight[key] = operation;
    return operation.whenComplete(() {
      if (identical(_displayLibraryInFlight[key], operation)) {
        _displayLibraryInFlight.remove(key);
      }
    });
  }

  Future<AnimeWitcherProfile> _resolveProfile(
    AnimeWitcherSession session, {
    required bool createIfMissing,
    String? requestedUserName,
  }) async {
    final matches = await _authenticated(
      (token) => _firestore.queryByStringField(
        collectionId: 'users',
        field: 'uid',
        value: session.uid,
        idToken: token,
        limit: 2,
      ),
    );
    _ownedProfileDocumentIds
      ..clear()
      ..addAll(matches.map((document) => document.id));

    FirestoreDocument document;
    if (matches.isNotEmpty) {
      document = await _selectActiveProfileDocument(session, matches);
    } else {
      if (!createIfMissing) {
        throw const AnimeWitcherAccountException(
          'profile-not-found',
          'The AnimeWitcher profile could not be found.',
        );
      }
      final fields = _newUserFields(
        session,
        requestedUserName: requestedUserName,
      );
      document = await _authenticated(
        (token) => _firestore.createDocumentWithServerTimestamps(
          'users',
          fields,
          token,
          documentId: session.uid,
          serverTimestampFields: const <String>{'registration_date'},
        ),
      );
      _ownedProfileDocumentIds.add(document.id);
    }
    if (matches.length > 1 && kDebugMode) {
      // The official client warns about this legacy condition. Continue with
      // the document that owns the account's active data instead of locking
      // the user out of profile and comment management.
      debugPrint(
        '[AnimeWitcherAccount] Multiple profiles found for ${session.uid}; '
        'using ${document.id}.',
      );
    }

    final fields = document.fields;
    if (fields['banned'] == true) {
      throw const AnimeWitcherAccountException(
        'account-banned',
        'This AnimeWitcher account has been suspended.',
      );
    }
    final resolvedUid = (fields['uid'] ?? session.uid).toString();
    _cacheProfileLibraryStatistics(resolvedUid, fields);
    return AnimeWitcherProfile(
      documentId: document.id,
      uid: resolvedUid,
      signInMethod: session.signInMethod,
      // Firebase Auth is authoritative after a verified email change. The
      // official client asynchronously copies it back to Firestore.
      email: session.email ?? _optionalString(fields['email']),
      userName:
          _optionalString(fields['user_name']) ??
          requestedUserName ??
          session.displayName ??
          _emailName(session.email),
      photoUrl: _optionalString(fields['pic_uri']) ?? session.photoUrl,
      coverUrl: _optionalString(fields['cover_uri']),
      bio: _optionalString(fields['bio']),
      country: _optionalString(fields['country']),
      birthYear: _optionalString(fields['birth_date']),
      privacySettings: AnimeWitcherPrivacySettings.fromJson(fields['settings']),
      providerIds: session.providerIds.isEmpty
          ? const <String>['password']
          : session.providerIds,
    );
  }

  Future<FirestoreDocument> _selectActiveProfileDocument(
    AnimeWitcherSession session,
    List<FirestoreDocument> matches,
  ) async {
    if (matches.length == 1) return matches.first;

    // A legacy duplicate can have the same Auth UID and email while only one
    // document owns the account's real comments. Prefer the document with the
    // latest activity; this also restores the same concrete ID that the
    // official client keeps in `user_doc_id` on an already signed-in device.
    final latestComments = await _authenticated(
      (token) => Future.wait<FirestoreDocument?>(
        matches.map((document) async {
          try {
            return await _firestore.latestCommentByUser(
              userId: document.id,
              idToken: token,
            );
          } catch (_) {
            return null;
          }
        }),
      ),
    );
    var activeIndex = -1;
    DateTime? activeDate;
    for (var index = 0; index < latestComments.length; index++) {
      final date = _dateValue(latestComments[index]?.fields['date']);
      if (date != null && (activeDate == null || date.isAfter(activeDate))) {
        activeIndex = index;
        activeDate = date;
      }
    }
    if (activeIndex >= 0) return matches[activeIndex];

    final cached = _profile;
    if (cached != null && cached.uid == session.uid) {
      for (final document in matches) {
        if (document.id == cached.documentId) return document;
      }
    }

    // With no social activity, the oldest profile is the best representation
    // of the pre-duplication account. Fall back to Firestore's first result if
    // legacy documents do not carry a registration timestamp.
    FirestoreDocument? oldest;
    DateTime? oldestDate;
    for (final document in matches) {
      final date = _dateValue(document.fields['registration_date']);
      if (date != null && (oldestDate == null || date.isBefore(oldestDate))) {
        oldest = document;
        oldestDate = date;
      }
    }
    return oldest ?? matches.first;
  }

  Map<String, dynamic> _newUserFields(
    AnimeWitcherSession session, {
    String? requestedUserName,
  }) {
    final userName = requestedUserName?.trim().isNotEmpty == true
        ? requestedUserName!.trim()
        : session.displayName ?? _emailName(session.email);
    return <String, dynamic>{
      'uid': session.uid,
      'email': session.email ?? '',
      'user_name': userName,
      'pic_uri': session.photoUrl ?? '',
      'sign_in_method': 'password',
      'banned': false,
      'settings': <String, dynamic>{
        'show_ads': true,
        'all_episodes_notif': true,
        'new_episodes_notif': 'الكل',
        'save_watched_episodes': true,
        'hide_ecchi_anime': false,
        'show_reviews_to_users': true,
        'show_comments_to_users': true,
        'news_notif': true,
        'show_fav_to_users': true,
        'comments_notif': true,
        'reviews_notif': true,
      },
      'statistics': <String, dynamic>{
        'episodes_views': 0,
        'movies_views': 0,
        'total_time': 0,
        'reviews': 0,
        'comments': 0,
        'not_seen_notif': 0,
      },
      'statistics_user_anime': <String, dynamic>{
        'completed': 0,
        'noWatching': 0,
        'onHold': 0,
        'pin': 0,
        'watching': 0,
        'ztotal': 0,
      },
      'statistics_user_manga': <String, dynamic>{
        'completed': 0,
        'noWatching': 0,
        'onHold': 0,
        'pin': 0,
        'watching': 0,
        'ztotal': 0,
      },
    };
  }

  Future<AnimeWitcherSession> _authorizedSession() async {
    final current = _session;
    final generation = _sessionGeneration;
    if (current == null) {
      throw const AnimeWitcherAccountException(
        'not-signed-in',
        'Sign in to synchronize AnimeWitcher data.',
      );
    }
    if (!current.needsRefresh) return current;
    return _refreshSession(current, generation);
  }

  AnimeWitcherSession _requireCurrentSession(
    AnimeWitcherSession expected,
    int generation,
  ) {
    if (!_isCurrentSession(expected, generation)) {
      throw const AnimeWitcherAccountException(
        'session-changed',
        'The active account changed while synchronizing.',
      );
    }
    return _session!;
  }

  Future<AnimeWitcherSession> _refreshSession(
    AnimeWitcherSession expected,
    int generation, {
    bool force = false,
  }) async {
    final current = _requireCurrentSession(expected, generation);
    final active = _refreshInFlight;
    if (active != null && active.generation == generation) {
      final refreshed = await active.operation;
      _requireCurrentSession(expected, generation);
      return refreshed;
    }
    // Multi-stage sync can deliver several 401s for the same old ID token
    // after an earlier stage has already rotated it. Retry with the active
    // token instead of sending another request with the old refresh token.
    if (!current.needsRefresh &&
        (!force || current.idToken != expected.idToken)) {
      return current;
    }
    final operation = _auth.refresh(current);
    _refreshInFlight = (generation: generation, operation: operation);
    try {
      final refreshed = await operation;
      _requireCurrentSession(current, generation);
      _session = refreshed;
      await _persistSession();
      return refreshed;
    } finally {
      if (identical(_refreshInFlight?.operation, operation)) {
        _refreshInFlight = null;
      }
    }
  }

  Future<T> _authenticated<T>(
    Future<T> Function(String idToken) operation,
  ) async {
    final generation = _sessionGeneration;
    final session = await _authorizedSession();
    _requireCurrentSession(session, generation);
    try {
      return await operation(session.idToken);
    } on AnimeWitcherAccountException catch (error) {
      if (error.code != 'invalid-session') rethrow;
      final refreshed = await _refreshSession(session, generation, force: true);
      _requireCurrentSession(session, generation);
      return operation(refreshed.idToken);
    }
  }

  Future<void> _persistSession() async {
    final session = _session;
    if (session != null) {
      await _secureStorage.write(_sessionKey, jsonEncode(session.toJson()));
    }
    final profile = _profile;
    if (profile != null) {
      await _secureStorage.write(_profileKey, jsonEncode(profile.toJson()));
    }
  }

  Future<void> _clearLocalSession() async {
    _sessionGeneration++;
    _pendingWatchedProjection = null;
    _session = null;
    _profile = null;
    _ownedProfileDocumentIds.clear();
    _lastSyncAt = null;
    _refreshInFlight = null;
    _syncInFlight = null;
    _displayLibraryInFlight.clear();
    _watchedEpisodeCache.clear();
    _watchedMangaChapterCache.clear();
    _loadedWatchedManga.clear();
    _mangaWatchedWriteQueues.clear();
    _allEpisodesWatchedAnime.clear();
    _loadedWatchedAnime.clear();
    _stopTimeCache.clear();
    _watchedWriteQueues.clear();
    _progressWriteQueues.clear();
    _libraryWriteQueues.clear();
    _animeMembershipValues.clear();
    _animeMembershipReads.clear();
    _animePageReads.clear();
    _lastAnimeLibraryChangedId = null;
    _resolvedAnimeCache.clear();
    _libraryLargePosterCache.clear();
    _resolvedMangaCache.clear();
    try {
      await _auth.signOut();
    } catch (_) {}
    await _secureStorage.delete(_sessionKey);
    await _secureStorage.delete(_profileKey);
    try {
      await _storage.remove(_legacyLastSyncKey);
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          '[AnimeWitcherAccount] Failed to clear legacy sync timestamp: $error',
        );
      }
    }
  }

  Map<String, Map<String, dynamic>> _readPendingMutations(String storageKey) =>
      _tryDecodePendingMutations(_storage.getString(storageKey)) ??
      <String, Map<String, dynamic>>{};

  @visibleForTesting
  void Function(int fieldCount, bool reused)? debugPendingMutationRowProjection;

  Map<String, Map<String, dynamic>>? _tryDecodePendingMutations(
    String? raw, {
    JsonDecoder decoder = const JsonDecoder(),
  }) {
    if (raw == null || raw.isEmpty) return <String, Map<String, dynamic>>{};
    try {
      final decoded = decoder.convert(raw);
      if (decoded is! Map) return null;
      final output = <String, Map<String, dynamic>>{};
      final ownsDecodedRows = identical(decoder, const JsonDecoder());
      decoded.forEach((dynamic key, dynamic value) {
        if (value is Map) {
          final id = key.toString();
          // The stock JSON decoder creates fresh string-keyed objects on
          // every call. Each journal mutation still reads its own snapshot,
          // but need not copy those rows again before the next write. Keep
          // the original defensive conversion for injected/reviver decoders.
          final row = ownsDecodedRows && value is Map<String, dynamic>
              ? value
              : Map<String, dynamic>.from(value);
          output[id] = row;
          assert(() {
            debugPendingMutationRowProjection?.call(
              row.length, identical(row, value),
            );
            return true;
          }());
        }
      });
      return output;
    } catch (_) {
      return null;
    }
  }

  Future<void> _mutatePending(
    String storageKey,
    void Function(Map<String, Map<String, dynamic>> values) mutation,
  ) {
    Future<void> run() async {
      final values = _readPendingMutations(storageKey);
      mutation(values);
      if (values.isEmpty) {
        await _storage.remove(storageKey);
      } else {
        await _storage.setString(storageKey, jsonEncode(values));
      }
    }

    final operation = _pendingStorageWrite.then<void>(
      (_) => run(),
      onError: (Object _, StackTrace __) => run(),
    );
    _pendingStorageWrite = operation.catchError((Object _) {});
    return operation;
  }

  String _nextMutationRevision() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_mutationSerial++}';

  String _pendingMutationId(String animeId, [String? episodeId]) {
    final anime = Uri.encodeComponent(animeId);
    if (episodeId == null) return anime;
    return '$anime|${Uri.encodeComponent(episodeId)}';
  }

  bool _mutationBelongsToProfile(
    Map<String, dynamic> mutation,
    AnimeWitcherProfile profile,
  ) {
    final owner = _optionalString(mutation['owner_uid']);
    return owner == null || owner == profile.uid;
  }

  Future<void> _removePendingMutation(
    String storageKey,
    String id,
    String revision,
  ) {
    return _mutatePending(storageKey, (values) {
      if (_optionalString(values[id]?['revision']) == revision) {
        values.remove(id);
      }
    });
  }

  // -------------------------------------------------------------------------
  // Anime lists
  // -------------------------------------------------------------------------

  /// Startup pushes offline edits, but does not read whole remote shelves.
  Future<void> _uploadPendingLibraryChanges({required bool manga}) async {
    final profile = _profile!;
    await _pendingStorageWrite;
    if (manga) {
      await _flushPendingMangaLibraryDeletes(profile);
    } else {
      await _flushPendingLibraryDeletes(profile);
    }
    if (_storage.canSkipPendingLibraryUpload(
      accountUid: profile.uid,
      manga: manga,
    )) {
      return;
    }
    for (final item in _storage.getLibraryItems()) {
      if (!_isCurrentProfile(profile)) return;
      if ((item.contentType == MultimediaContentType.manga) != manga) continue;
      final owner = _storage.getLibraryItemSyncedAccountUid(item.url);
      if (owner != null && owner != profile.uid) continue;
      final synced = _storage.getLibraryItemSyncedAt(item.url);
      if (owner == profile.uid &&
          _storage.getLibraryItemUpdatedAt(item.url) <= synced)
        continue;
      if (manga) {
        await saveMangaLibraryItem(
          item,
          _localLibraryCategory(item.url),
          favorite: _storage.isLibraryItemFavorite(item.url),
        );
      } else {
        await saveLibraryItem(
          item,
          _localLibraryCategory(item.url),
          favorite: _storage.isLibraryItemFavorite(item.url),
        );
      }
    }
  }

  Future<void> _syncLibrary() async {
    final profile = _profile!;
    await _pendingStorageWrite;
    await _flushPendingLibraryDeletes(profile);
    if (!_isCurrentProfile(profile)) return;
    final favoriteDocs = await _authenticated(
      (token) => _firestore.queryOrderedDocuments(
        'users/${profile.documentId}/fav_anime',
        token,
      ),
    );
    final listDocs = await _authenticated(
      (token) => _firestore.queryOrderedDocuments(
        'users/${profile.documentId}/user_anime',
        token,
      ),
    );
    if (!_isCurrentProfile(profile)) return;

    final remoteEntries = <String, _RemoteLibraryEntry>{};
    for (final document in listDocs) {
      final animeId = _animeIdFromListDocument(document);
      if (animeId == null) continue;
      remoteEntries[animeId] = _RemoteLibraryEntry(
        category: _categoryFromCloudType(document.fields['type']),
        favorite: false,
        document: document,
        updatedAt: _dateValue(document.fields['date']),
      );
    }
    for (final document in favoriteDocs) {
      final animeId = _animeIdFromFavorite(document);
      if (animeId == null) continue;
      final existing = remoteEntries[animeId];
      final favoriteUpdatedAt = _dateValue(document.fields['date']);
      remoteEntries[animeId] = _RemoteLibraryEntry(
        category: existing?.category,
        favorite: true,
        document: existing?.document ?? document,
        updatedAt: _latestDate(existing?.updatedAt, favoriteUpdatedAt),
      );
    }

    final localItems = _storage.getLibraryItems();
    final localByAnimeId = <String, MultimediaItem>{};
    for (final item in localItems) {
      final animeId = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
      if (animeId != null) localByAnimeId[animeId] = item;
    }

    for (final entry in remoteEntries.entries) {
      if (!_isCurrentProfile(profile)) return;
      final url = AnimeWitcherSyncIds.mainUrl(entry.key);
      final remote = entry.value;
      final remoteMillis =
          remote.updatedAt?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;
      final local = localByAnimeId[entry.key];
      if (local == null) {
        final item =
            _animeItemFromRemoteDocument(
              remote.document,
              entry.key,
              isFavorite: remote.favorite && remote.category == null,
              cached: _resolvedAnimeCache[entry.key],
            ) ??
            await _itemForAnimeId(entry.key);
        if (item != null && _isCurrentProfile(profile)) {
          await _storage.addToLibrary(
            item,
            category: remote.category?.storageKey,
            replaceCategory: true,
            favorite: remote.favorite,
            updatedAt: remoteMillis,
            syncedAccountUid: profile.uid,
            syncedAt: remoteMillis,
          );
        }
        continue;
      }

      final localUpdatedAt = _storage.getLibraryItemUpdatedAt(url);
      final remoteUpdatedAt = remote.updatedAt?.millisecondsSinceEpoch ?? 0;
      final resolution = resolveAnimeWitcherSyncConflict(
        remoteExists: true,
        localUpdatedAt: localUpdatedAt,
        remoteUpdatedAt: remoteUpdatedAt,
        syncedAccountUid: _storage.getLibraryItemSyncedAccountUid(url),
        localSyncedAt: _storage.getLibraryItemSyncedAt(url),
        currentAccountUid: profile.uid,
      );
      if (resolution == AnimeWitcherSyncResolution.uploadLocal) {
        await saveLibraryItem(
          local,
          _localLibraryCategory(local.url),
          favorite: _storage.isLibraryItemFavorite(local.url),
          knownFavorites: favoriteDocs,
        );
        continue;
      }

      final remoteItem =
          _animeItemFromRemoteDocument(
            remote.document,
            entry.key,
            isFavorite: remote.favorite && remote.category == null,
            cached: local,
          ) ??
          local;
      await _storage.addToLibrary(
        remoteItem,
        category: remote.category?.storageKey,
        replaceCategory: true,
        favorite: remote.favorite,
        updatedAt: remoteMillis,
        syncedAccountUid: profile.uid,
        syncedAt: remoteMillis,
      );
    }

    for (final item in localItems) {
      if (!_isCurrentProfile(profile)) return;
      final animeId = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
      if (animeId == null || remoteEntries.containsKey(animeId)) continue;
      final syncedUid = _storage.getLibraryItemSyncedAccountUid(item.url);
      final syncedAt = _storage.getLibraryItemSyncedAt(item.url);
      final updatedAt = _storage.getLibraryItemUpdatedAt(item.url);
      final resolution = resolveAnimeWitcherSyncConflict(
        remoteExists: false,
        localUpdatedAt: updatedAt,
        remoteUpdatedAt: 0,
        syncedAccountUid: syncedUid,
        localSyncedAt: syncedAt,
        currentAccountUid: profile.uid,
      );
      if (resolution == AnimeWitcherSyncResolution.deleteLocal) {
        await _storage.removeFromLibrary(item.url);
        continue;
      }
      await saveLibraryItem(
        item,
        _localLibraryCategory(item.url),
        favorite: _storage.isLibraryItemFavorite(item.url),
        knownFavorites: favoriteDocs,
      );
    }
  }

  Future<void> _syncMangaLibrary() async {
    final profile = _profile!;
    await _pendingStorageWrite;
    await _flushPendingMangaLibraryDeletes(profile);
    if (!_isCurrentProfile(profile)) return;

    final favoriteDocs = await _authenticated(
      (token) => _firestore.queryOrderedDocuments(
        'users/${profile.documentId}/fav_manga',
        token,
      ),
    );
    final listDocs = await _authenticated(
      (token) => _firestore.queryOrderedDocuments(
        'users/${profile.documentId}/user_manga',
        token,
      ),
    );
    if (!_isCurrentProfile(profile)) return;

    final remoteEntries = <String, _RemoteLibraryEntry>{};
    for (final document in listDocs) {
      final mangaId = _mangaIdFromListDocument(document);
      if (mangaId == null || mangaId.isEmpty) continue;
      remoteEntries[mangaId] = _RemoteLibraryEntry(
        category: _categoryFromCloudType(
          document.fields['type'] ?? document.fields['manga_type'],
        ),
        favorite: false,
        document: document,
        updatedAt: _dateValue(document.fields['date']),
      );
    }
    for (final document in favoriteDocs) {
      final mangaId = _mangaIdFromFavorite(document);
      if (mangaId == null || mangaId.isEmpty) continue;
      final existing = remoteEntries[mangaId];
      final favoriteUpdatedAt = _dateValue(document.fields['date']);
      remoteEntries[mangaId] = _RemoteLibraryEntry(
        category: existing?.category,
        favorite: true,
        document: existing?.document ?? document,
        updatedAt: _latestDate(existing?.updatedAt, favoriteUpdatedAt),
      );
    }

    final localItems = _storage
        .getLibraryItems()
        .where((item) => item.contentType == MultimediaContentType.manga)
        .toList(growable: false);
    final localByMangaId = <String, MultimediaItem>{};
    for (final item in localItems) {
      final mangaId = _mangaIdFromItem(item);
      if (mangaId.isNotEmpty) localByMangaId[mangaId] = item;
    }

    for (final entry in remoteEntries.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mangaId = entry.key;
      final remote = entry.value;
      final remoteMillis =
          remote.updatedAt?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch;
      final local = localByMangaId[mangaId];

      if (local == null) {
        final item =
            _mangaItemFromRemoteDocument(
              remote.document,
              mangaId,
              isFavorite: remote.favorite && remote.category == null,
              cached: _resolvedMangaCache[mangaId],
            ) ??
            await _itemForMangaId(mangaId);
        if (item != null && _isCurrentProfile(profile)) {
          await _storage.addToLibrary(
            item,
            category: remote.category?.storageKey,
            replaceCategory: true,
            favorite: remote.favorite,
            updatedAt: remoteMillis,
            syncedAccountUid: profile.uid,
            syncedAt: remoteMillis,
          );
        }
        continue;
      }

      final resolution = resolveAnimeWitcherSyncConflict(
        remoteExists: true,
        localUpdatedAt: _storage.getLibraryItemUpdatedAt(local.url),
        remoteUpdatedAt: remote.updatedAt?.millisecondsSinceEpoch ?? 0,
        syncedAccountUid: _storage.getLibraryItemSyncedAccountUid(local.url),
        localSyncedAt: _storage.getLibraryItemSyncedAt(local.url),
        currentAccountUid: profile.uid,
      );
      if (resolution == AnimeWitcherSyncResolution.uploadLocal) {
        await saveMangaLibraryItem(
          local,
          _localLibraryCategory(local.url),
          favorite: _storage.isLibraryItemFavorite(local.url),
        );
        continue;
      }

      final remoteItem =
          _mangaItemFromRemoteDocument(
            remote.document,
            mangaId,
            isFavorite: remote.favorite && remote.category == null,
            cached: local,
          ) ??
          local;
      await _storage.addToLibrary(
        remoteItem,
        category: remote.category?.storageKey,
        replaceCategory: true,
        favorite: remote.favorite,
        updatedAt: remoteMillis,
        syncedAccountUid: profile.uid,
        syncedAt: remoteMillis,
      );
    }

    for (final item in localItems) {
      if (!_isCurrentProfile(profile)) return;
      final mangaId = _mangaIdFromItem(item);
      if (mangaId.isEmpty || remoteEntries.containsKey(mangaId)) continue;
      final resolution = resolveAnimeWitcherSyncConflict(
        remoteExists: false,
        localUpdatedAt: _storage.getLibraryItemUpdatedAt(item.url),
        remoteUpdatedAt: 0,
        syncedAccountUid: _storage.getLibraryItemSyncedAccountUid(item.url),
        localSyncedAt: _storage.getLibraryItemSyncedAt(item.url),
        currentAccountUid: profile.uid,
      );
      if (resolution == AnimeWitcherSyncResolution.deleteLocal) {
        await _storage.removeFromLibrary(item.url);
        continue;
      }
      await saveMangaLibraryItem(
        item,
        _localLibraryCategory(item.url),
        favorite: _storage.isLibraryItemFavorite(item.url),
      );
    }
  }

  LibraryCategory? _localLibraryCategory(String url) {
    final raw = _storage.getLibraryItemCategory(url);
    if (raw == null) return null;
    final category = LibraryCategory.fromStorageKey(raw);
    return category.isPrimary ? category : null;
  }

  Future<void> saveLibraryItem(
    MultimediaItem item,
    LibraryCategory? category, {
    bool? favorite,
    List<FirestoreDocument>? knownFavorites,
  }) => _queueLibrarySave(
    item,
    category,
    favorite: favorite,
    knownFavorites: knownFavorites,
  );

  Future<void> saveLibraryField(
    MultimediaItem item,
    LibraryMembership membership, {
    required bool changeFavorite,
  }) {
    final manga = item.contentType == MultimediaContentType.manga;
    if (changeFavorite && !membership.favorite) {
      return _queueLibraryDelete(
        manga
            ? _mangaIdFromItem(item)
            : AnimeWitcherSyncIds.animeIdFromUrl(item.url),
        manga: manga,
        keepFavorite: false,
        keepCategory: true,
      );
    }
    return _queueLibrarySave(
      item,
      membership.category,
      favorite: membership.favorite,
      manga: manga,
      updateCategory: !changeFavorite,
      updateFavorite: changeFavorite,
    );
  }

  Future<void> _queueLibrarySave(
    MultimediaItem item,
    LibraryCategory? category, {
    bool? favorite,
    List<FirestoreDocument>? knownFavorites,
    bool manga = false,
    bool updateCategory = true,
    bool updateFavorite = true,
  }) async {
    if (!isSignedIn) return;
    final id = manga
        ? _mangaIdFromItem(item)
        : AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    final profile = _profile;
    if (id == null || id.isEmpty || profile == null) return;
    final primaryCategory = category == LibraryCategory.favorite
        ? null
        : category;
    final isFavorite = favorite ?? category == LibraryCategory.favorite;
    final deleteKey = manga
        ? _pendingMangaLibraryDeletesKey
        : _pendingLibraryDeletesKey;
    final mutationId = _pendingMutationId(id);
    final earlierDelete = _pendingStorageWrite.then((_) {
      final pending = _readPendingMutations(deleteKey)[mutationId];
      return pending != null && _mutationBelongsToProfile(pending, profile)
          ? _optionalString(pending['revision'])
          : null;
    });
    await _enqueueLibraryWrite(id, manga: manga, () async {
      final revision = await earlierDelete;
      if (!_isCurrentProfile(profile)) return;
      if (revision != null && updateCategory) {
        final pending = _readPendingMutations(deleteKey)[mutationId];
        if (pending?['revision'] == revision) {
          if (updateFavorite) {
            await _removeLibraryListEntries(
              id,
              profile,
              keepCanonical: true,
              manga: manga,
            );
          }
          if (!updateFavorite && pending?['keep_favorite'] != true) {
            await _removeFavoriteEntries(id, profile: profile, manga: manga);
          }
        }
      }
      await _saveLibraryItemInternal(
        item,
        id,
        primaryCategory,
        favorite: isFavorite,
        profile: profile,
        knownFavorites: knownFavorites,
        manga: manga,
        updateCategory: updateCategory,
        updateFavorite: updateFavorite,
      );
      if (revision != null && _isCurrentProfile(profile)) {
        if (updateCategory) {
          await _removePendingMutation(deleteKey, mutationId, revision);
        } else if (isFavorite) {
          await _mutatePending(deleteKey, (values) {
            final pending = values[mutationId];
            if (pending?['revision'] != revision) return;
            if (pending!['keep_category'] == true) {
              values.remove(mutationId);
            } else {
              pending['keep_favorite'] = true;
            }
          });
        }
      }
    });
  }

  /// Repairs the legacy identity when a user explicitly re-selects the
  /// existing manga category, without changing its order, views or favorites.
  Future<void> repairMangaLibraryCategoryIdentity(
    MultimediaItem item,
    LibraryCategory expectedCategory,
  ) async {
    if (!isSignedIn ||
        item.contentType != MultimediaContentType.manga ||
        !expectedCategory.isPrimary) {
      return;
    }
    final profile = _profile;
    final id = _mangaIdFromItem(item);
    if (profile == null || id.isEmpty) return;
    final generation = _sessionGeneration;
    final rowPath = 'users/${profile.documentId}/user_manga/$id';
    final expectedType = _cloudType(expectedCategory);

    bool canRepair() {
      if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
        return false;
      }
      final pending = _readPendingMutations(
        _pendingMangaLibraryDeletesKey,
      )[_pendingMutationId(id)];
      return pending == null ||
          !_mutationBelongsToProfile(pending, profile) ||
          pending['keep_category'] == true;
    }

    await _enqueueLibraryWrite(id, manga: true, () async {
      if (!canRepair()) return;
      final row = await _authenticated<FirestoreDocument?>((token) async {
        if (!canRepair()) return null;
        return _firestore.getDocument(rowPath, token);
      });
      if (row == null ||
          row.id != id ||
          row.path != rowPath ||
          row.fields['type'] != expectedType ||
          !canRepair()) {
        return;
      }
      await _authenticated<void>((token) async {
        if (!canRepair()) return;
        // Never recreate a row deleted after the read.
        await _firestore.patchDocument(
          rowPath,
          _mangaCategoryIdentity(id),
          token,
          requireExisting: true,
        );
      });
    });
  }

  Map<String, dynamic> _mangaCategoryIdentity(String id) => <String, dynamic>{
    // Android v1.5.1 binds UserMangaModel.doc_ref to a String, not a
    // DocumentReference. Keep both its legacy ID and our canonical path.
    'doc_ref': 'manga_list/$id',
    'manga_id': id,
  };

  Future<void> _saveLibraryItemInternal(
    MultimediaItem item,
    String id,
    LibraryCategory? category, {
    required bool favorite,
    required AnimeWitcherProfile profile,
    List<FirestoreDocument>? knownFavorites,
    required bool manga,
    required bool updateCategory,
    required bool updateFavorite,
  }) async {
    if (!_isCurrentProfile(profile)) return;
    final media = manga ? 'manga' : 'anime';
    final path = '${media}_list/$id';
    final reference = manga ? FirestoreReference(path) : path;
    final root = 'users/${profile.documentId}';
    final compact = _compactItem(item);
    final mediaType =
        (item.catalogType != null && item.catalogType!.trim().isNotEmpty)
        ? item.catalogType!.trim()
        : manga
        ? 'Manga'
        : (item.contentType == MultimediaContentType.movie ? 'Movie' : 'TV');

    if (updateCategory && category == null) {
      await _authenticated(
        (token) => _firestore.deleteDocument('$root/user_$media/$id', token),
      );
    } else if (updateCategory && category != null) {
      if (!updateFavorite) {
        await _removeLibraryListEntries(
          id,
          profile,
          keepCanonical: true,
          manga: manga,
        );
        if (!_isCurrentProfile(profile)) return;
      }
      await _authenticated(
        (token) => _firestore.setDocumentWithServerTimestamps(
          '$root/user_$media/$id',
          <String, dynamic>{
            if (manga) ..._mangaCategoryIdentity(id) else 'doc_ref': path,
            'type': _cloudType(category),
            'views': 0,
            'name': item.title,
            'image': item.posterUrl,
            '${media}_type': mediaType,
            if (!manga && item.year != null) 'year': '${item.year}',
            'animewitcher_item': compact,
          },
          token,
          serverTimestampFields: const <String>{'date'},
        ),
      );
    }

    if (updateFavorite && favorite) {
      await _authenticated(
        (token) => _firestore.setDocumentWithServerTimestamps(
          '$root/fav_$media/$id',
          <String, dynamic>{
            '${media}_doc_id': reference,
            'views': 0,
            'name': item.title,
            'image': item.posterUrl,
            'type': mediaType,
            '${media}_type': mediaType,
            if (!manga && item.year != null) 'year': '${item.year}',
            'animewitcher_item': compact,
          },
          token,
          serverTimestampFields: const <String>{'date'},
        ),
      );
      final List<FirestoreDocument> legacyFavorites =
          knownFavorites ??
          await _authenticated<List<FirestoreDocument>>(
            (token) => _firestore.listDocuments('$root/fav_$media', token),
          );
      for (final document in legacyFavorites) {
        if (document.id == id ||
            (manga
                    ? _mangaIdFromFavorite(document)
                    : _animeIdFromFavorite(document)) !=
                id) {
          continue;
        }
        await _authenticated(
          (token) => _firestore.deleteDocument(document.path, token),
        );
      }
    } else if (updateFavorite) {
      await _removeFavoriteEntries(
        id,
        profile: profile,
        known: knownFavorites,
        manga: manga,
      );
    }

    await _storage.markLibraryItemSynced(
      item.url,
      accountUid: profile.uid,
      syncedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> saveMangaLibraryItem(
    MultimediaItem item,
    LibraryCategory? category, {
    bool? favorite,
  }) => _queueLibrarySave(item, category, favorite: favorite, manga: true);

  Future<void> removeMangaLibraryItem(
    String itemUrl, {
    bool keepFavorite = false,
  }) => _queueLibraryDelete(
    _mangaIdFromUrl(itemUrl),
    manga: true,
    keepFavorite: keepFavorite,
  );

  Future<void> _flushPendingMangaLibraryDeletes(AnimeWitcherProfile profile) =>
      _flushPendingLibraryDeletes(profile, manga: true);

  Future<void> removeLibraryItem(String itemUrl, {bool keepFavorite = false}) =>
      _queueLibraryDelete(
        AnimeWitcherSyncIds.animeIdFromUrl(itemUrl),
        manga: false,
        keepFavorite: keepFavorite,
      );

  Future<void> _queueLibraryDelete(
    String? id, {
    required bool manga,
    required bool keepFavorite,
    bool keepCategory = false,
  }) async {
    final profile = _profile;
    if (id == null || id.isEmpty || profile == null) return;
    final deleteKey = manga
        ? _pendingMangaLibraryDeletesKey
        : _pendingLibraryDeletesKey;
    final mutationId = _pendingMutationId(id);
    final revision = _nextMutationRevision();
    final persist = _mutatePending(deleteKey, (values) {
      final previous = values[mutationId];
      final sameAccount =
          previous != null && _mutationBelongsToProfile(previous, profile);
      values[mutationId] = <String, dynamic>{
        (manga ? 'manga_id' : 'anime_id'): id,
        'owner_uid': profile.uid,
        'revision': revision,
        'keep_favorite':
            keepFavorite && (!sameAccount || previous['keep_favorite'] == true),
        'keep_category':
            keepCategory && (!sameAccount || previous['keep_category'] == true),
      };
    });
    // Register the write before the journal finishes so shelf reads wait for it.
    await _enqueueLibraryWrite(id, manga: manga, () async {
      await persist;
      await _applyPendingLibraryDelete(
        id,
        mutationId,
        revision,
        profile,
        manga: manga,
      );
    });
  }

  Future<void> _applyPendingLibraryDelete(
    String id,
    String mutationId,
    String revision,
    AnimeWitcherProfile profile, {
    required bool manga,
  }) async {
    final deleteKey = manga
        ? _pendingMangaLibraryDeletesKey
        : _pendingLibraryDeletesKey;
    if (!_isCurrentProfile(profile)) return;
    final mutation = _readPendingMutations(deleteKey)[mutationId];
    if (mutation?['revision'] != revision) return;

    if (mutation?['keep_category'] != true) {
      await _removeLibraryListEntries(id, profile, manga: manga);
    }
    if (!_isCurrentProfile(profile)) return;
    if (mutation?['keep_favorite'] != true) {
      await _removeFavoriteEntries(id, profile: profile, manga: manga);
    }
    if (!_isCurrentProfile(profile)) return;
    await _removePendingMutation(deleteKey, mutationId, revision);
  }

  Future<void> _removeLibraryListEntries(
    String id,
    AnimeWitcherProfile profile, {
    bool keepCanonical = false,
    required bool manga,
  }) async {
    final collection =
        'users/${profile.documentId}/user_${manga ? 'manga' : 'anime'}';
    final canonicalPath = '$collection/$id';
    final docs = await _authenticated(
      (token) => _firestore.listDocuments(collection, token),
    );
    final paths = {
      if (!keepCanonical) canonicalPath,
      for (final doc in docs)
        if (doc.path != canonicalPath &&
            (manga
                    ? _mangaIdFromListDocument(doc)
                    : _animeIdFromListDocument(doc)) ==
                id)
          doc.path,
    };
    for (final path in paths) {
      if (!_isCurrentProfile(profile)) return;
      await _authenticated((token) => _firestore.deleteDocument(path, token));
    }
  }

  Future<void> _flushPendingLibraryDeletes(
    AnimeWitcherProfile profile, {
    bool manga = false,
  }) async {
    final pending = _readPendingMutations(
      manga ? _pendingMangaLibraryDeletesKey : _pendingLibraryDeletesKey,
    );
    for (final entry in pending.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mutation = entry.value;
      if (!_mutationBelongsToProfile(mutation, profile)) continue;
      final id = _optionalString(mutation[manga ? 'manga_id' : 'anime_id']);
      final revision = _optionalString(mutation['revision']);
      if (id == null || revision == null) continue;
      await _enqueueLibraryWrite(
        id,
        manga: manga,
        () => _applyPendingLibraryDelete(
          id,
          entry.key,
          revision,
          profile,
          manga: manga,
        ),
      );
    }
  }

  Future<void> _awaitPendingLibraryWrites() async {
    if (_libraryWriteQueues.isEmpty) return;
    final pending = List<Future<void>>.of(_libraryWriteQueues.values);
    try {
      await Future.wait(pending.map((op) => op.catchError((Object _) {})))
          .timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // Never block shelf loading indefinitely on a slow background write.
    }
  }

  Future<void> _enqueueLibraryWrite(
    String id,
    Future<void> Function() write, {
    required bool manga,
  }) {
    final queueKey = manga ? 'manga:$id' : id;
    final key = manga ? null : _animeMembershipKey(id);
    if (key != null) {
      _animeMembershipValues.remove(key);
      _animeMembershipReads.remove(key);
      _animePageReads.remove(key);
    }
    final previous = _libraryWriteQueues[queueKey] ?? Future<void>.value();
    final operation = previous.then<void>(
      (_) => write(),
      onError: (Object _, StackTrace __) => write(),
    );
    void publish() {
      if (key == null || key.owner != _animeMembershipOwner) return;
      _lastAnimeLibraryChangedId = id;
      _animeLibraryRevision.value++;
    }

    _libraryWriteQueues[queueKey] = operation;
    publish();
    return operation.whenComplete(() {
      if (identical(_libraryWriteQueues[queueKey], operation)) {
        _libraryWriteQueues.remove(queueKey);
        publish();
      }
    });
  }

  Future<void> _removeFavoriteEntries(
    String animeId, {
    required AnimeWitcherProfile profile,
    List<FirestoreDocument>? known,
    bool manga = false,
  }) async {
    if (!_isCurrentProfile(profile)) return;
    final List<FirestoreDocument> docs =
        known ??
        await _authenticated<List<FirestoreDocument>>(
          (token) => _firestore.listDocuments(
            'users/${profile.documentId}/fav_${manga ? 'manga' : 'anime'}',
            token,
          ),
        );
    final paths = {
      if (manga) 'users/${profile.documentId}/fav_manga/$animeId',
      for (final document in docs)
        if ((manga
                ? _mangaIdFromFavorite(document)
                : _animeIdFromFavorite(document)) ==
            animeId)
          document.path,
    };
    for (final path in paths) {
      if (!_isCurrentProfile(profile)) return;
      await _authenticated((token) => _firestore.deleteDocument(path, token));
    }
  }

  // -------------------------------------------------------------------------
  // Watched episodes and resume positions
  // -------------------------------------------------------------------------

  // A successful full refresh remains authoritative, including its deletions.
  // Most lists are unchanged, so reuse their ordered ID sets instead of
  // allocating a new hash table for every watched series on foreground sync.
  static Set<String> _watchedIds(Object? raw, Set<String>? previous) {
    if (raw is! List<Object?> || raw.isEmpty) return const <String>{};
    if (previous != null && previous.length == raw.length) {
      var index = 0;
      var matches = true;
      for (final id in previous) {
        if (raw[index++].toString() != id) {
          matches = false;
          break;
        }
      }
      if (matches) return previous;
    }
    return raw.map((value) => value.toString()).toSet();
  }

  Future<void> _syncWatchedMangaChapters() async {
    final profile = _profile!;
    final generation = _sessionGeneration;
    final docs = await _authenticated(
      (token) => _firestore.listDocuments(
        'users/${profile.documentId}/chapters_watched',
        token,
      ),
    );
    if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
      return;
    }

    _loadedWatchedManga.clear();
    for (final document in docs) {
      final id = document.id;
      _watchedMangaChapterCache[id] = _watchedIds(
        document.fields['chapters_watched'],
        _watchedMangaChapterCache[id],
      );
      _loadedWatchedManga.add(id);
    }
    if (_watchedMangaChapterCache.length != _loadedWatchedManga.length) {
      _watchedMangaChapterCache.removeWhere(
        (id, _) => !_loadedWatchedManga.contains(id),
      );
    }

    await _pendingStorageWrite;
    if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
      return;
    }
    await _flushPendingMangaWatched(profile);
  }

  bool isMangaChapterWatchedCached(String mangaId, String chapterId) {
    final normalizedManga = mangaId.trim();
    final normalizedChapter = chapterId.trim();
    if (normalizedManga.isEmpty || normalizedChapter.isEmpty) return false;
    return _watchedMangaChapterCache[normalizedManga]?.contains(
          normalizedChapter,
        ) ==
        true;
  }

  Future<Set<String>> watchedMangaChapterIds(
    String mangaId, {
    bool refresh = false,
  }) async {
    final normalizedManga = mangaId.trim();
    final profile = _profile;
    if (!isSignedIn || normalizedManga.isEmpty || profile == null) {
      return const <String>{};
    }
    if (refresh || !_loadedWatchedManga.contains(normalizedManga)) {
      final document = await _authenticated(
        (token) => _firestore.getDocument(
          'users/${profile.documentId}/chapters_watched/$normalizedManga',
          token,
        ),
      );
      if (!_isCurrentProfile(profile)) return const <String>{};
      final raw = document?.fields['chapters_watched'];
      _watchedMangaChapterCache[normalizedManga] = raw is List
          ? raw.map((value) => value.toString()).toSet()
          : <String>{};
      _loadedWatchedManga.add(normalizedManga);
    }
    return Set<String>.unmodifiable(
      _watchedMangaChapterCache[normalizedManga] ?? const <String>{},
    );
  }

  /// Records a read state durably before sending it to the account.
  /// Reader navigation can return once queued instead of waiting for the
  /// network. Explicit sync callers still wait for the remote commit.
  Future<void> setMangaChaptersWatched({
    required String mangaId,
    required Iterable<String> chapterIds,
    required bool watched,
    bool waitForRemoteAck = true,
  }) async {
    final normalizedManga = mangaId.trim();
    final ids = chapterIds
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (normalizedManga.isEmpty || ids.isEmpty) return;

    final profile = _profile;
    final generation = _sessionGeneration;
    final mutationId = _pendingMutationId(normalizedManga, ids.join(','));
    final revision = _nextMutationRevision();
    await _mutatePending(_pendingMangaWatchedKey, (values) {
      values[mutationId] = <String, dynamic>{
        'manga_id': normalizedManga,
        'chapter_ids': ids,
        'watched': watched,
        'owner_uid': profile?.uid,
        'revision': revision,
      };
    });

    if (generation != _sessionGeneration) return;
    _applyMangaWatchedCache(normalizedManga, ids, watched);
    if (profile == null || !isSignedIn) return;

    Future<void> commit() async {
      var submitted = false;
      await _enqueueMangaWatchedWrite(normalizedManga, () async {
        if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
          return;
        }
        await _setMangaChaptersWatchedInternal(
          mangaId: normalizedManga,
          chapterIds: ids,
          profile: profile,
          watched: watched,
        );
        submitted = true;
      });
      if (submitted) {
        await _removePendingMutation(
          _pendingMangaWatchedKey,
          mutationId,
          revision,
        );
      }
    }

    if (waitForRemoteAck) {
      await commit();
    } else {
      unawaited(
        commit().catchError((Object error) {
          // The owner-scoped mutation stays in the outbox for its next sync.
          _diagnostics.recordException('mangaWatchedWriteDeferred', error);
        }),
      );
    }
  }

  Future<void> _flushPendingMangaWatched(AnimeWitcherProfile profile) async {
    final pending = _readPendingMutations(_pendingMangaWatchedKey);
    for (final entry in pending.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mutation = entry.value;
      if (!_mutationBelongsToProfile(mutation, profile)) continue;
      final mangaId = _optionalString(mutation['manga_id']);
      final revision = _optionalString(mutation['revision']);
      final rawIds = mutation['chapter_ids'];
      if (mangaId == null || revision == null || rawIds is! List) continue;
      final ids = rawIds
          .map((value) => value.toString().trim())
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
      if (ids.isEmpty) continue;
      await _enqueueMangaWatchedWrite(
        mangaId,
        () => _setMangaChaptersWatchedInternal(
          mangaId: mangaId,
          chapterIds: ids,
          profile: profile,
          watched: mutation['watched'] == true,
        ),
      );
      await _removePendingMutation(
        _pendingMangaWatchedKey,
        entry.key,
        revision,
      );
    }
  }

  Future<void> _enqueueMangaWatchedWrite(
    String mangaId,
    Future<void> Function() write,
  ) {
    final previous = _mangaWatchedWriteQueues[mangaId] ?? Future<void>.value();
    late final Future<void> operation;
    operation = previous.then<void>(
      (_) => write(),
      onError: (Object _, StackTrace __) => write(),
    );
    _mangaWatchedWriteQueues[mangaId] = operation;
    return operation.whenComplete(() {
      if (identical(_mangaWatchedWriteQueues[mangaId], operation)) {
        _mangaWatchedWriteQueues.remove(mangaId);
      }
    });
  }

  Future<void> _setMangaChaptersWatchedInternal({
    required String mangaId,
    required List<String> chapterIds,
    required AnimeWitcherProfile profile,
    required bool watched,
  }) async {
    if (!_isCurrentProfile(profile) || chapterIds.isEmpty) return;
    await _authenticated(
      (token) => _firestore.transformArrayFieldValues(
        'users/${profile.documentId}/chapters_watched/$mangaId',
        idToken: token,
        field: 'chapters_watched',
        values: chapterIds,
        append: watched,
        baseFields: watched
            ? <String, dynamic>{
                'user_id': profile.documentId,
                'last_chapter_watched_id': chapterIds.last,
              }
            : const <String, dynamic>{},
      ),
    );
    if (!_isCurrentProfile(profile)) return;
    _applyMangaWatchedCache(mangaId, chapterIds, watched);
  }

  void _applyMangaWatchedCache(
    String mangaId,
    Iterable<String> chapterIds,
    bool watched,
  ) {
    final values = Set<String>.from(
      _watchedMangaChapterCache[mangaId] ?? const <String>{},
    );
    if (watched) {
      values.addAll(chapterIds);
    } else {
      values.removeAll(chapterIds);
    }
    _watchedMangaChapterCache[mangaId] = values;
    _loadedWatchedManga.add(mangaId);
  }

  Future<void> _syncWatchedEpisodes() async {
    final profile = _profile!;
    final generation = _sessionGeneration;
    final docs = await _authenticated(
      (token) => _firestore.listDocuments(
        'users/${profile.documentId}/episodes_watched',
        token,
      ),
    );
    if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
      return;
    }
    _allEpisodesWatchedAnime.clear();
    _loadedWatchedAnime.clear();
    for (final document in docs) {
      final id = document.id;
      _watchedEpisodeCache[id] = _watchedIds(
        document.fields['episodes_watched'],
        _watchedEpisodeCache[id],
      );
      if (document.fields['all_eps_watched'] == true) {
        _allEpisodesWatchedAnime.add(id);
      }
      _loadedWatchedAnime.add(id);
    }
    if (_watchedEpisodeCache.length != _loadedWatchedAnime.length) {
      _watchedEpisodeCache.removeWhere(
        (id, _) => !_loadedWatchedAnime.contains(id),
      );
    }

    await _pendingStorageWrite;
    if (generation != _sessionGeneration || !_isCurrentProfile(profile)) {
      return;
    }
    await _flushPendingWatched(profile);
  }

  Future<Set<String>> watchedEpisodeIds(
    String mainUrl, {
    bool refresh = false,
  }) async {
    if (!isSignedIn) return const <String>{};
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    if (animeId == null) return const <String>{};
    if (refresh || !_loadedWatchedAnime.contains(animeId)) {
      final profile = _profile!;
      final document = await _authenticated(
        (token) => _firestore.getDocument(
          'users/${profile.documentId}/episodes_watched/$animeId',
          token,
        ),
      );
      if (!_isCurrentProfile(profile)) return const <String>{};
      final raw = document?.fields['episodes_watched'];
      _watchedEpisodeCache[animeId] = raw is List
          ? raw.map((value) => value.toString()).toSet()
          : <String>{};
      if (document?.fields['all_eps_watched'] == true) {
        _allEpisodesWatchedAnime.add(animeId);
      } else {
        _allEpisodesWatchedAnime.remove(animeId);
      }
      _loadedWatchedAnime.add(animeId);
    }
    return Set<String>.unmodifiable(
      _watchedEpisodeCache[animeId] ?? const <String>{},
    );
  }

  bool isEpisodeWatchedCached(String mainUrl, String episodeUrl) {
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final episodeId = AnimeWitcherSyncIds.episodeIdFromUrl(episodeUrl);
    if (animeId == null || episodeId == null) return false;
    return _allEpisodesWatchedAnime.contains(animeId) ||
        _watchedEpisodeCache[animeId]?.contains(episodeId) == true;
  }

  bool hasPendingEpisodeWatched(String mainUrl, String episodeUrl) {
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final episodeId = AnimeWitcherSyncIds.episodeIdFromUrl(episodeUrl);
    if (animeId == null || episodeId == null) return false;
    final key = _pendingMutationId(animeId, episodeId);
    final String? raw;
    try {
      raw = _storage.getString(_pendingWatchedKey);
    } catch (_) {
      _pendingWatchedProjection = null;
      rethrow;
    }
    final owner = _animeMembershipOwner;
    final cached = _pendingWatchedProjection;
    if (owner != null && cached != null && cached.owner == owner && cached.raw == raw) {
      return cached.ids.contains(key);
    }
    _pendingWatchedProjection = null;
    final mutations = _tryDecodePendingMutations(raw, decoder: _pendingWatchedDecoder);
    if (mutations == null) return false;
    if (owner != null && owner == _animeMembershipOwner &&
        raw != null && raw.isNotEmpty && raw.length <= _maxPendingWatchedRawLength &&
        mutations.length <= _maxPendingWatchedRows) {
      // Hold one bounded reference to the live wire value and only this
      // session's eligible IDs. Never retain parsed mutation models here.
      final ids = <String>{};
      var canProject = true;
      for (final entry in mutations.entries) {
        final rawOwner = entry.value['owner_uid'];
        // Leave unusual complex legacy owner values to the original point
        // check; don't evaluate their toString on unrelated lookups.
        if (rawOwner != null && rawOwner is! String && rawOwner is! num && rawOwner is! bool) {
          canProject = false;
          break;
        }
        final uid = _optionalString(rawOwner);
        if (uid == null || uid == owner.uid) ids.add(entry.key);
      }
      if (canProject) {
        _pendingWatchedProjection = (owner: owner, raw: raw, ids: Set<String>.unmodifiable(ids));
        return ids.contains(key);
      }
    }
    // Signed-out, malformed/oversize, or transitional owner paths preserve
    // the exact original lookup and legacy owner-null behavior.
    final mutation = mutations[key];
    if (mutation == null) return false;
    final uid = _optionalString(mutation['owner_uid']);
    final currentUid = _profile?.uid;
    return uid == null || (currentUid != null && uid == currentUid);
  }

  Future<void> setEpisodeWatched({
    required String mainUrl,
    required String episodeUrl,
    required bool watched,
    String animeType = 'anime',
  }) async {
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final episodeId = AnimeWitcherSyncIds.episodeIdFromUrl(episodeUrl);
    final profile = _profile;
    if (animeId == null || episodeId == null) return;
    final mutationId = _pendingMutationId(animeId, episodeId);
    final revision = _nextMutationRevision();
    await _mutatePending(_pendingWatchedKey, (values) {
      values[mutationId] = <String, dynamic>{
        'anime_id': animeId,
        'episode_id': episodeId,
        'main_url': mainUrl,
        'episode_url': episodeUrl,
        'watched': watched,
        'anime_type': animeType,
        'owner_uid': profile?.uid,
        'revision': revision,
      };
    });
    if (profile == null || !isSignedIn) return;

    await _enqueueWatchedWrite(
      animeId,
      () => _setEpisodeWatchedInternal(
        mainUrl: mainUrl,
        animeId: animeId,
        episodeId: episodeId,
        profile: profile,
        watched: watched,
        animeType: animeType,
      ),
    );
    await _removePendingMutation(_pendingWatchedKey, mutationId, revision);
  }

  Future<void> _enqueueWatchedWrite(
    String animeId,
    Future<void> Function() write,
  ) {
    final previous = _watchedWriteQueues[animeId] ?? Future<void>.value();
    late final Future<void> operation;
    operation = previous.then<void>(
      (_) => write(),
      onError: (Object _, StackTrace __) => write(),
    );
    _watchedWriteQueues[animeId] = operation;
    return operation.whenComplete(() {
      if (identical(_watchedWriteQueues[animeId], operation)) {
        _watchedWriteQueues.remove(animeId);
      }
    });
  }

  Future<void> _flushPendingWatched(AnimeWitcherProfile profile) async {
    final pending = _readPendingMutations(_pendingWatchedKey);
    for (final entry in pending.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mutation = entry.value;
      if (!_mutationBelongsToProfile(mutation, profile)) continue;
      final animeId = _optionalString(mutation['anime_id']);
      final episodeId = _optionalString(mutation['episode_id']);
      final revision = _optionalString(mutation['revision']);
      if (animeId == null || episodeId == null || revision == null) continue;
      final mainUrl =
          _optionalString(mutation['main_url']) ??
          AnimeWitcherSyncIds.mainUrl(animeId);
      await _enqueueWatchedWrite(
        animeId,
        () => _setEpisodeWatchedInternal(
          mainUrl: mainUrl,
          animeId: animeId,
          episodeId: episodeId,
          profile: profile,
          watched: mutation['watched'] == true,
          animeType: _optionalString(mutation['anime_type']) ?? 'anime',
        ),
      );
      await _removePendingMutation(_pendingWatchedKey, entry.key, revision);
    }
  }

  Future<void> _setEpisodeWatchedInternal({
    required String mainUrl,
    required String animeId,
    required String episodeId,
    required AnimeWitcherProfile profile,
    required bool watched,
    required String animeType,
  }) async {
    if (!_isCurrentProfile(profile)) return;
    final Set<String>? values;
    if (!watched && runtimeType == AnimeWitcherAccountService) {
      // The initial read still establishes the same cache and error ordering.
      // Unwatch confirms the remote state below rather than publishing this
      // provisional set. Do not clone a snapshot only to discard it.
      await watchedEpisodeIds(mainUrl);
      values = null;
    } else {
      // Preserve virtual implementations' iterable and failure behavior.
      values = Set<String>.from(await watchedEpisodeIds(mainUrl));
    }
    if (watched) {
      values!.add(episodeId);
      await _authenticated(
        (token) => _firestore.transformArrayField(
          'users/${profile.documentId}/episodes_watched/$animeId',
          idToken: token,
          field: 'episodes_watched',
          value: episodeId,
          append: true,
          baseFields: <String, dynamic>{
            'user_id': profile.documentId,
            'type': animeType,
            'last_episode_watched_id': episodeId,
          },
        ),
      );
    } else {
      values?.remove(episodeId);
      // AnimeWitcher v1.4.6 removes a single watched episode with only
      // FieldValue.arrayRemove(episodeId). Do the REST equivalent here: no
      // extra field updates are bundled into the unwatch write.
      await _authenticated(
        (token) => _firestore.transformArrayField(
          'users/${profile.documentId}/episodes_watched/$animeId',
          idToken: token,
          field: 'episodes_watched',
          value: episodeId,
          append: false,
        ),
      );
    }
    if (!_isCurrentProfile(profile)) return;
    if (!watched) {
      // Confirm the server mutation before dropping the pending operation.
      final remoteValues = await watchedEpisodeIds(mainUrl, refresh: true);
      if (!_isCurrentProfile(profile)) return;
      _watchedEpisodeCache[animeId] = Set<String>.from(remoteValues);
      _allEpisodesWatchedAnime.remove(animeId);
    } else {
      _watchedEpisodeCache[animeId] = values!;
    }
    _loadedWatchedAnime.add(animeId);
  }

  Future<int> remoteEpisodePosition({
    required String mainUrl,
    required String episodeUrl,
    bool refresh = false,
  }) async {
    if (!isSignedIn) return 0;
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final episodeId = AnimeWitcherSyncIds.episodeIdFromUrl(episodeUrl);
    final profile = _profile;
    if (animeId == null || episodeId == null || profile == null) return 0;
    final cacheKey = '$animeId|$episodeId';
    final cached = _stopTimeCache[cacheKey];
    if (!refresh && cached != null) return cached;
    final document = await _authenticated(
      (token) => _firestore.getDocument(
        'users/${profile.documentId}/episodes_watched/$animeId/'
        'stop_times/$episodeId',
        token,
      ),
    );
    if (!_isCurrentProfile(profile)) return 0;
    final position = _intValue(document?.fields['stop_time']);
    _stopTimeCache[cacheKey] = position;
    return position;
  }

  /// Synchronizes only the continue-watching document for [mainUrl].
  ///
  /// The full account sync runs on sign-in and from the account screen, but a
  /// player can be opened much later while another device has already changed
  /// the resume point. Refreshing this single document before playback keeps
  /// resume state current without downloading every list and watched document.
  /// An unsynchronized local edit still wins and is retried through the normal
  /// progress queue.
  Future<void> syncContinueWatchingItem(String mainUrl) async {
    if (!isSignedIn) return;
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final profile = _profile;
    if (animeId == null || profile == null) return;

    final pendingWrite = _progressWriteQueues[animeId];
    if (pendingWrite != null) {
      try {
        await pendingWrite;
      } catch (_) {}
    }
    await _pendingStorageWrite;
    await _flushPendingContinueDeletes(profile);
    if (!_isCurrentProfile(profile)) return;

    final remote = await _authenticated(
      (token) => _firestore.getDocument(
        'users/${profile.documentId}/continue_watching/$animeId',
        token,
      ),
    );
    if (!_isCurrentProfile(profile)) return;

    Map<String, dynamic>? local;
    for (final raw in _storage.getContinueWatching()) {
      final localAnimeId = AnimeWitcherSyncIds.animeIdFromUrl(
        (raw['url'] ?? '').toString(),
      );
      if (localAnimeId == animeId) {
        local = raw;
        break;
      }
    }

    final resolution = resolveAnimeWitcherSyncConflict(
      remoteExists: remote != null,
      localUpdatedAt: local == null ? 0 : _intValue(local['timestamp']),
      remoteUpdatedAt:
          _dateValue(remote?.fields['date_updated'])?.millisecondsSinceEpoch ??
          0,
      syncedAccountUid: _optionalString(local?['animeWitcherSyncedUid']),
      localSyncedAt: _intValue(local?['animeWitcherSyncedAt']),
      currentAccountUid: profile.uid,
    );

    if (resolution == AnimeWitcherSyncResolution.uploadLocal &&
        _hasMeaningfulPlayback(local)) {
      if (local != null) await _uploadContinueWatchingEntry(local, profile);
      return;
    }
    if (resolution == AnimeWitcherSyncResolution.deleteLocal) {
      if (local != null) {
        final localUrl = _optionalString(local['url']);
        if (localUrl != null) {
          await _storage.removeFromContinueWatching(localUrl);
        }
      }
      return;
    }
    if (remote != null) {
      await _importRemoteContinueWatchingEntry(
        animeId: animeId,
        fields: remote.fields,
        profile: profile,
        remoteDate: _dateValue(remote.fields['date_updated']),
      );
    }
  }

  Future<void> syncContinueWatching() async {
    if (!isSignedIn) return;
    await _syncContinueWatching();
  }

  Future<void> saveProgress({
    required MultimediaItem item,
    required int position,
    required int duration,
    String? episodeUrl,
    int? episodeNumber,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {
    if (!isSignedIn) return;
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    final episodeId = episodeUrl == null
        ? null
        : AnimeWitcherSyncIds.episodeIdFromUrl(episodeUrl);
    final profile = _profile;
    if (animeId == null || profile == null) return;
    return _enqueueProgressWrite(
      animeId,
      () => _saveProgressInternal(
        item: item,
        animeId: animeId,
        episodeId: episodeId,
        profile: profile,
        position: position,
        duration: duration,
        episodeUrl: episodeUrl,
        episodeNumber: episodeNumber,
        episodeTitle: episodeTitle,
        episodeServerName: episodeServerName,
        episodeServerNumber: episodeServerNumber,
        episodePosterUrl: episodePosterUrl,
      ),
    );
  }

  Future<void> saveContinueWatchingProgress({
    required MultimediaItem item,
    required int position,
    required int duration,
    String? episodeUrl,
    int? episodeNumber,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {
    if (!isSignedIn) return;
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    final episodeId = episodeUrl == null
        ? null
        : AnimeWitcherSyncIds.episodeIdFromUrl(episodeUrl);
    final profile = _profile;
    if (animeId == null || profile == null) return;
    return _enqueueProgressWrite(
      animeId,
      () => _saveProgressInternal(
        item: item,
        animeId: animeId,
        episodeId: episodeId,
        profile: profile,
        position: position,
        duration: duration,
        episodeUrl: episodeUrl,
        episodeNumber: episodeNumber,
        episodeTitle: episodeTitle,
        episodeServerName: episodeServerName,
        episodeServerNumber: episodeServerNumber,
        episodePosterUrl: episodePosterUrl,
        updateLastWatched: false,
      ),
    );
  }

  Future<void> _saveProgressInternal({
    required MultimediaItem item,
    required String animeId,
    required String? episodeId,
    required AnimeWitcherProfile profile,
    required int position,
    required int duration,
    required String? episodeUrl,
    required int? episodeNumber,
    required String? episodeTitle,
    required String? episodeServerName,
    required String? episodeServerNumber,
    required String? episodePosterUrl,
    bool updateLastWatched = true,
  }) async {
    if (!_isCurrentProfile(profile)) return;
    final progress = duration > 0
        ? ((position / duration) * 100).round().clamp(0, 100)
        : 0;
    // AnimeWitcher rewinds the cloud resume point by two seconds. This avoids
    // reopening immediately after the last spoken line or scene transition.
    final cloudStopPosition = (position - 2000).clamp(0, position).toInt();
    final episodeName =
        _originalEpisodeText(episodeServerName) ??
        episodeTitle ??
        (episodeNumber == null ? '' : 'حلقة $episodeNumber');
    final operations = <Future<void>>[];

    if (episodeId != null) {
      operations.add(
        _authenticated(
          (token) => _firestore
              .setDocument(
                'users/${profile.documentId}/episodes_watched/$animeId/'
                'stop_times/$episodeId',
                <String, dynamic>{'stop_time': cloudStopPosition},
                token,
              )
              .then((_) {}),
        ),
      );
    }

    operations.add(
      _authenticated(
        (token) => _firestore
            .setDocumentWithServerTimestamps(
              'users/${profile.documentId}/continue_watching/$animeId',
              <String, dynamic>{
                'episode_id': episodeId ?? '',
                'episode_name': episodeName,
                'episode_metadata_key': jsonEncode([
                  episodeId ?? '',
                  episodeName,
                  episodeNumber ?? 0,
                ]),
                'episode_title': episodeTitle ?? '',
                'episode_server_name': episodeServerName ?? '',
                'episode_number_raw': episodeServerNumber ?? '',
                'anime_name': item.title,
                'anime_type': item.contentType.name,
                'anime_id': animeId,
                'poster': episodePosterUrl ?? item.posterUrl,
                'progress': progress,
                // Additive AnimeWitcher fields preserve exact resume state while
                // remaining fully readable by the official app.
                'position': position,
                'duration': duration,
                'main_url': item.url,
                'episode_url': episodeUrl ?? '',
                'episode_number': episodeNumber ?? 0,
                'banner': item.bannerUrl ?? '',
                'provider': item.provider ?? animeWitcherProvider,
                'animewitcher_item': _compactItem(item),
              },
              token,
              serverTimestampFields: const <String>{'date_updated'},
            )
            .then((_) {}),
      ),
    );
    if (updateLastWatched) {
      operations.add(
        _authenticated(
          (token) => _firestore
              .setDocumentWithServerTimestamps(
                'users/${profile.documentId}/last_watched/$animeId',
                <String, dynamic>{'anime_id': animeId},
                token,
                serverTimestampFields: const <String>{'date'},
              )
              .then((_) {}),
        ),
      );
    }
    await Future.wait(operations);
    if (!_isCurrentProfile(profile)) return;
    final syncedAt = DateTime.now().millisecondsSinceEpoch;
    await _storage.markContinueWatchingItemSynced(
      item.url,
      accountUid: profile.uid,
      syncedAt: syncedAt,
    );
    if (updateLastWatched) {
      await _storage.markHistoryItemSynced(
        item.url,
        accountUid: profile.uid,
        syncedAt: syncedAt,
      );
    }
    if (episodeId != null) {
      _stopTimeCache['$animeId|$episodeId'] = cloudStopPosition;
    }
  }

  Future<void> _enqueueProgressWrite(
    String animeId,
    Future<void> Function() write,
  ) {
    final previous = _progressWriteQueues[animeId] ?? Future<void>.value();
    late final Future<void> operation;
    operation = previous.then<void>(
      (_) => write(),
      onError: (Object _, StackTrace __) => write(),
    );
    _progressWriteQueues[animeId] = operation;
    return operation.whenComplete(() {
      if (identical(_progressWriteQueues[animeId], operation)) {
        _progressWriteQueues.remove(animeId);
      }
    });
  }

  Future<void> removeContinueWatching(String mainUrl) async {
    final animeId = AnimeWitcherSyncIds.animeIdFromUrl(mainUrl);
    final profile = _profile;
    if (animeId == null || profile == null) return;
    final mutationId = _pendingMutationId(animeId);
    final revision = _nextMutationRevision();
    await _mutatePending(_pendingContinueDeletesKey, (values) {
      values[mutationId] = <String, dynamic>{
        'anime_id': animeId,
        'owner_uid': profile.uid,
        'revision': revision,
      };
    });
    if (!isSignedIn) return;
    await _deleteContinueWatchingRemote(animeId, profile);
    await _removePendingMutation(
      _pendingContinueDeletesKey,
      mutationId,
      revision,
    );
  }

  Future<void> _deleteContinueWatchingRemote(
    String animeId,
    AnimeWitcherProfile profile,
  ) {
    return _enqueueProgressWrite(animeId, () {
      if (!_isCurrentProfile(profile)) return Future<void>.value();
      return _authenticated(
        (token) => _firestore.deleteDocument(
          'users/${profile.documentId}/continue_watching/$animeId',
          token,
        ),
      );
    });
  }

  Future<void> _flushPendingContinueDeletes(AnimeWitcherProfile profile) async {
    final pending = _readPendingMutations(_pendingContinueDeletesKey);
    for (final entry in pending.entries) {
      if (!_isCurrentProfile(profile)) return;
      final mutation = entry.value;
      if (!_mutationBelongsToProfile(mutation, profile)) continue;
      final animeId = _optionalString(mutation['anime_id']);
      final revision = _optionalString(mutation['revision']);
      if (animeId == null || revision == null) continue;
      await _deleteContinueWatchingRemote(animeId, profile);
      await _removePendingMutation(
        _pendingContinueDeletesKey,
        entry.key,
        revision,
      );
    }
  }

  Future<void> _syncContinueWatching() async {
    final profile = _profile!;
    await _pendingStorageWrite;
    await _flushPendingContinueDeletes(profile);
    if (!_isCurrentProfile(profile)) return;
    final remoteDocs = await _authenticated(
      (token) => _firestore.listDocuments(
        'users/${profile.documentId}/continue_watching',
        token,
      ),
    );
    if (!_isCurrentProfile(profile)) return;

    final localByAnime = <String, Map<String, dynamic>>{};
    for (final raw in _storage.getContinueWatching()) {
      final id = AnimeWitcherSyncIds.animeIdFromUrl(
        (raw['url'] ?? '').toString(),
      );
      if (id != null) localByAnime[id] = raw;
    }
    final remoteByAnime = <String, FirestoreDocument>{};
    for (final document in remoteDocs) {
      final animeId =
          _optionalString(document.fields['anime_id']) ?? document.id;
      remoteByAnime[animeId] = document;
    }

    for (final entry in remoteByAnime.entries) {
      if (!_isCurrentProfile(profile)) return;
      final animeId = entry.key;
      final fields = entry.value.fields;
      final remoteDate = _dateValue(fields['date_updated']);
      final local = localByAnime[animeId];
      final resolution = resolveAnimeWitcherSyncConflict(
        remoteExists: true,
        localUpdatedAt: local == null ? 0 : _intValue(local['timestamp']),
        remoteUpdatedAt: remoteDate?.millisecondsSinceEpoch ?? 0,
        syncedAccountUid: _optionalString(local?['animeWitcherSyncedUid']),
        localSyncedAt: _intValue(local?['animeWitcherSyncedAt']),
        currentAccountUid: profile.uid,
      );
      if (local != null &&
          resolution == AnimeWitcherSyncResolution.uploadLocal &&
          _hasMeaningfulPlayback(local)) {
        await _uploadContinueWatchingEntry(local, profile);
        continue;
      }
      await _importRemoteContinueWatchingEntry(
        animeId: animeId,
        fields: fields,
        profile: profile,
        remoteDate: remoteDate,
      );
    }

    for (final entry in localByAnime.entries) {
      if (!_isCurrentProfile(profile)) return;
      if (remoteByAnime.containsKey(entry.key)) continue;
      final raw = entry.value;
      final resolution = resolveAnimeWitcherSyncConflict(
        remoteExists: false,
        localUpdatedAt: _intValue(raw['timestamp']),
        remoteUpdatedAt: 0,
        syncedAccountUid: _optionalString(raw['animeWitcherSyncedUid']),
        localSyncedAt: _intValue(raw['animeWitcherSyncedAt']),
        currentAccountUid: profile.uid,
      );
      if (resolution == AnimeWitcherSyncResolution.deleteLocal) {
        final url = _optionalString(raw['url']);
        if (url != null) await _storage.removeFromContinueWatching(url);
        continue;
      }
      if (_hasMeaningfulPlayback(raw)) {
        await _uploadContinueWatchingEntry(raw, profile);
      }
    }
  }

  Future<void> _uploadContinueWatchingEntry(
    Map<String, dynamic> raw,
    AnimeWitcherProfile profile,
  ) async {
    if (!_isCurrentProfile(profile)) return;
    final item = _itemFromHistory(raw);
    if (item == null) return;
    await saveContinueWatchingProgress(
      item: item,
      position: _intValue(raw['position']),
      duration: _intValue(raw['duration']),
      episodeUrl: _optionalString(raw['lastEpisodeUrl']),
      episodeNumber: _nullableInt(raw['episode']),
      episodeTitle: _originalEpisodeText(raw['episodeTitle']),
      episodeServerName: _originalEpisodeText(raw['episodeServerName']),
      episodeServerNumber: rawEpisodeNumberForDisplay(
        raw['episodeServerNumber'],
      ),
      episodePosterUrl: _optionalString(raw['episodePosterUrl']),
    );
  }

  Future<void> _importRemoteContinueWatchingEntry({
    required String animeId,
    required Map<String, dynamic> fields,
    required AnimeWitcherProfile profile,
    required DateTime? remoteDate,
  }) async {
    final item =
        _itemFromCompact(fields['animewitcher_item']) ??
        await _itemForAnimeId(animeId);
    if (item == null || !_isCurrentProfile(profile)) return;
    final episodeId = _optionalString(fields['episode_id']);
    // Older clients merge official fields without clearing newer metadata.
    final hasOriginalMetadata =
        fields['episode_id'] is String &&
        fields['episode_name'] is String &&
        fields['episode_number'] is int &&
        fields['episode_metadata_key'] ==
            jsonEncode([
              fields['episode_id'],
              fields['episode_name'],
              fields['episode_number'],
            ]);
    final episodeUrl =
        _optionalString(fields['episode_url']) ??
        (episodeId == null
            ? null
            : AnimeWitcherSyncIds.episodeUrl(animeId, episodeId));
    Map<String, dynamic>? previousLocal;
    final projected = _storage.runtimeType == StorageService
        ? _storage.tryReadContinueWatchingImportRow(
            animeId,
            animeIdFromUrl: AnimeWitcherSyncIds.animeIdFromUrl,
          )
        : null;
    if (projected != null) {
      previousLocal = projected.row;
    } else {
      for (final raw in _storage.getContinueWatching()) {
        final localAnimeId = AnimeWitcherSyncIds.animeIdFromUrl(
          (raw['url'] ?? '').toString(),
        );
        if (localAnimeId == animeId) {
          previousLocal = raw;
          break;
        }
      }
    }
    final sameEpisode =
        episodeUrl != null &&
        _optionalString(previousLocal?['lastEpisodeUrl']) == episodeUrl;
    final previousPosition = sameEpisode
        ? _intValue(previousLocal?['position'])
        : 0;
    final previousDuration = sameEpisode
        ? _intValue(previousLocal?['duration'])
        : 0;

    var stopTimePosition = 0;
    if (episodeId != null) {
      final stop = await _authenticated(
        (token) => _firestore.getDocument(
          'users/${profile.documentId}/episodes_watched/$animeId/'
          'stop_times/$episodeId',
          token,
        ),
      );
      stopTimePosition = _intValue(stop?.fields['stop_time']);
    }
    var position = stopTimePosition;
    if (position <= 0) position = _intValue(fields['position']);
    final remoteProgress = _intValue(fields['progress']).clamp(0, 100);
    var duration = _intValue(fields['duration']);
    if (duration <= 0 && position > 0 && remoteProgress > 0) {
      final watchedForEstimate = stopTimePosition > 0
          ? stopTimePosition + 2000
          : position;
      if (remoteProgress <= 2 && previousDuration > 0) {
        duration = previousDuration;
      } else if (remoteProgress >= 100) {
        duration = watchedForEstimate;
      } else {
        final minimumDuration =
            (watchedForEstimate * 100) / (remoteProgress + 1);
        final maximumDuration = (watchedForEstimate * 100) / remoteProgress;
        duration = ((minimumDuration + maximumDuration) / 2).round();
      }
    }
    if (duration <= 0 && previousDuration > 0) duration = previousDuration;
    if (position <= 0 && duration > 0 && remoteProgress > 0) {
      position = ((duration * remoteProgress) / 100).round();
    }
    if (position <= 0 && remoteProgress == 0 && previousPosition > 0) {
      position = previousPosition;
    }
    final syncedAt =
        remoteDate?.millisecondsSinceEpoch ??
        DateTime.now().millisecondsSinceEpoch;
    await _storage.saveContinueWatchingProgress(
      item,
      position,
      duration,
      lastEpisodeUrl: episodeUrl,
      episode: _cloudEpisodeNumber(fields),
      episodeTitle: hasOriginalMetadata && fields['episode_title'] is String
          ? fields['episode_title'] as String
          : _originalEpisodeText(fields['episode_name']),
      episodeServerName: hasOriginalMetadata
          ? (fields['episode_server_name'] is String
                ? fields['episode_server_name'] as String
                : null)
          : _originalEpisodeText(fields['episode_name']),
      episodeServerNumber: hasOriginalMetadata
          ? rawEpisodeNumberForDisplay(fields['episode_number_raw'])
          : rawEpisodeNumberForDisplay(fields['episode_number']),
      episodePosterUrl: _optionalString(fields['poster']),
      progressPercent: remoteProgress,
      timestamp: syncedAt,
      syncedAccountUid: profile.uid,
      syncedAt: syncedAt,
    );
    if (episodeId != null) {
      _stopTimeCache['$animeId|$episodeId'] = position;
    }
  }

  bool _hasMeaningfulPlayback(Map<String, dynamic>? raw) {
    if (raw == null) return false;
    return _intValue(raw['position']) > 0 ||
        _intValue(raw['duration']) > 0 ||
        (_optionalString(raw['lastEpisodeUrl'])?.isNotEmpty ?? false);
  }

  // -------------------------------------------------------------------------
  // Mapping helpers
  // -------------------------------------------------------------------------

  Future<MultimediaItem?> _itemForAnimeId(String animeId) async {
    final cached = _resolvedAnimeCache[animeId];
    if (cached != null) return cached;
    final document = await _authenticated(
      (token) => _firestore.getDocument('anime_list/$animeId', token),
    );
    if (document == null) return null;
    final item = _animeItemFromCatalogFields(document.fields, animeId);
    if (item != null) {
      _resolvedAnimeCache[animeId] = item;
    }
    return item;
  }

  MultimediaItem? _animeItemFromCatalogFields(
    Map<String, dynamic> source,
    String animeId,
  ) {
    final own = _itemFromCompact(source['animewitcher_item']);
    if (own != null) return own;
    final details = _map(source['details']);
    final poster = _map(source['poster']);
    final title =
        _optionalString(source['name']) ??
        _optionalString(source['english_title']) ??
        animeId;
    final posterUrl = _firstString(<dynamic>[
      poster['large'],
      source['poster_uri'],
      poster['medium'],
      source['cover_uri'],
    ]);
    final banner = _firstString(<dynamic>[
      source['cover_uri'],
      poster['large'],
      source['poster_uri'],
    ]);
    final rawType = _firstString(<dynamic>[source['type'], details['type']]);
    final isMovie =
        rawType.toLowerCase().contains('movie') || rawType.contains('فيلم');
    return MultimediaItem(
      title: title,
      url: AnimeWitcherSyncIds.mainUrl(animeId),
      posterUrl: posterUrl,
      bannerUrl: banner.isEmpty ? posterUrl : banner,
      description:
          _optionalString(source['story']) ??
          _optionalString(source['description']) ??
          _optionalString(details['story']),
      contentType: isMovie
          ? MultimediaContentType.movie
          : MultimediaContentType.anime,
      provider: animeWitcherProvider,
      year: _yearValue(details['year'] ?? source['year']),
      catalogType: rawType.isEmpty ? null : rawType,
      score: _doubleValue(details['mal_mean'] ?? details['mal_score']),
    );
  }

  MultimediaItem? _animeItemFromRemoteDocument(
    FirestoreDocument document,
    String animeId, {
    bool isFavorite = false,
    MultimediaItem? cached,
  }) {
    final compact = _itemFromCompact(document.fields['animewitcher_item']);
    if (compact != null) {
      // Older native shelf snapshots may store a legacy provider label or a
      // nested episode URL. The list's doc_ref is authoritative; normalize
      // only snapshots whose native URL already proves the same anime ID.
      final item = AnimeWitcherSyncIds.animeIdFromUrl(compact.url) == animeId
          ? compact.copyWith(
              url: AnimeWitcherSyncIds.mainUrl(animeId),
              provider: animeWitcherProvider,
            )
          : compact;
      _resolvedAnimeCache[animeId] = item;
      return item;
    }
    final fields = document.fields;
    final details = _map(fields['details']);
    final poster = _map(fields['poster']);
    final title =
        _optionalString(fields['name']) ??
        _optionalString(fields['english_title']);
    final posterUrl = _firstString(<dynamic>[
      fields['image'],
      poster['large'],
      fields['poster_uri'],
      poster['medium'],
      fields['cover_uri'],
    ]);
    if (title != null && posterUrl.isNotEmpty) {
      final rawType = _firstString(<dynamic>[
        fields['anime_type'],
        if (isFavorite) fields['type'],
        details['type'],
      ]);
      final isMovie =
          rawType.toLowerCase().contains('movie') || rawType.contains('فيلم');
      final banner = _firstString(<dynamic>[
        fields['cover_uri'],
        cached?.bannerUrl,
        poster['large'],
        fields['image'],
        fields['poster_uri'],
      ]);
      final item = MultimediaItem(
        title: title,
        url: AnimeWitcherSyncIds.mainUrl(animeId),
        posterUrl: posterUrl,
        bannerUrl: banner.isEmpty ? posterUrl : banner,
        description:
            _optionalString(fields['story']) ??
            _optionalString(fields['description']) ??
            _optionalString(details['story']) ??
            cached?.description,
        contentType: isMovie
            ? MultimediaContentType.movie
            : (cached?.contentType == MultimediaContentType.movie
                  ? MultimediaContentType.movie
                  : MultimediaContentType.anime),
        provider: animeWitcherProvider,
        year: _yearValue(details['year'] ?? fields['year']) ?? cached?.year,
        catalogType: rawType.isEmpty ? cached?.catalogType : rawType,
        score:
            _doubleValue(details['mal_mean'] ?? details['mal_score']) ??
            cached?.score,
        status: cached?.status ?? ShowStatus.ongoing,
      );
      _resolvedAnimeCache[animeId] = item;
      return item;
    }
    if (cached != null &&
        cached.title.trim().isNotEmpty &&
        cached.posterUrl.trim().isNotEmpty) {
      return cached;
    }
    return null;
  }

  /// Match catalog search's large-poster preference, not the shelf document's
  /// `image` field (a thumbnail copied when the user added the title).
  String _largeLibraryPoster(Map<String, dynamic> fields) {
    final poster = _map(fields['poster']);
    final candidates = preferReachableArtwork(<String>[
      for (final key in const [
        'original',
        'full',
        'extraLarge',
        'extra_large',
        'extralarge',
        'xlarge',
        'large',
      ])
        _optionalString(poster[key]) ?? '',
      _optionalString(fields['poster_url_aniList']) ?? '',
      _optionalString(fields['posterUrlAniList']) ?? '',
    ]);
    return candidates.isEmpty ? '' : candidates.first;
  }

  void _cacheProfileLibraryStatistics(String uid, Map<String, dynamic> fields) {
    final animeCounts = _extractLibraryStats(fields['statistics_user_anime']);
    if (animeCounts.isNotEmpty) {
      unawaited(
        _storage.setCachedLibraryCounts(
          providerKey: 'native',
          accountKey: uid,
          mediaKindKey: 'anime',
          counts: animeCounts,
        ),
      );
    }
    final mangaCounts = _extractLibraryStats(fields['statistics_user_manga']);
    if (mangaCounts.isNotEmpty) {
      unawaited(
        _storage.setCachedLibraryCounts(
          providerKey: 'native',
          accountKey: uid,
          mediaKindKey: 'manga',
          counts: mangaCounts,
        ),
      );
    }
  }

  Map<String, int> _extractLibraryStats(dynamic raw) {
    final map = _map(raw);
    if (map.isEmpty) return const <String, int>{};
    final counts = <String, int>{};
    void put(LibraryCategory category, Iterable<String> keys) {
      for (final key in keys) {
        final value = _nullableInt(map[key]);
        if (value != null && value >= 0) {
          counts[category.storageKey] = value;
          return;
        }
      }
    }

    put(LibraryCategory.watching, const <String>['watching']);
    put(LibraryCategory.completed, const <String>['completed']);
    put(LibraryCategory.planToWatch, const <String>['pin', 'pinned']);
    put(LibraryCategory.continueLater, const <String>['onHold', 'on_Hold']);
    put(LibraryCategory.notInterested, const <String>[
      'noWatching',
      'no_watching',
    ]);
    return counts;
  }

  Map<String, dynamic> _compactItem(MultimediaItem item) => <String, dynamic>{
    'title': item.title,
    'url': item.url,
    'posterUrl': item.posterUrl,
    'bannerUrl': item.bannerUrl,
    'description': item.description,
    'type': item.contentType.name,
    'catalogType': item.catalogType,
    'provider': item.provider ?? animeWitcherProvider,
    'status': item.status.name,
    'year': item.year,
    'isDubbed': item.isDubbed,
    'score': item.score,
    'tmdbId': item.tmdbId,
    'imdbId': item.imdbId,
  };

  MultimediaItem? _itemFromCompact(dynamic raw) {
    final source = _map(raw);
    if (source.isEmpty || _optionalString(source['url']) == null) return null;
    try {
      return MultimediaItem.fromJson(source);
    } catch (_) {
      return null;
    }
  }

  MultimediaItem? _itemFromHistory(Map<String, dynamic> raw) {
    final url = _optionalString(raw['url']);
    if (url == null || AnimeWitcherSyncIds.animeIdFromUrl(url) == null) {
      return null;
    }
    return MultimediaItem(
      title: (raw['title'] ?? '').toString(),
      url: url,
      posterUrl: (raw['posterUrl'] ?? '').toString(),
      bannerUrl: _optionalString(raw['bannerUrl']),
      description: _optionalString(raw['description']),
      contentType: MultimediaItem.parseContentType(
        (raw['contentType'] ?? raw['type']).toString(),
      ),
      catalogType: _optionalString(raw['catalogType']),
      year: _nullableInt(raw['year']),
      isDubbed: raw['isDubbed'] == true,
      provider: _optionalString(raw['provider']) ?? animeWitcherProvider,
      tmdbId: _nullableInt(raw['tmdbId']),
      imdbId: _optionalString(raw['imdbId']),
    );
  }

  String? _animeIdFromFavorite(FirestoreDocument document) {
    final reference = _optionalString(
      document.fields['anime_doc_id'] ?? document.fields['doc_ref'],
    );
    if (reference == null) return document.id;
    return _lastPathSegment(reference);
  }

  String? _animeIdFromListDocument(FirestoreDocument document) {
    final reference = _optionalString(document.fields['doc_ref']);
    return reference == null ? document.id : _lastPathSegment(reference);
  }

  Future<MultimediaItem?> _itemForMangaId(String mangaId) async {
    final cached = _resolvedMangaCache[mangaId];
    if (cached != null) return cached;
    final document = await _authenticated(
      (token) => _firestore.getDocument('manga_list/$mangaId', token),
    );
    if (document == null) return null;
    final mapped = _mangaItemFromFields(document.fields, mangaId);
    if (mapped != null) {
      _resolvedMangaCache[mangaId] = mapped;
    }
    return mapped;
  }

  MultimediaItem? _mangaItemFromRemoteDocument(
    FirestoreDocument document,
    String mangaId, {
    bool isFavorite = false,
    MultimediaItem? cached,
  }) {
    final compact = _itemFromCompact(document.fields['animewitcher_item']);
    if (compact != null && compact.contentType == MultimediaContentType.manga) {
      _resolvedMangaCache[mangaId] = compact;
      return compact;
    }
    for (final key in const <String>['mangaModel', 'manga_model']) {
      final source = _map(document.fields[key]);
      if (source.isEmpty) continue;
      final mapped = _mangaItemFromFields(source, mangaId);
      if (mapped != null) {
        _resolvedMangaCache[mangaId] = mapped;
        return mapped;
      }
    }
    final fields = document.fields;
    final hasEmbeddedManga =
        _optionalString(
              fields['name'] ?? fields['manga_name'] ?? fields['title'],
            ) !=
            null &&
        _optionalString(
              fields['image'] ??
                  fields['poster_uri'] ??
                  fields['cover_uri'] ??
                  _map(fields['poster'])['large'] ??
                  _map(fields['poster'])['medium'],
            ) !=
            null;
    if (hasEmbeddedManga) {
      final mangaType = _optionalString(
        fields['manga_type'] ?? (isFavorite ? fields['type'] : null),
      );
      final mapped = _mangaItemFromFields(<String, dynamic>{
        ...fields,
        'type': mangaType ?? '',
      }, mangaId);
      if (mapped != null) {
        _resolvedMangaCache[mangaId] = mapped;
        return mapped;
      }
    }
    if (cached != null &&
        cached.title.trim().isNotEmpty &&
        cached.posterUrl.trim().isNotEmpty) {
      return cached;
    }
    return null;
  }

  MultimediaItem? _mangaItemFromFields(
    Map<String, dynamic> fields,
    String mangaId,
  ) {
    final source = <String, Object?>{...fields, 'objectID': mangaId};
    final item = mapAnimeWitcherMangaHit(source);
    return item.title.trim().isEmpty ? null : item;
  }

  String? _mangaIdFromListDocument(FirestoreDocument document) {
    final reference = _optionalString(
      document.fields['doc_ref'] ??
          document.fields['manga_doc_id'] ??
          document.fields['manga_id'],
    );
    return reference == null ? document.id : _lastPathSegment(reference);
  }

  String? _mangaIdFromFavorite(FirestoreDocument document) {
    final reference = _optionalString(
      document.fields['manga_doc_id'] ??
          document.fields['doc_ref'] ??
          document.fields['manga_id'],
    );
    return reference == null ? document.id : _lastPathSegment(reference);
  }

  String _mangaIdFromItem(MultimediaItem item) {
    final synced = item.syncData?['mangaId']?.trim() ?? '';
    if (synced.isNotEmpty) return synced;
    return _mangaIdFromUrl(item.url) ?? '';
  }

  String? _mangaIdFromUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    // Only the final two nonempty decoded path segments matter. Keep URI
    // decoding (including its errors) unchanged without copying the path.
    final segments = uri.pathSegments;
    var last = segments.length - 1;
    while (last >= 0 && segments[last].isEmpty) {
      last--;
    }
    if (last <= 0) return null;
    var parent = last - 1;
    while (parent >= 0 && segments[parent].isEmpty) {
      parent--;
    }
    if (parent < 0 || segments[parent] != 'manga') return null;
    final raw = segments[last].trim();
    // pathSegments already decoded this ID. Decoding it twice would send
    // a category removal to a different manga document for literal '%20'.
    return raw.isEmpty ? null : raw;
  }

  String _cloudType(LibraryCategory category) => switch (category) {
    LibraryCategory.watching => 'watching',
    LibraryCategory.continueLater => 'on_Hold',
    LibraryCategory.completed => 'completed',
    LibraryCategory.planToWatch => 'pin',
    LibraryCategory.notInterested => 'no_watching',
    LibraryCategory.favorite => 'pin',
  };

  LibraryCategory _categoryFromCloudType(dynamic raw) {
    return switch ((raw ?? '').toString()) {
      'watching' => LibraryCategory.watching,
      'completed' => LibraryCategory.completed,
      'no_watching' || 'noWatching' => LibraryCategory.notInterested,
      'on_Hold' || 'onHold' => LibraryCategory.continueLater,
      'pin' || 'pinned' => LibraryCategory.planToWatch,
      _ => LibraryCategory.planToWatch,
    };
  }

  bool _isCurrentProfile(AnimeWitcherProfile profile) {
    final current = _profile;
    return current != null &&
        current.documentId == profile.documentId &&
        current.uid == profile.uid;
  }

  bool _isCurrentSession(AnimeWitcherSession expected, int generation) {
    final current = _session;
    return generation == _sessionGeneration &&
        current != null &&
        current.uid == expected.uid;
  }

  // -------------------------------------------------------------------------
  // Custom anime lists (AnimeWitcher Android v1.5.1 Firestore protocol)
  // -------------------------------------------------------------------------

  String _customListsCollection(String profileDocumentId) =>
      'users/$profileDocumentId/custom_lists';

  String _customListPath(String profileDocumentId, String listId) =>
      'users/$profileDocumentId/custom_lists/$listId';

  String _customListAnimeCollection(String profileDocumentId, String listId) =>
      'users/$profileDocumentId/custom_lists/$listId/anime';

  String _customListAnimePath(
    String profileDocumentId,
    String listId,
    String animeId,
  ) => 'users/$profileDocumentId/custom_lists/$listId/anime/$animeId';

  Future<List<CustomLibraryList>> loadCustomLists() async {
    final profile = _profile;
    if (profile == null || _session == null) {
      return const <CustomLibraryList>[];
    }
    return _authenticated((token) async {
      final listDocs = await _firestore.listDocuments(
        _customListsCollection(profile.documentId),
        token,
      );
      final activeDocs = listDocs
          .where((doc) {
            if (doc.fields['deleting'] == true) return false;
            final name = _optionalString(doc.fields['name']) ?? '';
            return isCustomListNameValid(name);
          })
          .toList(growable: false);

      final loaded = await Future.wait(
        activeDocs.map((doc) async {
          final animeDocs = await _firestore.listDocuments(
            _customListAnimeCollection(profile.documentId, doc.id),
            token,
          );
          final orderedAnime = [
            for (final animeDoc in animeDocs)
              (
                animeDoc,
                _dateValue(
                      animeDoc.fields['created_at'],
                    )?.millisecondsSinceEpoch ??
                    0,
              ),
          ]..sort((a, b) {
              final byDate = b.$2.compareTo(a.$2);
              return byDate != 0 ? byDate : a.$1.id.compareTo(b.$1.id);
            });

          final seenUrls = <String>{};
          final items = <MultimediaItem>[];
          for (final (animeDoc, _) in orderedAnime) {
            final animeId = animeDoc.id.trim();
            if (animeId.isEmpty) continue;
            final name = _optionalString(animeDoc.fields['name']) ?? animeId;
            final posterUrl =
                _optionalString(animeDoc.fields['poster_uri']) ?? '';
            final year = _yearValue(animeDoc.fields['year']);
            final snapshot = customListTitleSnapshot(
              MultimediaItem(
                title: name,
                url: AnimeWitcherSyncIds.mainUrl(animeId),
                posterUrl: posterUrl,
                contentType: MultimediaContentType.anime,
                provider: animeWitcherProvider,
                year: year,
              ),
            );
            if (snapshot != null && seenUrls.add(snapshot.url)) {
              items.add(snapshot);
            }
          }

          final rawName = (_optionalString(doc.fields['name']) ?? '').trim();
          final rawDescription =
              (doc.fields['description']?.toString() ?? '').trim();
          final description = isCustomListDescriptionValid(rawDescription)
              ? rawDescription
              : rawDescription.substring(
                  0,
                  rawDescription.length.clamp(0, customListDescriptionLimit),
                );
          return CustomLibraryList(
            id: doc.id,
            name: rawName,
            description: description,
            cover: CustomListCover.fromFirestore(doc.fields['cover']),
            items: items,
          );
        }),
      );

      loaded.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      return List<CustomLibraryList>.unmodifiable(loaded);
    });
  }

  Future<void> createRemoteCustomList(CustomLibraryList list) async {
    final profile = _requireSignedInProfile();
    await _authenticated(
      (token) => _firestore.setDocumentWithServerTimestamps(
        _customListPath(profile.documentId, list.id),
        <String, dynamic>{
          'name': list.name,
          'description': list.description,
          'cover': list.cover.toFirestoreMap(),
        },
        token,
        serverTimestampFields: const <String>{'created_at'},
        merge: false,
      ),
    );
  }

  Future<void> updateRemoteCustomList(
    String listId, {
    String? name,
    String? description,
  }) => _patchRemoteCustomList(
    listId,
    <String, dynamic>{'name': ?name, 'description': ?description},
  );

  Future<void> updateRemoteCustomListCover(
    String listId,
    CustomListCover cover,
  ) => _patchRemoteCustomList(
    listId,
    <String, dynamic>{'cover': cover.toFirestoreMap()},
  );

  Future<void> _patchRemoteCustomList(
    String listId,
    Map<String, dynamic> fields,
  ) async {
    final profile = _requireSignedInProfile();
    if (fields.isEmpty) return;
    await _authenticated(
      (token) => _firestore.patchDocument(
        _customListPath(profile.documentId, listId),
        fields,
        token,
        requireExisting: true,
      ),
    );
  }

  Future<void> deleteRemoteCustomList(String listId) async {
    final profile = _requireSignedInProfile();
    final listPath = _customListPath(profile.documentId, listId);
    final animeCollection = _customListAnimeCollection(
      profile.documentId,
      listId,
    );
    await _authenticated((token) async {
      try {
        await _firestore.patchDocument(
          listPath,
          const <String, dynamic>{'deleting': true},
          token,
          requireExisting: true,
        );
      } on AnimeWitcherAccountException catch (error) {
        final message = error.message.toUpperCase();
        final missing =
            message.contains('NOT_FOUND') ||
            message.contains('NO DOCUMENT TO UPDATE');
        if (!missing) rethrow;
      }

      final animeDocs = await _firestore.listDocuments(animeCollection, token);
      for (final animeDoc in animeDocs) {
        await _firestore.deleteDocument(
          _customListAnimePath(profile.documentId, listId, animeDoc.id),
          token,
        );
      }
      await _firestore.deleteDocument(listPath, token);
    });
  }

  Future<void> addRemoteCustomListAnime(
    String listId,
    MultimediaItem item,
  ) async {
    final profile = _requireSignedInProfile();
    final animeId = customListAnimeId(item);
    if (animeId == null) {
      throw const AnimeWitcherAccountException(
        'invalid-anime',
        'Custom lists support AnimeWitcher anime only.',
      );
    }
    await _authenticated(
      (token) => _firestore.setDocumentWithServerTimestamps(
        _customListAnimePath(profile.documentId, listId, animeId),
        <String, dynamic>{
          'name': item.title.trim(),
          'year': item.year?.toString() ?? '',
          'poster_uri': item.posterUrl.trim(),
        },
        token,
        serverTimestampFields: const <String>{'created_at'},
        merge: false,
      ),
    );
  }

  Future<void> removeRemoteCustomListAnime(
    String listId,
    String animeId, {
    bool resetCoverToDefault = false,
  }) async {
    final profile = _requireSignedInProfile();
    final normalizedId = animeId.trim();
    if (normalizedId.isEmpty) return;
    await _authenticated((token) async {
      if (resetCoverToDefault) {
        await _firestore.patchDocument(
          _customListPath(profile.documentId, listId),
          <String, dynamic>{
            'cover': CustomListCover.defaultCover.toFirestoreMap(),
          },
          token,
          requireExisting: true,
        );
      }
      await _firestore.deleteDocument(
        _customListAnimePath(profile.documentId, listId, normalizedId),
        token,
      );
    });
  }

  String _lastSyncKey(String uid) =>
      'animewitcher_account_last_sync_v2:${Uri.encodeComponent(uid)}';
}

class _RemoteLibraryEntry {
  const _RemoteLibraryEntry({
    required this.category,
    required this.favorite,
    required this.document,
    required this.updatedAt,
  });

  final LibraryCategory? category;
  final bool favorite;
  final FirestoreDocument document;
  final DateTime? updatedAt;
}

Map<String, dynamic> _map(dynamic raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return <String, dynamic>{};
}

String? _originalEpisodeText(dynamic raw) =>
    raw is String && raw.trim().isNotEmpty ? raw : null;

String? _optionalString(dynamic raw) {
  final value = raw?.toString().trim() ?? '';
  return value.isEmpty ? null : value;
}

String _firstString(Iterable<dynamic> values) {
  for (final value in values) {
    final string = _optionalString(value);
    if (string != null) return string;
  }
  return '';
}

String _lastPathSegment(String value) {
  // Keep the last nonempty slash-delimited segment without allocating the
  // other segments or a filtered list. An empty/all-slash reference still
  // returns the original value, and decoding happens exactly once below.
  var end = value.length;
  while (end > 0 && value.codeUnitAt(end - 1) == 47) {
    end--;
  }
  if (end == 0) return value;
  final start = value.lastIndexOf('/', end - 1) + 1;
  final raw = value.substring(start, end);
  try {
    return Uri.decodeComponent(raw);
  } catch (_) {
    return raw;
  }
}

String _emailName(String? email) {
  final value = email?.trim() ?? '';
  if (value.isEmpty) return 'AnimeWitcher User';
  return value.split('@').first;
}

int _intValue(dynamic raw) {
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '') ?? 0;
}

int? _nullableInt(dynamic raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw.toString());
}

double? _doubleValue(dynamic raw) {
  if (raw is num) return raw.toDouble();
  return double.tryParse(raw?.toString() ?? '');
}

int? _yearValue(dynamic raw) {
  final match = RegExp(r'\b(?:19|20)\d{2}\b').firstMatch(raw?.toString() ?? '');
  return match == null ? null : int.tryParse(match.group(0)!);
}

DateTime? _latestDate(DateTime? first, DateTime? second) {
  if (first == null) return second;
  if (second == null) return first;
  return first.isAfter(second) ? first : second;
}

List<(FirestoreDocument, int)> _sortRecentHistoryDocuments(
  List<FirestoreDocument> documents,
) {
  // The sort and import both use the same date. Decode or convert each
  // document once, not again per comparison and then once more at import.
  final ordered = [
    for (final document in documents)
      (document, _dateValue(document.fields['date'])?.millisecondsSinceEpoch ?? 0),
  ];
  ordered.sort((a, b) => b.$2.compareTo(a.$2));
  return ordered;
}

DateTime? _dateValue(dynamic raw) {
  if (raw is DateTime) return raw;
  if (raw is num) return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
  return DateTime.tryParse(raw?.toString() ?? '');
}

int? _cloudEpisodeNumber(Map<String, dynamic> fields) {
  final explicit = _nullableInt(fields['episode_number']);
  if (explicit != null && explicit > 0) return explicit;
  for (final raw in <dynamic>[fields['episode_id'], fields['episode_name']]) {
    final label = _optionalString(raw);
    if (label == null) continue;
    final normalized = normalizeLocalizedDigits(label);
    final match = RegExp(r'\d+').firstMatch(normalized);
    final value = match == null ? null : int.tryParse(match.group(0)!);
    if (value != null && value > 0) return value;
  }
  return null;
}
