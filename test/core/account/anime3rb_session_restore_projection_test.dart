import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/anime3rb_account_models.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

const _sessionKey = kAnime3rbSessionStorageKey;
const _sentinel = 'unrelated-local-setting';
const _boxName = 'anime3rb-session-projection-fixture';
const _secure = FlutterSecureStorage(aOptions: AndroidOptions());

final class _LegacyStorage extends StorageService {
  final reads = <String>[];
  final writes = <String>[];
  final removes = <String>[];

  @override
  String? getString(String key) {
    reads.add(key);
    return super.getString(key);
  }

  @override
  Future<void> setString(String key, String? value) async {
    await super.setString(key, value);
    writes.add(key);
  }

  @override
  Future<void> remove(String key) async {
    await super.remove(key);
    removes.add(key);
  }
}

// Exercise the real SecureTokenStorage implementation and its mocked
// platform backend. The optional gate only delays delivery of a completed
// real read, reproducing an account restore that finishes after sign-in.
final class _ObservedSecureStorage extends SecureTokenStorage {
  _ObservedSecureStorage(super.fallback);

  final reads = <String>[];
  final writes = <String>[];
  final deletes = <String>[];
  Completer<void>? readStarted;
  Future<void>? holdRead;

  @override
  Future<String?> read(String key) async {
    reads.add(key);
    final value = await super.read(key);
    final gate = holdRead;
    if (gate != null) {
      readStarted?.complete();
      await gate;
    }
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    await super.write(key, value);
    writes.add(key);
  }

  @override
  Future<void> delete(String key) async {
    await super.delete(key);
    deletes.add(key);
  }
}

final class _SyntheticBackend extends Fake implements Anime3rbAccountBackend {
  Anime3rbAccountSession? replacement;
  var profileReads = 0;
  var remoteSignOuts = 0;

  @override
  Future<Anime3rbProfile?> fetchProfile(String sessionCookie) async {
    profileReads++;
    final expected = replacement;
    if (expected == null || sessionCookie != expected.sessionCookie) {
      throw StateError('Unexpected account verification in local restore');
    }
    return expected.profile;
  }

  @override
  Future<void> signOut(String sessionCookie) async {
    remoteSignOuts++;
  }
}

final class _DuringCoercion {
  _DuringCoercion(this.text, this.change);
  final String text;
  final void Function() change;

  @override
  String toString() {
    change();
    return text;
  }
}

Anime3rbAccountSession _fixtureSession(String owner, int size) =>
    Anime3rbAccountSession(
      // Synthetic fixtures only. Never print session or cookie strings.
      sessionCookie: 'fixture_cookie=$owner; XSRF-TOKEN=fixture-$owner; '
          'watching-list=obsolete',
      csrfToken: 'fixture-csrf-$owner',
      comntoToken: 'fixture-comment-$owner',
      comntoRefreshToken: 'fixture-refresh-$owner',
      updatedAtMillis: 1700001000000,
      profile: Anime3rbProfile(
        accountId: owner,
        userSlug: 'fixture-$owner',
        displayName: 'Fixture $owner',
        email: '$owner@example.invalid',
        avatarUrl: 'https://example.invalid/$owner.png',
        xtreamUsername: 'fixture-user',
        xtreamQuality: '1080p',
        unreadNotifications: 7,
        counts: Anime3rbListCounts(
          watching: size, completed: 17, onHold: 3, dropped: 2,
          planToWatch: 23, ratings: 31,
        ),
        watchingProgress: {
          for (var i = 0; i < size; i++)
            '$owner-series-$i': Anime3rbWatchingProgress(
              slug: '$owner-series-$i',
              episodeNumber: i + 1,
              timeSeconds: (i + 1) / 2.0,
              progressPercent: (i % 100).toDouble(),
              updatedAtMillis: 1700000000000 + i,
            ),
        },
      ),
    );

