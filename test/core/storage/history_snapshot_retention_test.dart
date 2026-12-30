import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

final class _Account extends Fake implements AnimeWitcherAccountService {}

Map<String, dynamic> _row(String url, int i) => {
  'url': url,
  'title': 'Fixture $i',
  'contentType': 'anime',
  'posterUrl': 'https://fixture.invalid/poster/$i',
  'position': i,
  'duration': 2000,
  'timestamp': i,
  'lastStreamUrl': 'https://fixture.invalid/media/$i',
  'animeWitcherSyncedUid': 'fixture-owner',
};

// Model Hive's visible optimistic put followed by either commit or rollback.
final class _GatedBox extends Fake implements Box<dynamic> {
  _GatedBox(this.rows);
  final Map<dynamic, dynamic> rows;
  dynamic _heldKey;
  Completer<void>? _release;
  Completer<void>? _entered;

  ({Completer<void> release, Future<void> entered}) holdPut(dynamic key) {
    _heldKey = key;
    _release = Completer<void>();
    _entered = Completer<void>();
    return (release: _release!, entered: _entered!.future);
  }

  @override
  int get length => rows.length;
  @override
  Iterable<dynamic> get keys => rows.keys;
  @override
  Iterable<dynamic> get values => rows.values;
  @override
  dynamic keyAt(int index) => rows.keys.elementAt(index);
  @override
  dynamic getAt(int index) => rows.values.elementAt(index);
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      rows.containsKey(key) ? rows[key] : defaultValue;

