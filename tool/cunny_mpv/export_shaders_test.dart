// Test-only: export the exact checked-and-adapted bundled shader used by the
// runtime. Invoked by check.py with a fresh temporary output directory. Keeping
// a second Python rewrite of the GLSL here would only test a lookalike.
import 'dart:io';

import 'package:animewitcher/features/player/data/cunny_model_assets.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const destination = String.fromEnvironment('CUNNY_TEST_EXPORT');
  test('materialize the real player shader candidates', () async {
    final dir = Directory(destination);
    expect(dir.existsSync(), isTrue);
    expect(dir.listSync(), isEmpty);
    final cache = await dir.createTemp('assets-');
    final assets = CunnyModelAssets(cache: () async => cache);
    for (final (name, ds, nativeSize) in [
      ('soft', false, false),
      ('ds', true, false),
      ('ds-native', true, true),
    ]) {
      final route = await Directory('${dir.path}/$name').create();
      for (final p in CunnyPreset.values) {
        final path = await assets.shader(
          p,
          legacyGl: true,
          ds: ds,
          nativeSize: nativeSize,
        );
        await File(path).copy('${route.path}/${p.name}.glsl');
      }
    }
  }, skip: destination.isEmpty);
}
