import 'dart:io';

import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cold storage migrates Auto and malformed values to manual choices',
    () async {
      final root = await Directory.systemTemp.createTemp('manual-connections-');
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() async {
        await Hive.close();
        PathProviderPlatform.instance = original;
        await root.delete(recursive: true);
      });

      // Seed the legacy Hive settings box exactly as a previous install would.
      // A separate unrelated preference proves migration is narrowly scoped.
      Hive.init(root.path);
      var box = await Hive.openBox<dynamic>(StorageService.kSettingsBox);
      const unrelated = 'raw_download_checkpoint_fixture';
      const checkpoint = <dynamic, dynamic>{'parts': 128, 'offset': 3067823};
      await box.put(unrelated, checkpoint);
      for (final (Object? raw, int expected) in <(Object?, int)>[
        (null, kDownloadPartsDefault),
        (0, kDownloadPartsDefault),
        ('0', kDownloadPartsDefault),
        ('nonsense', kDownloadPartsDefault),
        (double.infinity, kDownloadPartsDefault),
        (-7, kDownloadPartsDefault),
        (2.4, kDownloadPartsDefault),
        (1, 1),
        (2, 2),
        (3, 2),
        ('4', 4),
        (7, 4),
        (8.0, 8),
        (15, 8),
        (16, 16),
        (32, 32),
        (33, kDownloadPartsDefault),
      ]) {
        if (raw == null) {
          await box.delete(kDownloadPartsSettingKey);
        } else {
          await box.put(kDownloadPartsSettingKey, raw);
        }
        await Hive.close();

        final store = StorageService();
        await store.init();
        expect(store.getDownloadParallelParts(), expected, reason: '$raw');
        box = Hive.box<dynamic>(StorageService.kSettingsBox);
        expect(box.get(kDownloadPartsSettingKey), isA<int>());
        expect(box.get(kDownloadPartsSettingKey), expected, reason: '$raw');
        expect(box.get(unrelated), equals(checkpoint));
      }

      final store = StorageService();
      await store.init();
      for (final choice in kDownloadPartChoices) {
        await store.setDownloadParallelParts(choice);
        expect(store.getDownloadParallelParts(), choice);
      }
      await store.setDownloadParallelParts(32);
      await Hive.close();

      final restored = StorageService();
      await restored.init();
      expect(restored.getDownloadParallelParts(), 32);
      expect(
        Hive.box<dynamic>(StorageService.kSettingsBox).get(unrelated),
        equals(checkpoint),
      );
    },
  );
}
