import 'dart:io';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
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
    'cold poster restore avoids duplicating the stored typed JSON map',
    () async {
      final root = await Directory.systemTemp.createTemp('poster-restore-');
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() async {
        await Hive.close();
        PathProviderPlatform.instance = original;
        await root.delete(recursive: true);
      });
      var storage = StorageService();
      await storage.init();
      final expected = <String, String>{
        for (var id = 100000; id < 100600; id++)
          '$id': 'https://fixture.invalid/poster/$id.jpg',
        for (var id = 0; id < 300; id++)
          't:عنوان $id': 'https://fixture.invalid/title/$id.jpg',
      };
      await storage.setFallbackPosters(expected);
      await Hive.close();
      storage = StorageService();
      await storage.init();

      final dio = Dio();
      addTearDown(dio.close);
      debugPrint('ARTWORK_0067_RESTORE_BEGIN');
      final restored = ArtworkFallbackService(dio, storage);
      debugPrint('ARTWORK_0067_RESTORE_END');
      expect(restored.cached(100012), expected['100012']);
      expect(restored.cachedForTitle('  عنوان 5  '), expected['t:عنوان 5']);
      final loaded = storage.getFallbackPosters();
      expect(
        loaded.entries.map((e) => (e.key, e.value)),
        expected.entries.map((e) => (e.key, e.value)),
      );
      loaded['only new returned map'] = 'still mutable';
      expect(storage.getFallbackPosters(), expected);

      const key = 'artwork_fallback_posters_json';
      await storage.setString(
        key,
        '{"num":17,"mixed":[1,true],"n":null,"v":"x"}',
      );
      expect(storage.getFallbackPosters(), {
        'num': '17',
        'mixed': '[1, true]',
        'n': 'null',
        'v': 'x',
      });
      for (final invalid in ['not JSON', ' [] ', ' ', 'null']) {
        await storage.setString(key, invalid);
        expect(storage.getFallbackPosters(), isEmpty);
      }
    },
  );
}
