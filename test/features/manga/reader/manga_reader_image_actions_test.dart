import 'dart:convert' show base64Decode;
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_image_actions.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/manga_image_fixtures.dart';

class _ActionDocuments extends PathProviderPlatform {
  _ActionDocuments(this.root);
  final String root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

Directory _root({bool useForExport = true}) {
  final folder = Directory.systemTemp.createTempSync(
    'aw-reader-action-export-',
  );
  addTearDown(() => folder.deleteSync(recursive: true));
  if (useForExport) {
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _ActionDocuments(folder.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
  }
  return folder;
}

const _title = 'Fixture';
const _chapter = 'One';
String _outputName(String extension) => mangaReaderImageFileName(
  mangaTitle: _title,
  chapterName: _chapter,
  pageIndex: 0,
  extension: extension,
);
Directory _exports(Directory root) =>
    Directory('${root.path}/Pictures/AnimeWitcher')
      ..createSync(recursive: true);
MangaPage _page(File file) =>
    MangaPage(index: 0, imageUrl: file.uri.toString());
Uint8List _largeGif() => Uint8List(270000)
  ..setRange(0, tinyMangaGif89a.length, tinyMangaGif89a)
  ..[269999] = 62;

void main() {
  test(
    'reader C836: non-Latin page exports preserve both books and an existing legacy file',
    () async {
      final root = _root();
      final directory = _exports(root);
      final orange = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4YCMHAANqAUswUlckAAAAAElFTkSuQmCC',
      );
      final blue = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQs/kAAAHGAUs3pgVbAAAAAElFTkSuQmCC',
      );
      final existing = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOYphsPAAJ/ASNGHx78AAAAAElFTkSuQmCC',
      );
      final first = File('${root.path}/orange.png')..writeAsBytesSync(orange);
      final second = File('${root.path}/blue.png')..writeAsBytesSync(blue);
      final legacy = File('${directory.path}/______ _____ 1 - 0.png')
        ..writeAsBytesSync(existing);
      final dio = Dio();
      addTearDown(dio.close);
      final actions = MangaReaderImageActions(dio);
      Future<File> export(File from, String title) => actions.savePage(
        page: _page(from),
        mangaTitle: title,
        chapterName: 'الفصل 1',
      );

      final savedFirst = await export(first, 'ناروتو');
      final savedSecond = await export(second, 'بوروتو');
      expect(savedFirst.path, isNot(savedSecond.path));
      expect(savedFirst.path, endsWith('.png'));
      expect(savedSecond.path, endsWith('.png'));
      expect(await savedFirst.readAsBytes(), orange);
      expect(await savedSecond.readAsBytes(), blue);

      final repeat = await export(first, 'ناروتو');
      expect(repeat.path, savedFirst.path);
      expect(await repeat.readAsBytes(), orange);
      expect(await legacy.readAsBytes(), existing);
      expect(await first.readAsBytes(), orange);
      expect(await second.readAsBytes(), blue);
      expect(
        directory.listSync().map((entry) => entry.path),
        unorderedEquals([legacy.path, savedFirst.path, savedSecond.path]),
      );
    },
  );

  test('reader C820: exporting supported AVIF uses its own extension and byte-for-byte data, not a JPEG label', () async {
    final root = _root();
    final fixture = File('${root.path}/source.bin')
      ..writeAsBytesSync(tinyMangaAvif);
    final output = await MangaReaderImageActions(
      Dio(),
    ).savePage(page: _page(fixture), mangaTitle: _title, chapterName: _chapter);
    expect(output.path, endsWith('.avif'));
    expect(await output.readAsBytes(), tinyMangaAvif);
    expect(mangaReaderImageMimeType('.avif'), 'image/avif');
  });

  test('reader C821: exported chapter filenames stay one line even when metadata contains control whitespace', () {
    final name = mangaReaderImageFileName(
      mangaTitle: 'Title\nSubtitle',
      chapterName: 'Chapter\r\nSeven\tExtra',
      pageIndex: 5,
      extension: '.png',
    );
    expect(name, 'Title Subtitle Chapter Seven Extra - 5.png');
    expect(name.split(RegExp(r'[\r\n\t]')), hasLength(1));
  });

  test('reader C822: offline GIF export stays an animated-format file with its original bytes', () async {
    final root = _root();
    final fixture = File('${root.path}/source.dat')
      ..writeAsBytesSync(tinyMangaGif89a);
    final target = await MangaReaderImageActions(
      Dio(),
    ).savePage(page: _page(fixture), mangaTitle: _title, chapterName: _chapter);
    expect(target.path, endsWith('.gif'));
    expect(await target.readAsBytes(), tinyMangaGif89a);
    expect(await fixture.readAsBytes(), tinyMangaGif89a);
  });

  testWidgets(
    'reader C823: Linux Share gives the clipboard only the actual newly saved image path',
    (t) async {
      final root = _root();
      final fixture = File('${root.path}/source.gif')
        ..writeAsBytesSync(tinyMangaGif89a);
      final clipboard = <Object?>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData')
          clipboard.add((call.arguments as Map)['text']);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.runAsync(
        () => MangaReaderImageActions(Dio()).sharePage(
          page: _page(fixture),
          mangaTitle: _title,
          chapterName: _chapter,
        ),
      );
      final result = File('${_exports(root).path}/${_outputName('.gif')}');
      expect(clipboard, [result.path]);
      expect(result.readAsBytesSync(), tinyMangaGif89a);
      expect(result.path, isNot(fixture.path));
    },
    skip: !Platform.isLinux,
  );

  test('reader C824: re-saving a large page to the exact same path does not truncate its original bytes', () async {
    final root = _root();
    final bytes = _largeGif();
    final file = File('${_exports(root).path}/${_outputName('.gif')}')
      ..writeAsBytesSync(bytes);
    final target = await MangaReaderImageActions(Dio())
        .savePage(page: _page(file), mangaTitle: _title, chapterName: _chapter);
    expect(target.path, file.path);
    expect(await file.length(), bytes.length);
    expect(await file.readAsBytes(), bytes);
  });

  test('reader C825: a blocked large export cleans private staging without deleting the obstructing folder', () async {
    final root = _root();
    final file = File('${root.path}/source.gif')..writeAsBytesSync(_largeGif());
    final exports = _exports(root);
    final obstruction = Directory('${exports.path}/${_outputName('.gif')}')
      ..createSync();
    final sentinel = File('${obstruction.path}/keep.txt')
      ..writeAsStringSync('independent');
    await expectLater(
      MangaReaderImageActions(
        Dio(),
      ).savePage(page: _page(file), mangaTitle: _title, chapterName: _chapter),
      throwsA(isA<FileSystemException>()),
    );
    expect(await sentinel.readAsString(), 'independent');
    expect(exports.listSync().map((entry) => entry.path), [obstruction.path]);
  });

  test('reader C826: the image action transport forwards the exact source headers and binary payload', () async {
    final dio = Dio();
    addTearDown(dio.close);
    var requests = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests++;
          expect(
            options.headers['Referer'],
            'https://fixture.invalid/chapters/7',
          );
          expect(options.headers['X-Fixture'], 'variant-two');
          expect(options.responseType, ResponseType.bytes);
          handler.resolve(
            Response<List<int>>(requestOptions: options, data: tinyMangaGif89a),
          );
        },
      ),
    );
    final page = MangaPage(
      index: 0,
      imageUrl: 'https://fixture.invalid/page.bin',
      headers: const {
        'Referer': 'https://fixture.invalid/chapters/7',
        'X-Fixture': 'variant-two',
      },
    );
    expect(await MangaReaderImageActions(dio).bytesFor(page), tinyMangaGif89a);
    expect(requests, 1);
  });

  test('reader C827: zero-byte transport data cannot masquerade as an exportable image', () async {
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<List<int>>(requestOptions: options, data: const []),
        ),
      ),
    );
    const page = MangaPage(
      index: 0,
      imageUrl: 'https://fixture.invalid/empty.bin',
    );
    await expectLater(
      MangaReaderImageActions(dio).bytesFor(page),
      throwsStateError,
    );
  });

  test('reader C828: the chosen export directory owns the file even when a requested name includes ordinary album folders', () async {
    final folder = _root(useForExport: false);
    final result = await saveMangaReaderPageImage(
      bytes: tinyMangaGif89a,
      fileName: 'album/preview.gif',
      directory: folder,
    );
    expect(result.path, '${folder.path}/preview.gif');
    expect(folder.listSync().map((item) => item.path), [result.path]);
    expect(await result.readAsBytes(), tinyMangaGif89a);
  });

  test('reader image actions load downloaded page bytes', () async {
    final temp = await Directory.systemTemp.createTemp('aw_reader_action_');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/page.webp');
    await file.writeAsBytes(<int>[1, 2, 3, 4]);

    final bytes = await loadMangaReaderPageBytes(
      MangaPage(index: 0, imageUrl: file.uri.toString()),
      Dio(),
    );

    expect(bytes, Uint8List.fromList(<int>[1, 2, 3, 4]));
  });

  test('reader image filename matches Mangayomi sanitization', () {
    expect(
      mangaReaderImageFileName(
        mangaTitle: 'Manga: Test?',
        chapterName: 'Chapter / 4',
        pageIndex: 7,
        extension: '.webp',
      ),
      'Manga_ Test_ Chapter _ 4 - 7.webp',
    );
  });

  test('reader image extension detects common formats', () {
    expect(
      mangaReaderImageExtension(
        Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]),
      ),
      '.png',
    );
    expect(
      mangaReaderImageExtension(
        Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xDB]),
      ),
      '.jpg',
    );
    expect(
      mangaReaderImageExtension(
        Uint8List.fromList(<int>[
          0x52,
          0x49,
          0x46,
          0x46,
          0,
          0,
          0,
          0,
          0x57,
          0x45,
          0x42,
          0x50,
        ]),
      ),
      '.webp',
    );
  });
}
