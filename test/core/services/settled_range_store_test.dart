import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/settled_range_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late File store;
  late File first;
  late File later;
  late Uint8List firstBytes;
  late Uint8List laterBytes;
  const laterOffset = 241 * 1024 * 1024;
  var total = 0;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('aw-settled-store-');
    store = File('${directory.path}/assembly');
    firstBytes = Uint8List.fromList(List.generate(270000, (i) => i % 251));
    laterBytes = Uint8List.fromList(List.generate(290000, (i) => i % 149));
    first = File('${directory.path}/0.part')..writeAsBytesSync(firstBytes);
    later = File('${directory.path}/23.part')..writeAsBytesSync(laterBytes);
    total = laterOffset + laterBytes.length;
    await createOwnedRangeStore(store);
  });

  tearDown(() => directory.deleteSync(recursive: true));

  Future<String> pack(File source, int offset, int length) => packSettledRange(
    store: store,
    source: source,
    offset: offset,
    length: length,
    totalBytes: total,
  );

  test(
    'out-of-order bounded writes preserve earlier high ranges on reopen',
    () async {
      final laterDigest = await pack(later, laterOffset, laterBytes.length);
      final firstDigest = await pack(first, 0, firstBytes.length);
      expect(laterDigest, sha256.convert(laterBytes).toString());
      expect(firstDigest, sha256.convert(firstBytes).toString());
      expect(store.lengthSync(), total);
      expect(
        await verifySettledRanges(
          store: File(store.path),
          ranges: [
            (
              offset: laterOffset,
              length: laterBytes.length,
              digest: laterDigest,
            ),
            (offset: 0, length: firstBytes.length, digest: firstDigest),
            (
              offset: firstBytes.length,
              length: laterBytes.length,
              digest: laterDigest,
            ),
            (
              offset: 0x7fffffffffffffff,
              length: firstBytes.length,
              digest: firstDigest,
            ),
          ],
        ),
        [true, true, false, false],
      );
      expect(first.readAsBytesSync(), firstBytes);
      expect(later.readAsBytesSync(), laterBytes);
    },
  );

  test(
    'seals only a full contiguous and validated ledger in one read',
    () async {
      final size = firstBytes.length + laterBytes.length;
      final laterDigest = await packSettledRange(
        store: store,
        source: later,
        offset: firstBytes.length,
        length: laterBytes.length,
        totalBytes: size,
      );
      final firstDigest = await packSettledRange(
        store: store,
        source: first,
        offset: 0,
        length: firstBytes.length,
        totalBytes: size,
      );
      final layout = [
        (offset: 0, length: firstBytes.length, digest: firstDigest),
        (
          offset: firstBytes.length,
          length: laterBytes.length,
          digest: laterDigest,
        ),
      ];
      final result = await validatedSettledFileDigest(
        store: store,
        ranges: layout,
        totalBytes: size,
      );
      expect(
        result?.digest,
        sha256.convert([...firstBytes, ...laterBytes]).toString(),
      );
      expect(result?.size, size);
      expect(
        result?.modified,
        store.statSync().modified.microsecondsSinceEpoch,
      );
      expect(
        await validatedSettledFileDigest(
          store: store,
          ranges: layout.reversed.toList(),
          totalBytes: size,
        ),
        isNull,
      );
      expect(
        await validatedSettledFileDigest(
          store: store,
          ranges: [layout.first],
          totalBytes: size,
        ),
        isNull,
      );
      final fd = store.openSync(mode: FileMode.append);
      try {
        fd.setPositionSync(12);
        fd.writeByteSync(255);
        fd.flushSync();
      } finally {
        fd.closeSync();
      }
      expect(
        await validatedSettledFileDigest(
          store: store,
          ranges: layout,
          totalBytes: size,
        ),
        isNull,
      );
    },
  );

  test(
    'mixed sizes, skipped entries and reordered ranges preserve exact bytes',
    () async {
      final tiny = File('${directory.path}/1.part')
        ..writeAsBytesSync([9, 8, 7]);
      final tinyDigest = await pack(tiny, firstBytes.length, 3);
      final firstDigest = await pack(first, 0, firstBytes.length);
      final laterDigest = await pack(later, laterOffset, laterBytes.length);
      final initial = (
        offset: 0,
        length: firstBytes.length,
        digest: firstDigest,
      );
      final adjacent = (
        offset: firstBytes.length,
        length: 3,
        digest: tinyDigest,
      );
      final remote = (
        offset: laterOffset,
        length: laterBytes.length,
        digest: laterDigest,
      );
      final invalid = (offset: 2, length: 1, digest: 'bad');
      expect(
        await verifySettledRanges(
          store: store,
          ranges: [
            adjacent,
            invalid,
            initial,
            invalid,
            adjacent,
            remote,
            initial,
          ],
        ),
        [true, false, true, false, true, true, true],
      );
    },
  );

  test(
    'proves both independent duplicate copies including a partial final word',
    () async {
      final bytes = Uint8List.sublistView(laterBytes, 0, laterBytes.length - 1);
      later.writeAsBytesSync(bytes);
      final digest = await pack(later, laterOffset, bytes.length);
      Future<bool> verify({String? proof, File? source, File? packed}) =>
          verifySettledDuplicate(
            store: packed ?? store,
            source: source ?? later,
            offset: laterOffset,
            length: bytes.length,
            digest: proof ?? digest,
          );
      expect(await verify(), isTrue);
      expect(
        await verify(proof: sha256.convert(firstBytes).toString()),
        isFalse,
      );
      final changed = Uint8List.fromList(bytes)..last ^= 0x80;
      later.writeAsBytesSync(changed);
      expect(await verify(), isFalse);
      later.writeAsBytesSync(bytes);
      final stage = store.openSync(mode: FileMode.append);
      try {
        stage.setPositionSync(laterOffset + bytes.length - 1);
        stage.writeByteSync(changed.last);
        stage.flushSync();
      } finally {
        stage.closeSync();
      }
      expect(await verify(), isFalse);
      // Matching copies with an altered last byte are not journaled bytes.
      later.writeAsBytesSync(changed);
      expect(await verify(), isFalse);
      later.writeAsBytesSync(bytes);
      await pack(later, laterOffset, bytes.length);
      later.writeAsBytesSync(Uint8List.sublistView(bytes, 0, bytes.length - 1));
      expect(await verify(), isFalse);
      later.writeAsBytesSync(bytes);
      if (!Platform.isWindows) {
        final alias = Link('${directory.path}/numbered-link')
          ..createSync(later.path);
        expect(await verify(source: File(alias.path)), isFalse);
        final stageAlias = Link('${directory.path}/stage-link')
          ..createSync(store.path);
        expect(await verify(packed: File(stageAlias.path)), isFalse);
      }
      expect(await verify(), isTrue);
    },
  );

  test(
    'rejects same-length corruption without losing independent ranges',
    () async {
      final firstDigest = await pack(first, 0, firstBytes.length);
      final laterDigest = await pack(later, laterOffset, laterBytes.length);
      final fd = store.openSync(mode: FileMode.append);
      try {
        fd.setPositionSync(laterOffset + 5);
        fd.writeByteSync(255);
        fd.flushSync();
      } finally {
        fd.closeSync();
      }
      expect(store.lengthSync(), total);
      expect(
        await verifySettledRanges(
          store: store,
          ranges: [
            (offset: 0, length: firstBytes.length, digest: firstDigest),
            (
              offset: laterOffset,
              length: laterBytes.length,
              digest: laterDigest,
            ),
          ],
        ),
        [true, false],
      );
      final recovered = File('${directory.path}/recovered');
      await expectLater(
        materializeSettledRange(
          store: store,
          destination: recovered,
          offset: laterOffset,
          length: laterBytes.length,
          digest: laterDigest,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(recovered.existsSync(), isFalse);
    },
  );

  test(
    'materializes exactly the validated extent and never clobbers files',
    () async {
      final digest = await pack(later, laterOffset, laterBytes.length);
      final recovered = File('${directory.path}/recovered');
      Future<void> materialize() => materializeSettledRange(
        store: store,
        destination: recovered,
        offset: laterOffset,
        length: laterBytes.length,
        digest: digest,
      );
      await materialize();
      await expectLater(materialize(), throwsA(isA<FileSystemException>()));
      await expectLater(
        createOwnedRangeStore(store),
        throwsA(isA<FileSystemException>()),
      );
      expect(recovered.readAsBytesSync(), laterBytes);
      await expectLater(
        pack(first, 0, firstBytes.length + 1),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        pack(store, 0, total),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('rejects symbolic links to files and directories', () async {
    final fileLink = Link('${directory.path}/file-alias')
      ..createSync(first.path);
    final directoryAlias = Link('${directory.path}/directory-alias')
      ..createSync(directory.path);
    await expectLater(
      createOwnedRangeStore(File(fileLink.path)),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      pack(File(fileLink.path), 0, firstBytes.length),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      await verifySettledRange(
        store: File(fileLink.path),
        offset: 0,
        length: firstBytes.length,
        digest: sha256.convert(firstBytes).toString(),
      ),
      isFalse,
    );
    await expectLater(
      createOwnedRangeStore(File('${directoryAlias.path}/unsafe')),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      await syncSettledRangeDirectory(Directory(directoryAlias.path)),
      isFalse,
    );
  }, skip: Platform.isWindows);

  test(
    'directory durability fence accepts the local Linux test volume',
    () async {
      expect(await syncSettledRangeDirectory(directory), isTrue);
      expect(await syncSettledRangeDirectory(Directory(first.path)), isFalse);
      expect(
        await syncSettledRangeDirectory(Directory('${directory.path}/missing')),
        isFalse,
      );
    },
    skip: !Platform.isLinux,
  );
}