Future<Box<dynamic>> _reopenedSettings(Map<String, Object?> seed) async {
  final root = await Directory.systemTemp.createTemp('aw-anime3rb-restore-');
  Hive.init(root.path);
  addTearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });
  final box = await Hive.openBox<dynamic>(_boxName);
  await box.putAll(seed);
  await box.close();
  return Hive.openBox<dynamic>(_boxName);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => FlutterSecureStorage.setMockInitialValues({}));

  test('Anime3rb returning secure session restores owned profile JSON without changing credentials or local storage', () async {
    const count = 1200;
    final ownerA = _fixtureSession('owner-a', count);
    final ownerB = _fixtureSession('owner-b', 2);
    final rawA = ownerA.encode();
    final rawB = ownerB.encode();
    var box = await _reopenedSettings({
      // Secure storage wins over a stale fallback belonging to B.
      _sessionKey: rawB,
      _sentinel: 'keep',
    });
    FlutterSecureStorage.setMockInitialValues({_sessionKey: rawA});
    final storage = _LegacyStorage()..debugBindSettingsBox(box);
    final secure = _ObservedSecureStorage(storage);
    final backend = _SyntheticBackend();
    final service = Anime3rbAccountService(tokenStorage: secure, backend: backend);
    addTearDown(service.dispose);
    var notifications = 0;
    var invalidations = 0;
    service.addListener(() => notifications++);
    service.setOnSessionInvalidated(() => invalidations++);

    debugPrintSynchronously('C52_ANIME3RB_RESTORE_TRACE_BEGIN');
    await service.restoreSession();
    debugPrintSynchronously('C52_ANIME3RB_RESTORE_TRACE_END');
    expect(service.isSignedIn, isTrue);
    expect(service.accountId, ownerA.accountId);
    expect(service.profile!.watchingProgress, hasLength(count));
    expect(notifications, 1);
    expect(invalidations, 0);
    expect(service.usingInMemorySessionFallback, isFalse);
    expect(backend.profileReads, 0);
    expect(backend.remoteSignOuts, 0);
    expect(secure.reads, [_sessionKey]);
    expect(secure.writes, isEmpty);
    expect(secure.deletes, isEmpty);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
    expect(storage.removes, isEmpty);
    expect(box.get(_sessionKey) == rawB, isTrue);
    expect(box.get(_sentinel), 'keep');
    expect((await _secure.read(key: _sessionKey)) == rawA, isTrue);
    // A Boolean equality assertion keeps even synthetic session values out
    // of failure logs. The restored session must round-trip exactly.
    expect(service.session!.encode() == rawA, isTrue);
    final expectedProfile = ownerA.profile.toJson();
    expect(jsonEncode(service.profile!.toJson()) == jsonEncode(expectedProfile), isTrue);
    final expectedCookieProgress = <String, Object?>{
      for (final row in ownerA.profile.watchingProgress.values)
        row.slug: row.toCookieJson(),
      'updated_at': 1700000000000 + count - 1,
    };
    final expectedHeader = 'fixture_cookie=owner-a; XSRF-TOKEN=fixture-owner-a; '
        'watching-list=${Uri.encodeComponent(jsonEncode(expectedCookieProgress))}';
    expect(service.requestCookieHeader() == expectedHeader, isTrue);

    // A second independent decode must not share mutable profile state.
    final detached = Anime3rbAccountSession.tryDecode(rawA)!;
    detached.profile.watchingProgress.clear();
    expect(service.profile!.watchingProgress, hasLength(count));

    final expectedReferences = expectedProfile.length +
        ownerA.profile.counts.toJson().length +
        ownerA.profile.watchingProgress.values.fold<int>(
          0, (sum, row) => sum + row.toJson().length,
        );
    // Hash only the synthetic projected progress DTO, not credentials.
    final projection = jsonEncode(service.profile!.watchingProgress.values
        .map((row) => row.toJson()).toList());
    debugPrintSynchronously(
      'C52_ANIME3RB_RESTORE_WIRE rows=$count maps=${count + 2} '
      'fields=$expectedReferences reads=${secure.reads.length} '
      'notifications=$notifications remoteReads=${backend.profileReads} '
      'progressSha=${sha256.convert(utf8.encode(projection))}',
    );

    await service.signOut(notifyRemote: false);
    expect(service.session, isNull);
    expect(service.requestCookieHeader().isEmpty, isTrue);
    expect(invalidations, 1);
    expect(secure.deletes, [_sessionKey]);
    expect((await _secure.read(key: _sessionKey)) == null, isTrue);
    expect(box.containsKey(_sessionKey), isFalse);
    expect(box.get(_sentinel), 'keep');
    expect(backend.remoteSignOuts, 0);

    // A legacy-only returning account follows the real existing migration
    // path. It restores B's independent progress, not any previous A row.
    await box.put(_sessionKey, rawB);
    storage.removes.clear();
    final otherSecure = _ObservedSecureStorage(storage);
    final other = Anime3rbAccountService(
      tokenStorage: otherSecure, backend: backend,
    );
    addTearDown(other.dispose);
    await other.restoreSession();
    expect(other.accountId, ownerB.accountId);
    expect(other.session!.encode() == rawB, isTrue);
    expect(other.profile!.watchingProgress.keys, ownerB.profile.watchingProgress.keys);
    expect(other.profile!.watchingProgress.containsKey('owner-a-series-0'), isFalse);
    expect(otherSecure.reads, [_sessionKey]);
    expect(storage.reads, [_sessionKey]);
    expect(storage.removes, [_sessionKey]);
    expect(storage.writes, isEmpty);
    expect(box.containsKey(_sessionKey), isFalse);
    expect((await _secure.read(key: _sessionKey)) == rawB, isTrue);
    expect(backend.profileReads, 0);
    await box.close();
    box = await Hive.openBox<dynamic>(_boxName);
    storage.debugBindSettingsBox(box);
    expect(box.containsKey(_sessionKey), isFalse);
    expect(box.get(_sentinel), 'keep');
  });

  test('late secure restore cannot replace a different live Anime3rb account', () async {
    final prior = _fixtureSession('owner-a', 8);
    final replacement = _fixtureSession('owner-b', 1);
    final box = await _reopenedSettings({_sentinel: 'keep'});
    FlutterSecureStorage.setMockInitialValues({_sessionKey: prior.encode()});
    final storage = _LegacyStorage()..debugBindSettingsBox(box);
    final release = Completer<void>();
    final entered = Completer<void>();
    final secure = _ObservedSecureStorage(storage)
      ..readStarted = entered
      ..holdRead = release.future;
    final backend = _SyntheticBackend()..replacement = replacement;
    final service = Anime3rbAccountService(tokenStorage: secure, backend: backend);
    addTearDown(service.dispose);

    final held = service.restoreSession();
    Anime3rbAccountSession? live;
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      expect(service.isSignedIn, isFalse);
      await service.completeBrowserAuth(
        sessionCookie: replacement.sessionCookie,
        csrfToken: replacement.csrfToken,
      );
      live = service.session!;
      expect(live.accountId, replacement.accountId);
      expect(backend.profileReads, 1);
    } finally {
      release.complete();
      await held;
    }
    expect(service.session, same(live));
    expect(service.accountId, replacement.accountId);
    expect(service.profile!.watchingProgress.keys, replacement.profile.watchingProgress.keys);
    expect(service.profile!.watchingProgress.containsKey('owner-a-series-0'), isFalse);
    final persisted = await _secure.read(key: _sessionKey);
    expect(persisted == live!.encode(), isTrue);
    expect(secure.reads, [_sessionKey]);
    expect(secure.writes, [_sessionKey]);
    expect(storage.removes, [_sessionKey]);
    expect(box.get(_sentinel), 'keep');
  });

  test('Anime3rb session profile decode retains legacy coercions skips and malformed outcomes', () {
    final rawProfile = <String, Object?>{
      'accountId': ' owner-a ',
      'userSlug': 42,
      'displayName': ' Fixture ',
      'unreadNotifications': '5',
      'counts': {'watching': '2', 'completed': 1.8, 'ratings': 'invalid'},
      'watchingProgress': {
        ' duplicate ': {'video': '2', 'time': '3.5'},
        'valid': {'slug': 'ignored', 'video': 1, 'time': '6.25', 'progress': '9', 'updated_at': '8'},
        'duplicate': {'video': 3.5, 'progress': 'invalid', 'updated_at': -1},
        'zero': {'video': 0},
        'negative': {'video': -1},
        'bad': {'video': 'invalid'},
        'scalar': 123,
        ' ': {'video': 2},
      },
    };
    final raw = <String, Object?>{
      'sessionCookie': ' fixture_cookie=legacy ',
      'profile': rawProfile,
      'updatedAtMillis': 'invalid',
      'csrfToken': 7,
    };
    // Public defensive parser remains an independent projection oracle.
    final expected = Anime3rbProfile.fromJson(rawProfile)!;
    final session = Anime3rbAccountSession.tryDecode(jsonEncode(raw))!;
    expect(session.accountId, 'owner-a');
    expect(session.sessionCookie == 'fixture_cookie=legacy', isTrue);
    expect(session.csrfToken == '7', isTrue);
    expect(session.updatedAtMillis, 0);
    expect(jsonEncode(session.profile.toJson()) == jsonEncode(expected.toJson()), isTrue);
    expect(session.profile.watchingProgress.keys, ['duplicate', 'valid']);
    expect(session.profile.watchingProgress['duplicate']!.episodeNumber, 3);
    expect(session.profile.watchingProgress['duplicate']!.updatedAtMillis, -1);
    expect(session.profile.watchingProgress['valid']!.slug, 'valid');
    expect(session.profile.counts.watching, 2);
    expect(session.profile.counts.completed, 1);
    expect(session.profile.counts.ratings, 0);

    final unusual = Anime3rbAccountSession.tryDecode(jsonEncode({
      ...raw,
      'profile': {...rawProfile, 'counts': null, 'watchingProgress': {
        'non-finite': {'video': 1, 'time': 'NaN', 'progress': 'Infinity'},
      }},
    }))!;
    expect(unusual.profile.counts.watching, 0);
    expect(unusual.profile.watchingProgress['non-finite']!.timeSeconds.isNaN, isTrue);
    expect(unusual.profile.watchingProgress['non-finite']!.progressPercent.isInfinite, isTrue);

    for (final invalid in <String?>[
      null, '', ' ', '{broken', '[]',
      jsonEncode({...raw, 'sessionCookie': ''}),
      jsonEncode({...raw, 'profile': []}),
      jsonEncode({...raw, 'profile': {...rawProfile, 'accountId': ' '}}),
    ]) {
      expect(Anime3rbAccountSession.tryDecode(invalid), isNull);
    }
  });

  test('public Anime3rb profile and progress map parsers still take snapshots before coercion', () {
    final counts = <String, Object?>{'completed': '3', 'ratings': '4'};
    counts['watching'] = _DuringCoercion('2', () {
      counts['completed'] = '99';
    });
    final row = <String, Object?>{'time': '1.5', 'progress': '8', 'updated_at': '23'};
    row['video'] = _DuringCoercion('6', () {
      row['time'] = '999';
      row['progress'] = '99';
    });
    final profile = <String, Object?>{
      'userSlug': 'original-slug',
      'displayName': 'Original Name',
      'counts': counts,
      'watchingProgress': {' original-series ': row},
    };
    profile['accountId'] = _DuringCoercion(' owner ', () {
      profile['userSlug'] = 'replacement';
      profile['displayName'] = 'Replacement';
      profile['counts'] = {'watching': 99};
      profile['watchingProgress'] = <String, Object?>{};
    });
    final decoded = Anime3rbProfile.fromJson(profile)!;
    expect(decoded.accountId, 'owner');
    expect(decoded.userSlug, 'original-slug');
    expect(decoded.displayName, 'Original Name');
    expect(decoded.counts.watching, 2);
    expect(decoded.counts.completed, 3);
    final progress = decoded.watchingProgress['original-series']!;
    expect(progress.episodeNumber, 6);
    expect(progress.timeSeconds, 1.5);
    expect(progress.progressPercent, 8.0);
    expect(progress.updatedAtMillis, 23);

    expect(() => Anime3rbWatchingProgress.fromJson('valid', {1: 'bad', 'video': 1}),
        throwsA(isA<TypeError>()));
    expect(Anime3rbWatchingProgress.fromJson(' ', {1: 'bad'}), isNull);
    expect(() => Anime3rbProfile.fromJson({
      1: 'bad', 'accountId': 'owner', 'userSlug': 'slug', 'displayName': 'Name',
    }), throwsA(isA<TypeError>()));
    expect(() => Anime3rbProfile.fromJson({
      'accountId': 'owner', 'userSlug': 'slug', 'displayName': 'Name',
      'counts': {1: 'bad'},
    }), throwsA(isA<TypeError>()));
    expect(() => Anime3rbProfile.fromJson({
      'accountId': 'owner', 'userSlug': 'slug', 'displayName': 'Name',
      'watchingProgress': {'valid': {1: 'bad', 'video': 1}},
    }), throwsA(isA<TypeError>()));
    expect(Anime3rbProfile.fromJson({
      'accountId': '', 'userSlug': 'slug', 'displayName': 'Name',
      'counts': {1: 'bad'},
    }), isNull);
  });
}
