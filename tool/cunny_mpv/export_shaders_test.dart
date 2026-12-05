// Test-only: export the exact checked-and-adapted bundled shader used by the
// runtime. Invoked by check.py with a fresh temporary output directory. Keeping
// a second Python rewrite of the GLSL here would only test a lookalike.
import 'dart:io';

import 'package:animewitcher/features/player/data/cunny_model_assets.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const destination = String.fromEnvironment('CUNNY_TEST_EXPORT');
  test('materialize the real player shader candidates', () async {
    final dir = Directory(destination);
    expect(dir.existsSync(), isTrue);
    expect(dir.listSync(), isEmpty);
    final cache = await dir.createTemp('assets-');
    final assets = CunnyModelAssets(
      bundle: _ParityBundle(),
      cache: () async => cache,
    );
    for (final (name, family, nativeSize) in [
      ('soft', CunnyFamily.soft, false),
      ('ds', CunnyFamily.ds, false),
      ('ds-native', CunnyFamily.ds, true),
      ('nvl', CunnyFamily.nvl, false),
    ]) {
      for (final sharpness
          in family == CunnyFamily.ds
              ? CunnyDsSharpness.values
              : const [CunnyDsSharpness.original]) {
        final suffix = sharpness == CunnyDsSharpness.original
            ? ''
            : '-${sharpness.name}';
        final route = await Directory('${dir.path}/$name$suffix').create();
        for (final p in CunnyPreset.values) {
          final path = await assets.shader(
            p,
            legacyGl: true,
            family: family,
            nativeSize: nativeSize,
            sharpness: sharpness,
          );
          await File(path).copy('${route.path}/${p.name}.glsl');
        }
      }
    }
  }, skip: destination.isEmpty);
}

// Retired SOFT shaders remain in the source checkout for offline numerical
// regression checks; they are not installed as Flutter assets. All active
// families must still resolve through the real packaged asset bundle.
class _ParityBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      key.startsWith('assets/cunny/soft/float/')
      ? ByteData.sublistView(await File(key).readAsBytes())
      : rootBundle.load(key);
}
