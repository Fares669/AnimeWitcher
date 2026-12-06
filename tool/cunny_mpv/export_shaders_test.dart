// Export the runtime NVL shader and the archived SOFT/DS controls for check.py.
// No retired weights or native-size DS adapter are required by the app.
import 'dart:io';

import 'package:animewitcher/features/player/data/cunny_model_assets.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'archived_shaders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const destination = String.fromEnvironment('CUNNY_TEST_EXPORT');
  test('materialize the real player shader candidates', () async {
    final dir = Directory(destination);
    expect(dir.existsSync(), isTrue);
    expect(dir.listSync(), isEmpty);
    final cache = await dir.createTemp('assets-');
    final assets = CunnyModelAssets(cache: () async => cache);
    // Only NVL is resolved through the production asset bundle. Keep
    // historical DS/SOFT comparisons reproducible from the verified checkout.
    for (final (name, family, nativeSize) in [
      ('soft', 'soft', false),
      ('ds', 'ds', false),
      ('ds-native', 'ds', true),
      ('nvl', 'nvl', false),
    ]) {
      for (final sharpness
          in family == 'ds'
              ? ArchivedDsSharpness.values
              : const [ArchivedDsSharpness.original]) {
        final suffix = sharpness == ArchivedDsSharpness.original
            ? ''
            : '-${sharpness.name}';
        final route = await Directory('${dir.path}/$name$suffix').create();
        for (final p in CunnyPreset.values) {
          final destination = File('${route.path}/${p.name}.glsl');
          if (family == 'nvl') {
            final shaVerified = await assets.shader(p, legacyGl: true);
            await File(shaVerified).copy(destination.path);
          } else {
            const soft = ['veryfast', 'faster', 'fast', '4x12', '4x16'];
            const ds = ['faster', 'fast', '2x12', '4x12', '4x16'];
            await destination.writeAsString(
              await archivedSource(
                family,
                (family == 'ds' ? ds : soft)[p.index],
                nativeSize: nativeSize,
                sharpness: sharpness,
              ),
            );
          }
        }
      }
    }
  }, skip: destination.isEmpty);
}
