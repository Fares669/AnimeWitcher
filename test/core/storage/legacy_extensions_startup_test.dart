import 'dart:io';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _stock = bool.fromEnvironment('LEGACY_EXTENSIONS_STARTUP_STOCK');

final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;

  @override
  Future<String?> getApplicationSupportPath() async => root.path;
}

Future<void> _fixture() async {
  final root = await Directory.systemTemp.createTemp('aw-unused-extension-box-');
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _Paths(root);
  SharedPreferences.setMockInitialValues({'legacy_reset_fixture': true});
  addTearDown(() async {
    await Hive.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Hive.init(root.path);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('startup leaves legacy extension records on disk until explicit reset', () async {
    await _fixture();
    const count = 1024;
    final value = 'legacy data'.padRight(2048, 'x');
    final rows = {
      for (var i = 0; i < count; i++)
        'legacy-$i': {'name': 'Fixture extension $i', 'old_data': value, 'id': i},
    };
    final seed = await Hive.openBox<dynamic>(StorageService.kExtensionsBox);
    await seed.putAll(rows);
    final file = File(seed.path!);
    await seed.close();
    expect(Hive.isBoxOpen(StorageService.kExtensionsBox), isFalse);
    final before = sha256.convert(await file.readAsBytes()).toString();
    final bytes = await file.length();
    expect(bytes, greaterThan(count * value.length));

    final opened = <String>[];
    final storage = StorageService.test(beforeOpenBox: (name) async {
      opened.add(name);
    });
    await storage.init();
    expect(opened, [
      StorageService.kLibraryBox,
      StorageService.kSettingsBox,
      if (_stock) StorageService.kExtensionsBox,
      StorageService.kHistoryBox,
      StorageService.kContinueWatchingBox,
    ]);
    final isOpen = Hive.isBoxOpen(StorageService.kExtensionsBox);
    expect(isOpen, _stock);
    final liveRows = isOpen ? Hive.box<dynamic>(StorageService.kExtensionsBox).length : 0;
    expect(liveRows, _stock ? count : 0);
    expect(storage.getLibraryItems(), isEmpty);
    expect(storage.getWatchHistory(), isEmpty);
    expect(storage.getContinueWatching(), isEmpty);
    expect(storage.getDownloadParallelParts(), greaterThan(0));
    final after = sha256.convert(await file.readAsBytes()).toString();
    expect(await file.length(), bytes);
    expect(after, before, reason: 'Normal startup must not rewrite legacy data');
    debugPrint('LEGACY_EXTENSIONS_STARTUP stock=$_stock opens=${opened.length} '
      'liveLegacyRows=$liveRows fileBytes=$bytes wire=$after');

    // Prove the previously written data remains usable, not merely that a
    // file of the same length exists. Neither result keeps the legacy box
    // open after this explicit test read.
    final checked = await Hive.openBox<dynamic>(StorageService.kExtensionsBox);
    expect(checked.toMap(), rows);
    await checked.close();
    expect(Hive.isBoxOpen(StorageService.kExtensionsBox), isFalse);
    expect(await Hive.boxExists(StorageService.kExtensionsBox), isTrue);

    await storage.clearPreferences();
    expect(await Hive.boxExists(StorageService.kExtensionsBox), isFalse);
    expect(await file.exists(), isFalse);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('factory reset also closes and removes a separately opened legacy box', () async {
    await _fixture();
    final storage = StorageService();
    await storage.init();
    expect(await Hive.boxExists(StorageService.kExtensionsBox), _stock,
      reason: 'Fresh installs need not create an obsolete cache file');

    final independent = await Hive.openBox<dynamic>(StorageService.kExtensionsBox);
    await independent.put('legacy', 'fixture');
    expect(independent.isOpen, isTrue);
    expect(await Hive.boxExists(StorageService.kExtensionsBox), isTrue);
    final path = File(independent.path!);
    await storage.clearPreferences();
    expect(independent.isOpen, isFalse);
    expect(Hive.isBoxOpen(StorageService.kExtensionsBox), isFalse);
    expect(await Hive.boxExists(StorageService.kExtensionsBox), isFalse);
    expect(await path.exists(), isFalse);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });
}
