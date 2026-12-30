import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_file_planner_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

// The paired CI source seam selects the existing Android branches and swaps
// only the public Downloads root for this unique, externally created temp
// directory. No production platform or path overrides are introduced.
const _fixtureRoot = String.fromEnvironment('AW_ANDROID_FIXTURE_ROOT');
const _stock = bool.fromEnvironment('AW_ANDROID_DESTINATION_STOCK');
const _count = 30;
final _item = MultimediaItem(
  title: 'Fixture Show',
  url: 'fixture://show',
  posterUrl: '',
);

final class _Paths extends PathProviderPlatform {
  _Paths(this.external, this.documents);

  final String external;
  final String documents;
  bool missingExternal = false;
  bool throwExternal = false;
  bool throwDocuments = false;
  int externalCalls = 0;
  int documentsCalls = 0;

  @override
  Future<String?> getExternalStoragePath() async {
    externalCalls++;
    if (throwExternal) throw StateError('External path unavailable');
    return missingExternal ? null : external;
  }

  @override
  Future<String?> getApplicationDocumentsPath() async {
    documentsCalls++;
    if (throwDocuments) throw StateError('Documents path unavailable');
    return documents;
  }
}

Future<void> _removeChild(String path) async {
  final type = await FileSystemEntity.type(path, followLinks: false);
  if (type == FileSystemEntityType.directory) {
    await Directory(path).delete(recursive: true);
  } else if (type == FileSystemEntityType.file) {
    await File(path).delete();
  } else if (type == FileSystemEntityType.link) {
    await Link(path).delete();
  }
}

final class _Fixture {
  _Fixture(String root)
    : public = p.join(root, 'public'),
      paths = _Paths(p.join(root, 'external'), p.join(root, 'documents'));

  final String public;
  final _Paths paths;

  String get publicMedia => p.join(public, 'anime');
  String get externalMedia => p.join(paths.external, 'anime');
  String get documentsMedia => p.join(paths.documents, 'Downloads', 'anime');
  (int, int) get calls => (paths.externalCalls, paths.documentsCalls);

  Future<void> clear() async {
    for (final path in [public, paths.external, paths.documents]) {
      await _removeChild(path);
    }
  }

  Future<void> configure({
    bool blockPublic = false,
    bool blockExternal = false,
    bool missingExternal = false,
    bool throwExternal = false,
    bool throwDocuments = false,
  }) async {
    await clear();
    if (blockPublic) await File(public).writeAsString('public blocked');
    if (blockExternal) await File(paths.external).writeAsString('external blocked');
    paths
      ..missingExternal = missingExternal
      ..throwExternal = throwExternal
      ..throwDocuments = throwDocuments
      ..externalCalls = 0
      ..documentsCalls = 0;
  }

  Future<String> plan(
    String filename, {
    Iterable<String> occupiedPaths = const [],
    String? providerId,
    MultimediaItem? item,
  }) => downloadDestinationPathV2(
    item ?? _item,
    filename: filename,
    providerId: providerId,
    occupiedPaths: occupiedPaths,
  );

  Future<void> planThirty(String expectedMediaRoot) async {
    final directory = Directory(p.join(expectedMediaRoot, _item.title));
    for (var i = 0; i < _count; i++) {
      final filename = 'episode-$i.mp4';
      expect(await plan(filename), p.join(directory.path, filename));
      expect(await directory.exists(), isTrue);
    }
    // The actual writable-directory probe creates and cleans an exclusive
    // temporary directory for every placement, never the final episode file.
    expect(await directory.list().toList(), isEmpty);
  }
}

Future<_Fixture> _fixture() async {
  expect(p.isAbsolute(_fixtureRoot), isTrue);
  expect(await Directory(_fixtureRoot).exists(), isTrue);
  final fixture = _Fixture(_fixtureRoot);
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = fixture.paths;
  addTearDown(() => PathProviderPlatform.instance = previous);
  addTearDown(fixture.clear);
  return fixture;
}

