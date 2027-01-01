import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../storage/storage_service.dart';

enum AnimeLogoSource { tmdb, tvdb, cinemeta }

const defaultAnimeLogoSourceOrder = [
  AnimeLogoSource.tmdb,
  AnimeLogoSource.tvdb,
  AnimeLogoSource.cinemeta,
];

/// Local-only configuration. Do not serialize this snapshot or place
/// credentials in route, provider-family or cache keys.
final class AnimeLogoSettings {
  const AnimeLogoSettings({
    this.order = defaultAnimeLogoSourceOrder,
    this.tmdbCredential,
    this.tvdbApiKey,
    this.tvdbPin,
    this.secureStorageUnavailable = false,
  });

  final List<AnimeLogoSource> order;
  final String? tmdbCredential;
  final String? tvdbApiKey;
  final String? tvdbPin;
  final bool secureStorageUnavailable;

  bool hasCredential(AnimeLogoSource source) => switch (source) {
    AnimeLogoSource.tmdb => tmdbCredential != null,
    AnimeLogoSource.tvdb => tvdbApiKey != null,
    AnimeLogoSource.cinemeta => true,
  };
}

/// Strictly secure storage, separate from the OAuth migration store (whose
/// compatibility fallback would write a secret into ordinary Hive settings).
abstract interface class AnimeLogoCredentialStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

final animeLogoCredentialStoreProvider = Provider<AnimeLogoCredentialStore>(
  (ref) => const _PlatformAnimeLogoCredentialStore(),
);

