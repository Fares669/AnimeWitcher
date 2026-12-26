import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late ParallelDownloadTask parent;
  late PersistentParallelDownload coordinator;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('parallel-discovery-');
    parent = ParallelDownloadTask(
      taskId: 'manifest-discovery-parent',
      url: 'https://example.test/episode.mp4',
      filename: 'episode.mp4',
      directory: root.path,
      baseDirectory: BaseDirectory.root,
      chunks: 2,
      allowPause: true,
      metaData: 'https://animewitcher.test/episode/7',
    );
    coordinator = PersistentParallelDownload(
      startPart: (_, _, _) async => true,
      pausePart: (_) async {},
      cancelParts: (_) async {},
      saveRecord: (_) async {},
      recordForId: (_) async => null,
      onUpdate: (_) {},
      onPartProgress: (_, _, _) {},
      livePartIds: () async => <String>{},
      diskProgressPollInterval: const Duration(seconds: 30),
    );
    expect(await coordinator.start(parent, 20), isTrue);
  });

  tearDown(() async {
    await coordinator.dispose();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<File> manifestFile() async =>
      File('${await parent.filePath()}.parts/manifest.json');

  test('discovers a v7 unpacked manifest as recoverable parent evidence', () async {
    final evidence = await discoverParallelManifestRecoveryEvidence(<Directory>[
      root,
    ]);

    expect(evidence, hasLength(1));
    final found = evidence.single;
    expect(found.schemaVersion, 7);
    expect(found.parentTaskId, parent.taskId);
    expect(found.parentTask, isNotNull);
    expect(found.parentTask!.taskId, parent.taskId);
    expect(found.parentTask!.metaData, parent.metaData);
    expect(found.expectedBytes, 20);
    expect(found.childTasks, hasLength(2));
  });

  test('point recovery validates the matched checkpoint and skips unrelated children', () async {
    await coordinator.dispose();
    final selected = parent.taskId;
    // Keep the coordinator fixture as the selected record, with earlier
    // checkpoints in other episode directories and a torn temporary record.
    for (var index = 0; index < 120; index++) {
      final taskId = 'episode-$index';
      final other = ParallelDownloadTask(
        taskId: taskId,
        url: 'http://127.0.0.1/episode/$index',
        filename: 'episode-$index.mp4',
        directory: root.path,
        baseDirectory: BaseDirectory.root,
        chunks: 2,
      );
      final parts = Directory('${await other.filePath()}.parts');
      await parts.create();
      final child = DownloadTask(
        taskId: '$taskId.part.1',
        url: 'http://127.0.0.1/episode/$index',
        filename: 'child',
        directory: parts.path,
        baseDirectory: BaseDirectory.root,
      );
      await File('${parts.path}/manifest.json').writeAsString(jsonEncode({
        'schemaVersion': 6,
        'generation': 1,
        'parentTaskId': taskId,
        'parentTask': other.toJson(),
        'totalBytes': 20,
        'parts': [
          {'from': 0, 'to': 19, 'task': child.toJson(), 'durableBytes': 4},
        ],
      }));
    }
    await File('${(await manifestFile()).path}.tmp').writeAsString('{torn');
    var resolverCalls = 0;
    var before = 0;
    var after = 0;
    List<ParallelManifestRecoveryEvidence>? original;
    const measure = bool.fromEnvironment('AW_LANE_BENCH');
    for (var iteration = 0; iteration < (measure ? 4 : 1); iteration++) {
      for (final exact in iteration.isEven ? [false, true] : [true, false]) {
        resolverCalls = 0;
        final timer = Stopwatch()..start();
        final evidence = await discoverParallelManifestRecoveryEvidence(
          [root],
          exactParentTaskId: exact ? selected : null,
          manifestFileResolver: (_) async {
            resolverCalls++;
            return File('${root.path}/not-the-canonical-manifest.json');
          },
        );
        timer.stop();
        if (exact) {
          expect(resolverCalls, 1);
          expect(evidence.map((entry) => entry.parentTaskId), [selected]);
          expect(evidence.single.childTasks, hasLength(2));
          if (original != null) {
            final match = original!.singleWhere((entry) => entry.parentTaskId == selected);
            expect(evidence.single.manifestFile.path, match.manifestFile.path);
            expect(evidence.single.durableBytes, match.durableBytes);
            expect(evidence.single.generation, match.generation);
            expect(evidence.single.childTasks.map((task) => task.taskId),
                match.childTasks.map((task) => task.taskId));
          }
          if (iteration > 0) after += timer.elapsedMicroseconds;
        } else {
          expect(resolverCalls, 121);
          expect(evidence, hasLength(121));
          original = evidence;
          if (iteration > 0) before += timer.elapsedMicroseconds;
        }
      }
    }
    if (measure) {
      // ignore: avoid_print
      print('0397 real checkpoint discovery wall us / 3 paired 121-manifest scans: $before -> $after; descriptor resolver visits 121 -> 1 each');
    }
    expect(await discoverParallelManifestRecoveryEvidence(
      [root], exactParentTaskId: 'absent',
    ), isEmpty);
  });

  test('wide point recovery retains later temporary evidence and skips bad neighbors', () async {
    await coordinator.dispose();
    final selected = await manifestFile();
    final base = jsonDecode(await selected.readAsString()) as Map<String, dynamic>;
    final newer = <String, dynamic>{...base, 'checkpointSequence': 17, 'generation': 5};
    await File('${selected.path}.tmp').writeAsString(jsonEncode(newer));
    for (var i = 0; i < 10; i++) {
      final dir = Directory('${root.path}/unrelated-$i')..createSync();
      File('${dir.path}/manifest.json').writeAsStringSync(
        i.isEven ? '{incomplete' : jsonEncode({'parentTaskId': 'other'}),
      );
    }
    final found = (await discoverParallelManifestRecoveryEvidence(
      [root], exactParentTaskId: parent.taskId,
    )).single;
    expect(found.manifestFile.path, selected.path);
    expect(found.generation, 5);
    expect(found.checkpointSequence, 17);
    expect(found.childTasks, hasLength(2));
    if (!Platform.isWindows) {
      final temp = File('${selected.path}.tmp');
      await temp.delete();
      final foreign = File('${root.path}/unrelated.json');
      await foreign.writeAsString(jsonEncode({...newer, 'checkpointSequence': 99}));
      await Link(temp.path).create(foreign.path);
      for (final exact in <String?>[parent.taskId, null]) {
        final safe = (await discoverParallelManifestRecoveryEvidence(
          [root], exactParentTaskId: exact,
        )).single;
        expect(safe.checkpointSequence, base['checkpointSequence']);
      }
    }
    expect(await discoverParallelManifestRecoveryEvidence(
      [root], exactParentTaskId: 'missing',
    ), isEmpty);
  });

  test('exact and full discovery choose the same owned private or legacy checkpoint', () async {
    await coordinator.dispose();
    final legacy = await manifestFile();
    final base = jsonDecode(await legacy.readAsString()) as Map<String, dynamic>;
    final private = File('${root.path}/private/owner/manifest.json');
    await private.parent.create(recursive: true);
    Future<void> put(File file, int sequence) => file.writeAsString(
      jsonEncode({...base, 'checkpointSequence': sequence}),
      flush: true,
    );
    for (var index = 0; index < 8; index++) {
      final dir = Directory('${root.path}/other-$index')..createSync();
      File('${dir.path}/manifest.json').writeAsStringSync('{torn');
    }
    await put(private, 30);
    Future<void> check(File winner, int sequence) async {
      for (final exact in <String?>[parent.taskId, null]) {
        final found = (await discoverParallelManifestRecoveryEvidence(
          [root], exactParentTaskId: exact,
          manifestFileResolver: (_) async => private,
        )).single;
        expect(found.manifestFile.path, winner.path);
        expect(found.checkpointSequence, sequence);
        expect(found.childTasks, hasLength(2));
      }
    }
    await check(private, 30);
    await put(File('${legacy.path}.tmp'), 31);
    await check(legacy, 31);
    // A newer corrupt private temp is never allowed to displace the valid
    // legacy candidate for the identical logical parent.
    await File('${private.path}.tmp').writeAsString(jsonEncode({
      ...base,
      'checkpointSequence': 99,
      'totalBytes': 1,
    }));
    await check(legacy, 31);
  });

  test('recovery evidence exposes persisted generation provenance', () async {
    // Freeze the coordinator before editing the durable checkpoint so no
    // in-flight persist can replace this synthetic generation fixture.
    await coordinator.dispose();

    final manifest = await manifestFile();
    final snapshot =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    snapshot['generation'] = 7;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);

    final evidence = await discoverParallelManifestRecoveryEvidence(<Directory>[
      root,
    ]);

    expect(evidence, hasLength(1));
    expect(evidence.single.generation, 7);
  });

  test('packed recovery credits only reverified completed extents', () async {
    await coordinator.dispose();
    final manifest = await manifestFile();
    final snapshot =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    const storeId = 'cafe0000cafe0000cafe0000cafe0000';
    snapshot['schemaVersion'] = 8;
    snapshot['settledStoreId'] = storeId;
    final parts = snapshot['parts'] as List<dynamic>;
    final packed = parts.last as Map<String, dynamic>;
    final offset = packed['from'] as int;
    final length = (packed['to'] as int) - offset + 1;
    final original = List<int>.generate(length, (index) => index + 10);
    packed['complete'] = true;
    packed['durableBytes'] = length;
    packed['settledDigest'] = sha256.convert(original).toString();
    // Presence of a range at its actual offset matters; holes must not count.
    final store = File('${manifest.parent.path}/.settled-$storeId.stage');
    final bytes = [...List<int>.filled(offset, 0), ...original];
    await store.writeAsBytes(bytes, flush: true);
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);

    Future<ParallelManifestRecoveryEvidence> discover() async =>
        (await discoverParallelManifestRecoveryEvidence([root])).single;
    final verified = await discover();
    expect(verified.schemaVersion, 8);
    expect(verified.durableBytes, length);

    snapshot['schemaVersion'] = 9;
    snapshot['nativeAssemblyId'] = storeId;
    snapshot['nativeIncrementalAssembly'] = true;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    final nativeOwned = await discover();
    expect(nativeOwned.schemaVersion, 9);
    // Legacy v9 native ownership stays readable. Wide owners and their
    // explicit sealed handoff must not be confused with a bare newer number.
    snapshot['schemaVersion'] = 10;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect(await discoverParallelManifestRecoveryEvidence([root]), isEmpty);
    snapshot['nativeLargeSnapshotAssembly'] = true;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect((await discover()).schemaVersion, 10, reason: 'legacy wide geometry remains readable');
    snapshot['schemaVersion'] = 9;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect(await discoverParallelManifestRecoveryEvidence([root]), isEmpty,
        reason: 'older manifest must not masquerade as a wide owner');
    snapshot['schemaVersion'] = kParallelManifestSchemaVersion;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect((await discover()).schemaVersion, 11);
    snapshot['requireWideOriginProof'] = true;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect(await discoverParallelManifestRecoveryEvidence([root]), isEmpty);
    snapshot.remove('requireWideOriginProof');
    snapshot.remove('nativeLargeSnapshotAssembly');
    snapshot['schemaVersion'] = 9;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect(nativeOwned.durableBytes, length);

    bytes[offset] ^= 0xff;
    await store.writeAsBytes(bytes, flush: true);
    final damaged = await discover();
    expect(damaged.durableBytes, 0);
    expect(damaged.parentTaskId, parent.taskId);
    expect(damaged.childTasks, hasLength(2));

    await store.delete();
    expect((await discover()).durableBytes, 0);

    if (!Platform.isWindows) {
      final foreign = File('${root.path}/unowned');
      bytes[offset] ^= 0xff;
      await foreign.writeAsBytes(bytes, flush: true);
      await Link(store.path).create(foreign.path);
      expect((await discover()).durableBytes, 0);
    }

    snapshot['settledStoreId'] = '../../foreign';
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect(await discoverParallelManifestRecoveryEvidence([root]), isEmpty);
    // Old v8 has no native owner header: the job is discoverable, but no
    // packed bytes can be credited from an untrusted store identifier.
    snapshot['schemaVersion'] = 8;
    snapshot.remove('nativeAssemblyId');
    snapshot.remove('nativeIncrementalAssembly');
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);
    expect((await discover()).durableBytes, 0);
  });

  test('rejects a manifest whose child path escapes its owned parts directory', () async {
    await coordinator.dispose();

    final manifest = await manifestFile();
    final snapshot =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    final parts = snapshot['parts'] as List<dynamic>;
    final firstPart = Map<String, dynamic>.from(parts.first as Map);
    final firstTask = Map<String, dynamic>.from(firstPart['task'] as Map);
    // Keep the expected child taskId but point its file at a sibling directory.
    // A taskId prefix is identity evidence, not filesystem ownership proof.
    firstTask['directory'] = root.path;
    firstPart['task'] = firstTask;
    parts[0] = firstPart;
    snapshot['parts'] = parts;
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);

    final evidence = await discoverParallelManifestRecoveryEvidence(<Directory>[
      root,
    ]);

    expect(evidence, isEmpty);
  });

  test('legacy manifest remains explicit unresolved evidence, not guessed parent', () async {
    // Freeze the coordinator before rewriting its durable checkpoint. Otherwise
    // an in-flight progress persist may legitimately replace this synthetic v5
    // fixture with a fresh v6 checkpoint while discovery is running.
    await coordinator.dispose();

    final manifest = await manifestFile();
    final temp = File('${manifest.path}.tmp');
    if (await temp.exists()) await temp.delete();
    final snapshot =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    snapshot['schemaVersion'] = 5;
    snapshot.remove('parentTask');
    await manifest.writeAsString(jsonEncode(snapshot), flush: true);

    final evidence = await discoverParallelManifestRecoveryEvidence(<Directory>[
      root,
    ]);

    expect(evidence, hasLength(1));
    final found = evidence.single;
    expect(found.schemaVersion, 5);
    expect(found.parentTaskId, parent.taskId);
    expect(found.parentTask, isNull);
    expect(found.childTasks, hasLength(2));
    expect(
      found.childTasks.every(
        (task) => task.taskId.startsWith('${parent.taskId}.part.'),
      ),
      isTrue,
    );
  });
}