void main() {
  final skip = _fixtureRoot.isEmpty
      ? 'Requires the paired host Android branch/public root source seam'
      : false;

  test('Android video placement probes in order without unused native roots', () async {
    final f = await _fixture();

    await f.configure();
    await f.planThirty(f.publicMedia);
    expect(f.calls, _stock ? (_count, _count) : (0, 0));
    final publicCalls = f.calls;

    // A file in place of the public directory deterministically refuses the
    // genuine mkdir/write probe, without requiring chmod or OS permissions.
    await f.configure(blockPublic: true);
    await f.planThirty(f.externalMedia);
    expect(f.calls, _stock ? (_count, _count) : (_count, 0));
    expect(await File(f.public).readAsString(), 'public blocked');
    final externalCalls = f.calls;

    await f.configure(blockPublic: true, blockExternal: true);
    await f.planThirty(f.documentsMedia);
    expect(f.calls, (_count, _count));
    expect(await File(f.public).readAsString(), 'public blocked');
    expect(await File(f.paths.external).readAsString(), 'external blocked');
    final documentsCalls = f.calls;

    // Native unavailability is neither permission nor evidence of writability.
    // A missing/throwing external path still tries the private Documents root.
    await f.configure(blockPublic: true, missingExternal: true);
    expect(await f.plan('ep.mp4'), p.join(f.documentsMedia, _item.title, 'ep.mp4'));
    expect(f.calls, (1, 1));
    await f.configure(blockPublic: true, throwExternal: true);
    expect(await f.plan('ep.mp4'), p.join(f.documentsMedia, _item.title, 'ep.mp4'));
    expect(f.calls, (1, 1));

    await f.configure(blockPublic: true, throwExternal: true, throwDocuments: true);
    await expectLater(
      f.plan('ep.mp4'),
      throwsA(isA<FileSystemException>().having(
        (e) => e.message,
        'message',
        'No writable download directory is available',
      )),
    );
    expect(f.calls, (1, 1));

    // A usable first location did not previously depend on the availability
    // of either fallback, and it still doesn't.
    await f.configure(throwExternal: true, throwDocuments: true);
    expect(await f.plan('ep.mp4'), p.join(f.publicMedia, _item.title, 'ep.mp4'));
    expect(f.calls, _stock ? (1, 1) : (0, 0));

    // CI validates these actual platform boundary counts, not elapsed time.
    // ignore: avoid_print
    print('C25_ROOTS public=$publicCalls external=$externalCalls documents=$documentsCalls');
  }, skip: skip, timeout: const Timeout(Duration(seconds: 30)));

  test('Android selected root preserves provider scope, collisions and safe paths', () async {
    final f = await _fixture();
    await f.configure(blockPublic: true);
    const provider = 'fixture-provider';
    final scope = downloadProviderScopeV2(provider)!;
    final initial = await f.plan('episode.mp4', providerId: provider);
    final directory = p.join(f.externalMedia, '.providers', scope, _item.title);
    expect(initial, p.join(directory, 'episode.mp4'));
    await File(initial).writeAsString('keep downloaded bytes');
    final occupied = p.join(directory, 'episode (1).mp4');
    final next = await f.plan(
      'episode.mp4',
      providerId: provider,
      occupiedPaths: [occupied],
    );
    expect(next, p.join(directory, 'episode (2).mp4'));
    expect(await File(initial).readAsString(), 'keep downloaded bytes');
    expect(await File(next).exists(), isFalse);
    expect(
      (await Directory(directory).list().map((e) => p.basename(e.path)).toList()),
      ['episode.mp4'],
    );
    expect(f.calls, _stock ? (2, 2) : (2, 0));

    final before = f.calls;
    await expectLater(f.plan('../escape.mp4'), throwsArgumentError);
    expect(f.calls, before);
    final safe = await f.plan(
      'episode.mp4',
      item: _item.copyWith(title: '..'),
    );
    expect(p.isWithin(f.externalMedia, safe), isTrue);
    expect(await File(f.public).readAsString(), 'public blocked');
  }, skip: skip, timeout: const Timeout(Duration(seconds: 15)));

  test('legacy manga checkpoint search still resolves every Android root', () async {
    final f = await _fixture();
    await f.configure();

    final manga = MultimediaItem(title: 'Example', url: '/manga', posterUrl: '');
    const chapter = MangaChapter(
      id: 'c1',
      mangaId: 'm1',
      url: '/chapter',
      name: 'Chapter 1',
      number: 1,
    );
    final legacy = Directory(p.join(f.paths.external, 'manga', 'Example', 'الفصل 1'));
    await const MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: 'm1',
      chapterId: 'c1',
      pageCount: 1,
      completedIndexes: {},
      isComplete: false,
    ).writeTo(legacy);

    expect(await mangaChapterDestinationDirectoryV2(manga, chapter), legacy.path);
    expect(f.calls, (1, 1));
    expect(await MangaChapterManifestV2.readFrom(legacy), isNotNull);
  }, skip: skip, timeout: const Timeout(Duration(seconds: 15)));
}