final class _PlatformAnimeLogoCredentialStore
    implements AnimeLogoCredentialStore {
  const _PlatformAnimeLogoCredentialStore();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

final animeLogoSettingsProvider =
    AsyncNotifierProvider<AnimeLogoSettingsController, AnimeLogoSettings>(
      AnimeLogoSettingsController.new,
    );

const _orderKey = 'anime_clear_logo_source_order';
const _tmdbKey = 'anime_clear_logo_tmdb_credential';
const _tvdbKey = 'anime_clear_logo_tvdb_credentials';
const _secureReadLimit = Duration(seconds: 2);
final _printable = RegExp(r'^[\x21-\x7e]+$');

String? _credential(Object? raw, {required int maxLength}) {
  if (raw is! String || raw.length > maxLength + 16) return null;
  final value = raw.trim();
  return value.length <= maxLength && _printable.hasMatch(value) ? value : null;
}

String? _tmdbCredential(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  final key = trimmed.toLowerCase().startsWith('bearer ')
      ? trimmed.substring(7)
      : trimmed;
  return _credential(key, maxLength: 2048);
}

List<AnimeLogoSource> _readOrder(StorageService storage) {
  try {
    final raw = storage.getString(_orderKey);
    if (raw != null && raw.length <= 64) {
      final names = raw.split(',');
      if (names.length == AnimeLogoSource.values.length &&
          names.toSet().length == names.length &&
          AnimeLogoSource.values.every(
            (source) => names.contains(source.name),
          )) {
        return List.unmodifiable(names.map(AnimeLogoSource.values.byName));
      }
    }
  } catch (_) {
    // Invalid/stale preference. Reading settings does not overwrite it.
  }
  return defaultAnimeLogoSourceOrder;
}

typedef _SecureRead = ({String? value, bool unavailable});

Future<_SecureRead> _secret(AnimeLogoCredentialStore store, String key) async {
  try {
    return (
      value: await store.read(key).timeout(_secureReadLimit),
      unavailable: false,
    );
  } catch (_) {
    // Never propagate platform exceptions; they can contain sensitive details.
    return (value: null, unavailable: true);
  }
}

({String? key, String? pin}) _readTvdb(String? raw) {
  if (raw != null && raw.length <= 1024) {
    try {
      final value = jsonDecode(raw);
      if (value is Map<String, dynamic>) {
        final key = _credential(value['key'], maxLength: 256);
        final pin = _credential(value['pin'], maxLength: 128);
        if (key != null && (value['pin'] == null || pin != null)) {
          return (key: key, pin: pin);
        }
      }
    } catch (_) {
      // The decoder exception may contain the input. Do not report it.
    }
  }
  return (key: null, pin: null);
}

class AnimeLogoSettingsController extends AsyncNotifier<AnimeLogoSettings> {
  Future<void> _writes = Future<void>.value();

  @override
  Future<AnimeLogoSettings> build() async {
    // The order is local to this mounted application. A preview or a
    // partially initialized storage scope must still support key-free
    // Cinemeta, without subscribing to repeated storage-provider failures.
    var order = defaultAnimeLogoSourceOrder;
    try {
      order = _readOrder(ref.read(storageServiceProvider));
    } catch (_) {
      // No preference is available yet; do not write a replacement.
    }
    final AnimeLogoCredentialStore secure;
    try {
      secure = ref.read(animeLogoCredentialStoreProvider);
    } catch (_) {
      return AnimeLogoSettings(order: order, secureStorageUnavailable: true);
    }
    final results = await Future.wait([
      _secret(secure, _tmdbKey),
      _secret(secure, _tvdbKey),
    ]);
    final tvdb = _readTvdb(results[1].value);
    return AnimeLogoSettings(
      order: order,
      tmdbCredential: _tmdbCredential(results[0].value),
      tvdbApiKey: tvdb.key,
      tvdbPin: tvdb.pin,
      secureStorageUnavailable: results.any((read) => read.unavailable),
    );
  }

  Future<void> setOrder(List<AnimeLogoSource> order) {
    final draft = List<AnimeLogoSource>.unmodifiable(order);
    return _save((current) async {
      if (draft.length != AnimeLogoSource.values.length ||
          draft.toSet().length != draft.length) {
        throw const FormatException('Invalid source order');
      }
      if (Iterable<int>.generate(draft.length)
          .every((index) => draft[index] == current.order[index])) {
        return current;
      }
      await ref
          .read(storageServiceProvider)
          .setString(_orderKey, draft.map((source) => source.name).join(','));
      return AnimeLogoSettings(
        order: draft,
        tmdbCredential: current.tmdbCredential,
        tvdbApiKey: current.tvdbApiKey,
        tvdbPin: current.tvdbPin,
        secureStorageUnavailable: current.secureStorageUnavailable,
      );
    });
  }

  Future<void> setTmdbCredential(String? input) => _save((current) async {
    final key = _tmdbCredential(input);
    if (input != null && key == null) {
      throw const FormatException('Invalid credential format');
    }
    await _writeSecret(_tmdbKey, key);
    return AnimeLogoSettings(
      order: current.order,
      tmdbCredential: key,
      tvdbApiKey: current.tvdbApiKey,
      tvdbPin: current.tvdbPin,
      secureStorageUnavailable: current.secureStorageUnavailable,
    );
  });

  Future<void> setTvdbCredentials({required String? apiKey, String? pin}) =>
      _save((current) async {
        final key = _credential(apiKey, maxLength: 256);
        final pinValue = pin?.trim().isEmpty == true ? null : pin;
        final normalizedPin = _credential(pinValue, maxLength: 128);
        if ((apiKey != null && key == null) ||
            (pinValue != null && (normalizedPin == null || key == null))) {
          throw const FormatException('Invalid credential format');
        }
        // One Keychain/Keystore record makes replacing a key and PIN atomic.
        await _writeSecret(
          _tvdbKey,
          key == null ? null : jsonEncode({'key': key, 'pin': normalizedPin}),
        );
        return AnimeLogoSettings(
          order: current.order,
          tmdbCredential: current.tmdbCredential,
          tvdbApiKey: key,
          tvdbPin: normalizedPin,
          secureStorageUnavailable: current.secureStorageUnavailable,
        );
      });

  Future<void> _writeSecret(String key, String? value) async {
    final store = ref.read(animeLogoCredentialStoreProvider);
    try {
      if (value == null) {
        await store.delete(key);
      } else {
        await store.write(key, value);
      }
    } catch (_) {
      throw StateError('Secure storage is unavailable');
    }
  }

  // Publish only after persistence. Keeping one write queue avoids a late
  // credential write clobbering a source reorder (or vice versa).
  Future<void> _save(
    Future<AnimeLogoSettings> Function(AnimeLogoSettings) update,
  ) {
    final job = _writes.then((_) async {
      final current = await future;
      if (!ref.mounted) return;
      final next = await update(current);
      if (ref.mounted && !identical(current, next)) state = AsyncData(next);
    });
    _writes = job.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return job;
  }
}
