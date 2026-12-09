import 'dart:io';

import 'package:animewitcher/features/player/presentation/subtitle_font_file.dart';
import 'package:animewitcher/features/player/presentation/subtitle_typography.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'custom subtitle loader preserves bundled font bytes and missing files',
    () async {
      final source = File('assets/fonts/readex_pro/ReadexPro-Regular.ttf');
      final folder = await Directory.systemTemp.createTemp('subtitle-font-');
      try {
        final path = '${folder.path}/subtitle.ttf';
        expect(await readSubtitleFontFile(path), isNull);
        expect(await loadCustomSubtitleFont(path), isFalse);
        expect(await readSubtitleFontFile(folder.path), isNull);
        final copy = await source.copy(path);
        expect(
          await readSubtitleFontFile(path),
          orderedEquals(await source.readAsBytes()),
        );
        expect(await loadCustomSubtitleFont(path), isTrue);
        await copy.delete();
        expect(await loadCustomSubtitleFont(path), isFalse);
      } finally {
        await folder.delete(recursive: true);
      }
    },
  );
}
