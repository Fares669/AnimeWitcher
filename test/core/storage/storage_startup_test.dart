import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
// Inject a temporary directory without touching real application storage.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;

  @override
  Future<String?> getApplicationSupportPath() async => root.path;
}

const _boxNames = <String>[
  StorageService.kLibraryBox,
  StorageService.kSettingsBox,
  StorageService.kExtensionsBox,
  StorageService.kHistoryBox,
  StorageService.kContinueWatchingBox,
];

const _migrationKey = 'continue_watching_storage_v1_migrated';

Future<void> _temporaryHive() async {
  final root = await Directory.systemTemp.createTemp('aw-storage-startup-');
  final original = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _Paths(root);
  addTearDown(() async {
    PathProviderPlatform.instance = original;
    await Hive.close();
    await root.delete(recursive: true);
  });
  Hive.init(root.path);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'independent box opens overlap, with migrations and recovery ready before UI',
    () async {
      await _temporaryHive();
      const url = 'https://animewitcher.com/watch/fixture';
      const owner = 'fixture-account';
      const resume = <String, dynamic>{
        'title': 'Fixture',
        'url': url,
        'position': 120,
        'duration': 400,
        'timestamp': 250,
        'animeWitcherSyncedUid': owner,
      };
      const episodeKey = 'EP_https://fixture.invalid/episode';
      const episodeResume = <String, dynamic>{
        ...resume,
        'position': 90,
        'episode': 2,
      };
      final library = await Hive.openBox<dynamic>(StorageService.kLibraryBox);
      await library.put(url, <String, dynamic>{
        'title': 'Fixture',
        'url': url,
        'type': 'anime',
        'libraryCategory': 'watching',
        'isFavorite': true,
        'animeWitcherSyncedUid': owner,
      });
      final settings = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
      await settings.putAll({
        kDownloadPartsSettingKey: 3, // Legacy value migrates to 2.
        'unrelated_setting': 'keep',
      });
      final history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
      await history.putAll({
        url: resume,
        episodeKey: episodeResume,
        'legacy_scalar': 42,
      });
      final extensions = await Hive.openBox<dynamic>(
        StorageService.kExtensionsBox,
      );
      await extensions.put('legacy_extension', 'keep');
      final extensionFile = File(extensions.path!);
      await Hive.close();
      // A partial trailing frame should be recovered by Hive without touching
      // the simultaneously opening history box or losing the preceding value.
      final intactLength = await extensionFile.length();
      await extensionFile.writeAsBytes([0x07, 0x00], mode: FileMode.append);

      final requested = <String>[];
      final started = {
        for (final name in _boxNames) name: Completer<void>(),
      };
      final release = {
        for (final name in _boxNames) name: Completer<void>(),
      };
      final store = StorageService.test(
        beforeOpenBox: (name) {
          requested.add(name);
          started[name]!.complete();
          return release[name]!.future;
        },
      );
      var ready = false;
      final initialization = store.init().then<void>((_) {
        ready = true;
      });
      Future<void> waitForOpen(String name) async {
        await Future.any<void>([
          started[name]!.future,
          initialization.then<void>((_) {
            if (!started[name]!.isCompleted) {
              throw StateError('Storage initialized without opening $name');
            }
          }),
        ]);
      }
      try {
        // No clock benchmarks or waiting for disk speeds: neither opener is
        // allowed to proceed until the test observes both invocations.
        await waitForOpen(StorageService.kLibraryBox);
        expect(requested, _boxNames.take(2));
        expect(ready, isFalse);
        release[StorageService.kLibraryBox]!.complete();
        release[StorageService.kSettingsBox]!.complete();

        await waitForOpen(StorageService.kExtensionsBox);
        expect(requested, _boxNames.take(4));
        expect(
          Hive.box<dynamic>(StorageService.kSettingsBox).get(
            kDownloadPartsSettingKey,
          ),
          2,
        );
        release[StorageService.kExtensionsBox]!.complete();
        release[StorageService.kHistoryBox]!.complete();

        await waitForOpen(StorageService.kContinueWatchingBox);
        expect(requested, _boxNames);
        expect(ready, isFalse);
        expect(
          Hive.box<dynamic>(StorageService.kSettingsBox).get(_migrationKey),
          isNull,
        );
        expect(
          Hive.box<dynamic>(StorageService.kExtensionsBox).get(
            'legacy_extension',
          ),
          'keep',
        );
        expect(await extensionFile.length(), intactLength);
      } finally {
        // Let real opens drain before tearing down temporary files even if a
        // regression makes one of the assertions fail.
        for (final gate in release.values) {
          if (!gate.isCompleted) gate.complete();
        }
        await initialization;
      }

      expect(ready, isTrue);
      expect(store.getString('unrelated_setting'), 'keep');
      expect(store.getDownloadParallelParts(), 2);
      expect(
        store.peekOwnedAnimeLibraryMembership(url, accountUid: owner),
        isNotNull,
      );
      expect(
        store.peekOwnedAnimeLibraryMembership(url, accountUid: 'another-user'),
        isNull,
      );
      expect(store.getContinueWatching(), [resume]);
      expect(store.getWatchHistory(), [resume]);
      final migrated = Hive.box<dynamic>(StorageService.kContinueWatchingBox);
      expect(migrated.get(episodeKey), episodeResume);
      expect(migrated.containsKey('legacy_scalar'), isFalse);
      expect(
        Hive.box<dynamic>(StorageService.kSettingsBox).get(_migrationKey),
        isTrue,
      );

      // Migration remains one-time on a normal restart: clearing the resume
      // list must not restore entries from history or another owner's data.
      await store.clearAllContinueWatching();
      await Hive.close();
      final restarted = StorageService();
      await restarted.init();
      expect(restarted.getContinueWatching(), isEmpty);
      expect(restarted.getWatchHistory(), [resume]);
      expect(restarted.getLibraryItemSyncedAccountUid(url), owner);
    },
  );

  test('a failed open drains its sibling and skips later phases', () async {
    await _temporaryHive();
    final requested = <String>[];
    final started = Completer<void>();
    final releaseLibrary = Completer<void>();
    final failSettings = Completer<void>();
    // Also listen during teardown if a sequential regression has not yet
    // reached the settings opener. The real caller still sees the same error.
    unawaited(failSettings.future.catchError((Object _) {}));
    final failure = StateError('fixture open failed');
    final store = StorageService.test(
      beforeOpenBox: (name) {
        requested.add(name);
        if (name == StorageService.kLibraryBox) {
          started.complete();
          return releaseLibrary.future;
        }
        if (name == StorageService.kSettingsBox) {
          return failSettings.future;
        }
        return Future<void>.value();
      },
    );
    var settled = false;
    final result = store.init().then<Object?>(
      (_) {
        settled = true;
        return null;
      },
      onError: (Object error, StackTrace _) {
        settled = true;
        return error;
      },
    );
    try {
      await started.future;
      expect(requested, _boxNames.take(2));
      failSettings.completeError(failure);
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      expect(requested, _boxNames.take(2));
    } finally {
      if (!failSettings.isCompleted) failSettings.completeError(failure);
      releaseLibrary.complete();
      expect(await result, same(failure));
    }
    expect(Hive.isBoxOpen(StorageService.kLibraryBox), isTrue);
    expect(Hive.isBoxOpen(StorageService.kHistoryBox), isFalse);
    expect(Hive.isBoxOpen(StorageService.kContinueWatchingBox), isFalse);
  });
}
