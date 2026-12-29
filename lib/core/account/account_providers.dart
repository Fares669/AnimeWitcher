import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/secure_token_storage.dart';
import '../storage/storage_service.dart';
import 'animewitcher_account_models.dart';
import 'animewitcher_account_service.dart';
import 'animewitcher_watching_shelf_cache.dart';

final animeWitcherAccountServiceProvider = Provider<AnimeWitcherAccountService>(
  (ref) {
    return AnimeWitcherAccountService(
      storage: ref.watch(storageServiceProvider),
      secureStorage: ref.watch(secureTokenStorageProvider),
    );
  },
);

final animeWitcherWatchingShelfCacheProvider =
    Provider<AnimeWitcherWatchingShelfCache>((ref) {
      final cache = AnimeWitcherWatchingShelfCache(
        ref.watch(animeWitcherAccountServiceProvider),
        ref.watch(storageServiceProvider),
      );
      ref.onDispose(cache.dispose);
      return cache;
    });

final accountDataRevisionProvider = NotifierProvider<AccountDataRevision, int>(
  AccountDataRevision.new,
);

class AccountDataRevision extends Notifier<int> {
  int? _profileRevision;
  int _catalogRevision = 0;

  /// Last revision that may change the account or visible catalog. Progress
  /// updates still reach library and history without discarding search results.
  int get catalogRevision => _catalogRevision;

  @override
  int build() {
    _profileRevision = null;
    _catalogRevision = 0;
    return 0;
  }

  bool isProfileUpdate(int revision) => revision == _profileRevision;

  void bump({bool fromProfileUpdate = false, bool progressOnly = false}) {
    final next = state + 1;
    if (!progressOnly) _catalogRevision = next;
    _profileRevision = fromProfileUpdate ? next : null;
    state = next;
  }
}

final animeWitcherAccountControllerProvider =
    AsyncNotifierProvider<
      AnimeWitcherAccountController,
      AnimeWitcherAccountSnapshot
    >(AnimeWitcherAccountController.new);

class AnimeWitcherAccountController
    extends AsyncNotifier<AnimeWitcherAccountSnapshot> {
  AnimeWitcherAccountService get _service =>
      ref.read(animeWitcherAccountServiceProvider);

  int _operationGeneration = 0;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    final startupGeneration = ++_operationGeneration;
    final service = _service;
    final restored = await service.restoreCachedSession();
    // No session means refreshRestoredSession is a no-op. Publishing a data
    // revision anyway restarts Home's in-flight catalogue/news fetches and
    // invalidates local views even though a guest launch has changed no data.
    if (!service.hasRestorableSession) return restored;
    if (restored.isSignedIn) {
      unawaited(
        Future<void>.delayed(Duration.zero, () {
          ref.read(accountDataRevisionProvider.notifier).bump();
        }),
      );
    }

    // Do not block the More screen behind Firebase lookup/profile resolution
    // and a full sync on every app launch. The cached account is usable now;
    // validation still runs immediately in the background.
    unawaited(
      Future<void>.delayed(Duration.zero, () async {
        final refreshed = await _service.refreshRestoredSession();
        if (startupGeneration != _operationGeneration) return;
        state = AsyncData(refreshed);
        ref.read(accountDataRevisionProvider.notifier).bump();
      }),
    );
    return restored;
  }

  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    await _run(
      () => _service.signInWithEmail(email: email, password: password),
    );
  }

  Future<void> createEmailAccount({
    required String userName,
    required String email,
    required String password,
  }) async {
    await _run(() async {
      await _service.createEmailAccount(
        userName: userName,
        email: email,
        password: password,
      );
      return _service.snapshot;
    }, bumpData: false);
  }

  Future<void> resendEmailVerification({
    required String email,
    required String password,
  }) async {
    await _run(() async {
      await _service.resendEmailVerification(email: email, password: password);
      return _service.snapshot;
    }, bumpData: false);
  }

  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _service.sendPasswordResetEmail(email);
    } on AnimeWitcherAccountException catch (error) {
      // In this endpoint, invalid credentials can mean no account has this
      // address. Keep the public password-reset response neutral.
      if (error.code != 'invalid-credentials') rethrow;
    }
  }

  Future<void> updateProfile({
    required String userName,
    required String bio,
    required String country,
    required String birthYear,
    Uint8List? avatarBytes,
    Uint8List? coverBytes,
  }) async {
    await _run(
      () => _service.updateProfile(
        userName: userName,
        bio: bio,
        country: country,
        birthYear: birthYear,
        avatarBytes: avatarBytes,
        coverBytes: coverBytes,
      ),
      fromProfileUpdate: true,
    );
  }

  Future<void> updatePrivacySettings(
    AnimeWitcherPrivacySettings settings,
  ) async {
    await _run(() => _service.updatePrivacySettings(settings));
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    await _run(
      () => _service.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      ),
      bumpData: false,
    );
  }

  Future<void> requestEmailChange({
    required String newEmail,
    required String currentPassword,
  }) async {
    await _run(
      () => _service.requestEmailChange(
        newEmail: newEmail,
        currentPassword: currentPassword,
      ),
    );
  }

  Future<void> deleteAccount() async {
    await _run(_service.deleteAccount);
  }

  Future<void> syncNow() async {
    await _run(() async {
      // Startup/foreground sync uploads pending library edits without fetching
      // the complete remote library; visible shelves page 30 at a time.
      await _service.syncAll(includeLibrary: false);
      return _service.snapshot;
    }, progressSync: true);
  }

  Future<void> signOut() async {
    await _run(() async {
      await _service.signOut();
      return _service.snapshot;
    });
  }

  Future<void> _run(
    Future<AnimeWitcherAccountSnapshot> Function() operation, {
    bool bumpData = true,
    bool fromProfileUpdate = false,
    bool progressSync = false,
  }) async {
    _operationGeneration++;
    final previous = state.asData?.value ?? _service.snapshot;
    // Keep the authenticated account visible while a manual sync or sign-out
    // is in flight. Replacing a signed-in value with a bare AsyncLoading would
    // briefly swap the account screen back to the login form.
    if (!previous.isSignedIn) {
      state = const AsyncLoading<AnimeWitcherAccountSnapshot>();
    }
    try {
      final value = await operation();
      state = AsyncData(value);
      if (bumpData) {
        ref
            .read(accountDataRevisionProvider.notifier)
            .bump(
              fromProfileUpdate: fromProfileUpdate,
              // Sync updates lastSyncAt, but keeps the immutable profile.
              // Never carry results across a sign-in or privacy change.
              progressOnly:
                  progressSync &&
                  previous.isSignedIn &&
                  identical(previous.profile, value.profile),
            );
      }
    } catch (error, stackTrace) {
      state = previous.isSignedIn
          ? AsyncData(previous)
          : AsyncError(error, stackTrace);
      rethrow;
    }
  }
}
