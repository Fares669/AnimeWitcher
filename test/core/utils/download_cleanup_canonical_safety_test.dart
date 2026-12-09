import 'dart:io';

import 'package:animewitcher/core/utils/download_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  test('series cleanup preserves a file created immediately before directory deletion', () async {
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-race-');
    addTearDown(() => sandbox.delete(recursive: true));
    final root = Directory(p.join(sandbox.path, 'anime'));
    final title = Directory(p.join(root.path, 'Example'));
    await title.create(recursive: true);
    final race = _InjectFileBeforeDelete(title.path);
    await IOOverrides.runWithIOOverrides(() => deleteSeriesFolderIfNoVideosRemain(
      File(p.join(title.path, 'deleted.mp4')), appDownloadRoots: [root.path],
    ), race);
    expect(await File(p.join(title.path, 'arrived.txt')).readAsString(), 'keep');
  });

  test('live protection still runs after checking existing owned ancestors', () async {
    final root = await Directory.systemTemp.createTemp('aw-cleanup-guard-');
    addTearDown(() => root.delete(recursive: true));
    final title = Directory(p.join(root.path, 'Title'));
    await title.create();
    final checked = <String>[];

    await deleteSeriesFolderIfNoVideosRemain(
      File(p.join(title.path, 'missing season', 'episode.mp4')),
      appDownloadRoots: [root.path],
      isProtected: (path) {
        checked.add(path);
        return true;
      },
    );
    expect(checked, [title.path]);
    expect(await title.exists(), isTrue);

    // Simulate a current writer arriving after the read-only worker checks.
    final arrived = File(p.join(title.path, 'live.part'));
    await deleteSeriesFolderIfNoVideosRemain(
      File(p.join(title.path, 'episode.mp4')),
      appDownloadRoots: [root.path],
      isProtected: (path) {
        expect(path, title.path);
        arrived.writeAsStringSync('current bytes');
        return false;
      },
    );
    expect(await arrived.readAsString(), 'current bytes');
  });

  test('series cleanup does not remove unknown empty child directories', () async {
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-user-folder-');
    addTearDown(() => sandbox.delete(recursive: true));
    final root = Directory(p.join(sandbox.path, 'anime'));
    final title = Directory(p.join(root.path, 'Example'));
    final userFolder = Directory(p.join(title.path, 'User folder'));
    await userFolder.create(recursive: true);
    await deleteSeriesFolderIfNoVideosRemain(File(p.join(title.path, 'deleted.mp4')),
      appDownloadRoots: [root.path]);
    expect(await userFolder.exists(), isTrue);
  });

  test('default cleanup preserves unrelated Downloads subtree', () async {
    if (Platform.isAndroid || Platform.isIOS) return;
    final root = await Directory.systemTemp.createTemp('aw-cleanup-platform-');
    addTearDown(() => root.delete(recursive: true));
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CleanupPathProvider(root.path);
    addTearDown(() => PathProviderPlatform.instance = original);
    final outside = File(p.join(root.path, 'Downloads', 'Private', 'keep.mp4'));
    await outside.parent.create(recursive: true);
    await outside.writeAsBytes([1, 2, 3]);

    expect(await deleteDownloadedVideo(outside), isFalse);
    expect(await outside.exists(), isTrue);
  });

  test('default cleanup recognizes V2 anime directory', () async {
    if (Platform.isAndroid || Platform.isIOS) return;
    final root = await Directory.systemTemp.createTemp('aw-cleanup-v2-');
    addTearDown(() => root.delete(recursive: true));
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CleanupPathProvider(root.path);
    addTearDown(() => PathProviderPlatform.instance = original);
    final video = File(p.join(root.path, 'anime', 'Show', 'episode.mp4'));
    await video.parent.create(recursive: true);
    await video.writeAsBytes([1, 2, 3]);

    expect(await deleteDownloadedVideo(video), isTrue);
    expect(await video.parent.exists(), isFalse);
    expect(await Directory(p.join(root.path, 'anime')).exists(), isTrue);
  });

  test('configured containment is segment-aware and traversal-safe', () {
    final root = p.join(
      Directory.systemTemp.path,
      'scope',
      'AnimeWitcher',
      'Downloads',
    );

    expect(
      pathIsInsideConfiguredAppDownloads(p.join(root, 'Show', 'ep.mp4'), [
        root,
      ]),
      isTrue,
    );
    expect(pathIsInsideConfiguredAppDownloads(root, [root]), isTrue);
    expect(
      pathIsInsideConfiguredAppDownloads(
        p.join(
          Directory.systemTemp.path,
          'scope',
          'AnimeWitcher',
          'DownloadsBackup',
          'ep.mp4',
        ),
        [root],
      ),
      isFalse,
    );
    expect(
      pathIsInsideConfiguredAppDownloads(
        p.join(root, '..', 'Private', 'ep.mp4'),
        [root],
      ),
      isFalse,
    );
  });

  test('configured containment rejects a lookalike root', () async {
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-root-');
    addTearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    final configuredRoot = Directory(
      p.join(sandbox.path, 'configured', 'AnimeWitcher', 'Downloads'),
    );
    await configuredRoot.create(recursive: true);
    final unconfiguredSeries = Directory(
      p.join(sandbox.path, 'unconfigured', 'AnimeWitcher', 'Downloads', 'Show'),
    );
    await unconfiguredSeries.create(recursive: true);

    expect(
      pathIsInsideConfiguredAppDownloads(unconfiguredSeries.path, [
        configuredRoot.path,
      ]),
      isFalse,
    );

    await deleteSeriesFolderIfNoVideosRemain(
      File(p.join(unconfiguredSeries.path, 'episode 01.mp4')),
      appDownloadRoots: [configuredRoot.path],
    );

    expect(
      await unconfiguredSeries.exists(),
      isTrue,
      reason:
          'a matching AnimeWitcher/Downloads suffix is not proof that this is '
          'one of the configured app-owned roots',
    );
  });

  test('configured empty series can be removed', () async {
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-empty-');
    addTearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });
    final downloads = Directory(
      p.join(sandbox.path, 'AnimeWitcher', 'Downloads'),
    );
    final series = Directory(p.join(downloads.path, 'Show'));
    await series.create(recursive: true);

    await deleteSeriesFolderIfNoVideosRemain(
      File(p.join(series.path, 'episode 01.mp4')),
      appDownloadRoots: [downloads.path],
    );

    expect(await series.exists(), isFalse);
    expect(await downloads.exists(), isTrue);
  });

  test('deleteDownloadedVideo preserves an external lookalike file', () async {
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-file-');
    addTearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });
    final configuredRoot = Directory(
      p.join(sandbox.path, 'configured', 'AnimeWitcher', 'Downloads'),
    );
    await configuredRoot.create(recursive: true);
    final externalSeries = Directory(
      p.join(sandbox.path, 'external', 'AnimeWitcher', 'Downloads', 'Show'),
    );
    await externalSeries.create(recursive: true);
    final externalFile = File(p.join(externalSeries.path, 'episode 01.mp4'));
    final externalTemp = File('${externalFile.path}.part');
    await externalFile.writeAsBytes([1, 2, 3]);
    await externalTemp.writeAsBytes([4, 5, 6]);

    final deleted = await deleteDownloadedVideo(
      externalFile,
      appDownloadRoots: [configuredRoot.path],
    );

    expect(deleted, isFalse);
    expect(await externalFile.exists(), isTrue);
    expect(await externalTemp.exists(), isTrue);
  });

  test(
    'series cleanup never recursively deletes unknown user content',
    () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'aw-cleanup-safety-',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final downloads = Directory(
        p.join(sandbox.path, 'AnimeWitcher', 'Downloads'),
      );
      final series = Directory(p.join(downloads.path, 'Show'));
      await series.create(recursive: true);
      final unknown = File(p.join(series.path, 'notes.txt'));
      await unknown.writeAsString('keep me');

      final deletedEpisode = File(
        p.join(series.path, 'Season 1', 'episode 01.mp4'),
      );
      await deleteSeriesFolderIfNoVideosRemain(
        deletedEpisode,
        appDownloadRoots: [downloads.path],
      );

      expect(await unknown.exists(), isTrue);
      expect(await series.exists(), isTrue);
    },
  );

  test(
    'series cleanup preserves recoverable partial and assembling evidence',
    () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'aw-cleanup-owned-',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final downloads = Directory(
        p.join(sandbox.path, 'AnimeWitcher', 'Downloads'),
      );
      final series = Directory(p.join(downloads.path, 'Show'));
      final season = Directory(p.join(series.path, 'Season 1'));
      await season.create(recursive: true);
      final partial = File(p.join(season.path, 'episode 01.mp4.part'));
      final assembling = File(p.join(season.path, 'episode 01.mp4.assembling'));
      final manifest = File(p.join(season.path, 'manifest.json.tmp'));
      await partial.writeAsBytes([1, 2, 3]);
      await assembling.writeAsBytes([4, 5, 6]);
      await manifest.writeAsString('{}');

      await deleteSeriesFolderIfNoVideosRemain(
        File(p.join(season.path, 'episode 01.mp4')),
        appDownloadRoots: [downloads.path],
      );

      expect(await partial.exists(), isTrue);
      expect(await assembling.exists(), isTrue);
      expect(await manifest.exists(), isTrue);
      expect(await series.exists(), isTrue);
    },
  );

  test('extensionless media-looking content is not treated as temp', () async {
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-plain-');
    addTearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });
    final downloads = Directory(
      p.join(sandbox.path, 'AnimeWitcher', 'Downloads'),
    );
    final series = Directory(p.join(downloads.path, 'Show'));
    await series.create(recursive: true);
    final extensionless = File(p.join(series.path, 'episode-final'));
    await extensionless.writeAsBytes([1, 2, 3, 4]);

    await deleteSeriesFolderIfNoVideosRemain(
      File(p.join(series.path, 'episode 01.mp4')),
      appDownloadRoots: [downloads.path],
    );

    expect(await extensionless.exists(), isTrue);
    expect(await series.exists(), isTrue);
  });

  test('series cleanup does not traverse a symlink escape', () async {
    if (Platform.isWindows) return;
    final sandbox = await Directory.systemTemp.createTemp('aw-cleanup-link-');
    addTearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });
    final downloads = Directory(
      p.join(sandbox.path, 'AnimeWitcher', 'Downloads'),
    );
    await downloads.create(recursive: true);
    final outside = Directory(p.join(sandbox.path, 'outside'));
    await outside.create();
    final unknown = File(p.join(outside.path, 'notes.txt'));
    await unknown.writeAsString('outside');
    final link = Link(p.join(downloads.path, 'Show'));
    await link.create(outside.path);

    await deleteSeriesFolderIfNoVideosRemain(
      File(p.join(link.path, 'Season 1', 'episode 01.mp4')),
      appDownloadRoots: [downloads.path],
    );

    expect(await link.exists(), isTrue);
    expect(await unknown.exists(), isTrue);
  });
}