  @override
  Future<void> put(dynamic key, dynamic value) async {
    final existed = rows.containsKey(key);
    final previous = rows[key];
    rows[key] = value;
    final release = key == _heldKey ? _release : null;
    if (release == null) return;
    _release = null;
    _entered!.complete();
    try {
      await release.future;
    } catch (_) {
      if (existed) {
        rows[key] = previous;
      } else {
        rows.remove(key);
      }
      rethrow;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('clear releases all storage-owned detached raw snapshot rows immediately', () async {
    const count = 1500;
    final dir = await Directory.systemTemp.createTemp('aw-history-retention-');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.init(dir.path);
    final history = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
    final resume = await Hive.openBox<dynamic>(StorageService.kContinueWatchingBox);
    final rows = <dynamic, dynamic>{
      for (var i = 0; i < count; i++)
        'https://fixture.invalid/media/$i': _row('https://fixture.invalid/media/$i', i),
    };
    await history.putAll(rows);
    await resume.putAll(rows);
    final storage = StorageService()..debugBindHistoryBoxes(history: history, continueWatching: resume);
    final repository = HistoryRepository(storage, _Account());
    final oldHistory = storage.getWatchHistory();
    final oldResume = storage.getContinueWatching();
    final oldHistoryModels = repository.getWatchHistory();
    final oldResumeModels = repository.getContinueWatching();
    expect(oldHistory, hasLength(count));
    expect(oldResume, hasLength(count));
    expect(oldHistory.first, isNot(same(history.get(oldHistory.first['url']))));
    expect(oldResume.first, isNot(same(resume.get(oldResume.first['url']))));
    expect(storage.getWatchHistory(), same(oldHistory));
    expect(storage.getContinueWatching(), same(oldResume));
    expect(repository.getWatchHistory(), same(oldHistoryModels));
    expect(repository.getContinueWatching(), same(oldResumeModels));
    expect(storage.debugOwnedHistorySnapshotRows, (history: count, continueWatching: count));

    // No getter is called between the actual clear and ownership assertions.
    await storage.clearAllHistory();
    expect(history.isEmpty, isTrue);
    expect(storage.debugOwnedHistorySnapshotRows, (history: 0, continueWatching: count));
    await storage.clearAllContinueWatching();
    expect(resume.isEmpty, isTrue);
    expect(storage.debugOwnedHistorySnapshotRows, (history: 0, continueWatching: 0));
    // ignore: avoid_print
    print('HISTORY_SNAPSHOT_OWNERSHIP old=3000 cleared=0');

    expect(oldHistory, hasLength(count));
    expect(oldResume, hasLength(count));
    expect(oldHistory.first['position'], count - 1);
    expect(oldResume.first['position'], count - 1);
    expect(oldHistory.first['animeWitcherSyncedUid'], 'fixture-owner');
    expect(oldHistoryModels, hasLength(count));
    expect(oldResumeModels, hasLength(count));
    expect(oldHistoryModels.first.position, count - 1);
    expect(oldResumeModels.first.position, count - 1);
    expect(repository.getWatchHistory(), isEmpty);
    expect(repository.getContinueWatching(), isEmpty);
    expect(storage.getWatchHistory(), isEmpty);
    expect(storage.getContinueWatching(), isEmpty);
  });

  test('snapshot ownership drops only at the existing write/rollback boundaries', () async {
    const url = 'https://fixture.invalid/media';
    final history = _GatedBox({url: _row(url, 12)});
    final resume = _GatedBox({url: _row(url, 12)});
    final storage = StorageService()..debugBindHistoryBoxes(history: history, continueWatching: resume);
    final item = MultimediaItem(title: 'Fixture', url: url, posterUrl: '', contentType: MultimediaContentType.anime);
    final oldHistory = storage.getWatchHistory();
    final oldResume = storage.getContinueWatching();
    expect(storage.debugOwnedHistorySnapshotRows, (history: 1, continueWatching: 1));

    final resumeGate = resume.holdPut(url);
    final rejectedResume = storage.saveContinueWatchingProgress(item, 70, 100);
    await resumeGate.entered;
    expect(storage.getContinueWatching(), same(oldResume));
    expect(storage.debugOwnedHistorySnapshotRows, (history: 1, continueWatching: 1));
    final resumeFailure = expectLater(rejectedResume, throwsStateError);
    resumeGate.release.completeError(StateError('resume put rolled back'));
    await resumeFailure;
    expect(storage.debugOwnedHistorySnapshotRows, (history: 1, continueWatching: 0));
    final restoredResume = storage.getContinueWatching();
    expect(restoredResume, isNot(same(oldResume)));
    expect(restoredResume.single['position'], 12);

    final historyGate = history.holdPut(url);
    final rejectedHistory = storage.saveProgress(item, 80, 100, timestamp: 80);
    await historyGate.entered;
    expect(storage.getWatchHistory(), same(oldHistory));
    final historyFailure = expectLater(rejectedHistory, throwsStateError);
    historyGate.release.completeError(StateError('history put rolled back'));
    await historyFailure;
    expect(storage.debugOwnedHistorySnapshotRows, (history: 1, continueWatching: 1));
    expect(storage.getWatchHistory(), same(oldHistory));
    await storage.saveProgress(item, 40, 100, timestamp: 40);
    expect(storage.debugOwnedHistorySnapshotRows, (history: 0, continueWatching: 1));
    expect(oldHistory.single['position'], 12);
    expect(storage.getWatchHistory().single['position'], 40);

    const episode = 'fixture-episode';
    final episodeGate = resume.holdPut('EP_$episode');
    final partial = storage.saveContinueWatchingProgress(item, 77, 100, lastEpisodeUrl: episode);
    await episodeGate.entered;
    expect((resume.rows[url] as Map)['position'], 77);
    expect(storage.getContinueWatching(), same(restoredResume));
    final partialFailure = expectLater(partial, throwsStateError);
    episodeGate.release.completeError(StateError('episode put rolled back'));
    await partialFailure;
    expect(storage.debugOwnedHistorySnapshotRows, (history: 1, continueWatching: 0));
    expect(resume.rows.containsKey('EP_$episode'), isFalse);
    expect(restoredResume.single['position'], 12);
    expect(storage.getContinueWatching().single['position'], 77);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
