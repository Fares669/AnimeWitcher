import 'dart:io';

import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/data/anime4k_shader_manifest.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

late Directory _folder;

File _write(String name, String content) {
  final file = File(p.join(_folder.path, name));
  file.writeAsStringSync(content, flush: true);
  return file;
}

void main() {
  setUp(() {
    _folder = Directory.systemTemp.createTempSync('anime4k_manifest_test');
  });

  tearDown(() {
    if (_folder.existsSync()) _folder.deleteSync(recursive: true);
  });

  group('Anime4kShaderManifestCache', () {
    test('builds sorted entries with byte size and SHA-256', () async {
      final z = _write('z.glsl', '// z');
      final a = _write('a.glsl', '// alpha');
      _write('README.md', 'ignored');

      final cache = Anime4kShaderManifestCache();
      final manifest = await cache.load(_folder.path);

      expect(manifest.names, <String>['a.glsl', 'z.glsl']);
      final names = manifest.names;
      expect(manifest.names, same(names));
      expect(() => names.add('other.glsl'), throwsUnsupportedError);
      expect(manifest.entries, hasLength(2));
      expect(manifest.entries.first.name, 'a.glsl');
      expect(manifest.entries.first.size, a.lengthSync());
      expect(
        manifest.entries.first.sha256,
        sha256.convert(a.readAsBytesSync()).toString(),
      );
      expect(manifest.entries.last.size, z.lengthSync());
    });

    test('the normalized filename inventory is immutable and shared', () async {
      _write('one.glsl', '// one');
      _write('  two.glsl', '// two');
      final cache = Anime4kShaderManifestCache();
      final manifest = await cache.load(_folder.path);
      final names = manifest.normalizedNames;
      expect(names, {'one.glsl', 'two.glsl'});
      expect(manifest.normalizedNames, same(names));
      expect(() => names.add('other.glsl'), throwsUnsupportedError);
      expect((await cache.load(_folder.path)).normalizedNames, same(names));
      _write('three.glsl', '// three');
      final changed = await cache.load(_folder.path);
      expect(changed.normalizedNames, {'one.glsl', 'two.glsl', 'three.glsl'});
      expect(changed.normalizedNames, isNot(same(names)));
    });

    test('reuses an unchanged directory manifest', () async {
      _write('one.glsl', '// one');
      final cache = Anime4kShaderManifestCache();

      final first = await cache.load(_folder.path);
      final second = await cache.load(_folder.path);

      expect(identical(second, first), isTrue);
    });

    test('changed shader content invalidates the cached manifest', () async {
      final shader = _write('one.glsl', '// one');
      final cache = Anime4kShaderManifestCache();
      final first = await cache.load(_folder.path);

      // A different byte length makes invalidation deterministic even on
      // filesystems whose modification-time resolution is coarse.
      shader.writeAsStringSync('// one changed and longer', flush: true);
      final second = await cache.load(_folder.path);

      expect(identical(second, first), isFalse);
      expect(second.entries.single.sha256, isNot(first.entries.single.sha256));
    });

    test('adding or removing a shader invalidates the cache', () async {
      final one = _write('one.glsl', '// one');
      final cache = Anime4kShaderManifestCache();
      final first = await cache.load(_folder.path);

      _write('two.glsl', '// two');
      final withTwo = await cache.load(_folder.path);
      expect(withTwo.names, <String>['one.glsl', 'two.glsl']);
      expect(identical(withTwo, first), isFalse);

      one.deleteSync();
      final withoutOne = await cache.load(_folder.path);
      expect(withoutOne.names, <String>['two.glsl']);
      expect(identical(withoutOne, withTwo), isFalse);
    });

    test(
      'reuses ordered chains only within their exact shader manifest',
      () async {
        final source = _write(
          'Anime4K_Restore_CNN_M.glsl',
          '// initial shader',
        );
        _write('Anime4K_Clamp_Highlights.glsl', '// clamp');
        final cache = Anime4kShaderManifestCache();
        final first = await cache.load(_folder.path);
        for (final mode in Anime4kMode.values) {
          for (final quality in Anime4kQuality.values) {
            final baseline = resolveAnime4kChainFromNames(
              mode: mode,
              quality: quality,
              present: first.normalizedNames,
            );
            final memoized = first.resolveChain(mode, quality);
            expect(memoized.files, baseline.files);
            expect(memoized.missing, baseline.missing);
            expect(memoized.hash, first.pipelineHash(baseline.files));
            expect(
              first.resolveChain(mode, quality).files,
              same(memoized.files),
            );
            expect(
              () => memoized.files.add('fake.glsl'),
              throwsUnsupportedError,
            );
          }
        }
        final before = first.resolveChain(Anime4kMode.a, Anime4kQuality.m);
        expect(before.hash, isNotEmpty);
        source.writeAsStringSync('// a changed shader with different bytes');
        final changed = await cache.load(_folder.path);
        final after = changed.resolveChain(Anime4kMode.a, Anime4kQuality.m);
        expect(after.files, before.files);
        expect(after.hash, isNot(before.hash));
      },
    );

    test('pipeline hash is stable but intentionally order-sensitive', () async {
      _write('a.glsl', '// alpha');
      _write('b.glsl', '// beta');
      final manifest = await Anime4kShaderManifestCache().load(_folder.path);

      final first = manifest.pipelineHash(<String>['a.glsl', 'b.glsl']);
      final again = manifest.pipelineHash(<String>['a.glsl', 'b.glsl']);
      final reversed = manifest.pipelineHash(<String>['b.glsl', 'a.glsl']);

      expect(first, isNotEmpty);
      expect(again, first);
      expect(reversed, isNot(first));
    });

    test('pipeline hash fails closed for a file outside the manifest', () async {
      _write('a.glsl', '// alpha');
      final manifest = await Anime4kShaderManifestCache().load(_folder.path);

      expect(
        () => manifest.pipelineHash(<String>['missing.glsl']),
        throwsArgumentError,
      );
    });

    test('missing and blank directories produce an empty manifest', () async {
      final cache = Anime4kShaderManifestCache();
      final missing = p.join(_folder.path, 'not-there');

      expect((await cache.load(missing)).isEmpty, isTrue);
      expect((await cache.load('')).isEmpty, isTrue);
      expect((await cache.load('   ')).isEmpty, isTrue);
    });


    test('ordinary files and no-longer-directories do not leave a warm manifest', () async {
      final shader = _write('one.glsl', '// one');
      final cache = Anime4kShaderManifestCache();
      expect((await cache.load(shader.path)).isEmpty, isTrue);
      final original = await cache.load(_folder.path);
      expect(original.names, ['one.glsl']);
      expect(await cache.load(_folder.path), same(original));
      _folder.deleteSync(recursive: true);
      expect((await cache.load(_folder.path)).isEmpty, isTrue);
      final nonFolder = File(_folder.path)..writeAsStringSync('not a folder');
      try {
        expect((await cache.load(_folder.path)).isEmpty, isTrue);
      } finally {
        nonFolder.deleteSync();
      }
    });

    test('explicit invalidation forces a rebuild', () async {
      _write('one.glsl', '// one');
      final cache = Anime4kShaderManifestCache();
      final first = await cache.load(_folder.path);

      cache.invalidate(_folder.path);
      final second = await cache.load(_folder.path);

      expect(identical(second, first), isFalse);
      expect(second.entries.single.sha256, first.entries.single.sha256);
    });
  });
}