final class _CleanupPathProvider extends PathProviderPlatform {
  _CleanupPathProvider(this.downloads);
  final String downloads;

  @override
  Future<String?> getDownloadsPath() async => downloads;
}

final class _InjectFileBeforeDelete extends IOOverrides {
  _InjectFileBeforeDelete(this.target);
  final String target;
  int deletes = 0;
  @override
  Directory createDirectory(String path) => _RaceDirectory(super.createDirectory(path), this);
}

final class _RaceDirectory implements Directory {
  _RaceDirectory(this.delegate, this.race);
  final Directory delegate;
  final _InjectFileBeforeDelete race;
  @override
  String get path => delegate.path;
  @override
  Directory get parent => race.createDirectory(p.dirname(path));
  @override
  Directory get absolute => race.createDirectory(delegate.absolute.path);
  @override
  Future<bool> exists() => delegate.exists();
  @override
  Future<String> resolveSymbolicLinks() => delegate.resolveSymbolicLinks();
  @override
  String resolveSymbolicLinksSync() => delegate.resolveSymbolicLinksSync();
  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      delegate.list(recursive: recursive, followLinks: followLinks);
  @override
  Future<Directory> delete({bool recursive = false}) async {
    if (p.normalize(path) == p.normalize(race.target)) {
      race.deletes++;
      await File(p.join(path, 'arrived.txt')).writeAsString('keep');
    }
    await delegate.delete(recursive: recursive);
    return this;
  }
  @override
  void deleteSync({bool recursive = false}) {
    if (p.normalize(path) == p.normalize(race.target)) {
      File(p.join(path, 'arrived.txt')).writeAsStringSync('keep');
    }
    delegate.deleteSync(recursive: recursive);
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
