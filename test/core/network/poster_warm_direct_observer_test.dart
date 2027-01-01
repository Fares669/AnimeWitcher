import 'dart:async';

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/poster_warm_queue.dart';
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const url = 'https://fixture.invalid/raw.png';
  const other = 'https://fixture.invalid/other.png';
  for (final (label, key, headers, fresh, skipped)
      in <(String, String?, Map<String, String>?, bool, bool)>[
        ('default key', null, null, true, true),
        ('exact key', url, {}, true, true),
        ('custom key', 'variant', null, true, false),
        ('custom headers', null, {'X-Fixture': 'variant'}, true, false),
        ('expired file', null, null, false, false),
      ]) {
    test('$label preserves raw cache stream and warming scope', () async {
      final fetches = <String>[];
      final queue = PosterWarmQueue(
        fetch: (url) async {
          fetches.add(url);
        },
        isBlocked: (_) => false,
      );
      final file = MemoryFileSystem().file('/raw')..writeAsBytesSync([1]);
      const progress = DownloadProgress(url, 100, 60);
      final info = FileInfo(
        file,
        FileSource.Cache,
        DateTime(fresh ? 2099 : 2000),
        url,
      );
      final source = Stream<FileResponse>.fromIterable([progress, info]);
      final observed = observePosterRawRead(
        source,
        queue: queue,
        url: url,
        key: key,
        headers: headers,
      );
      expect(observed.isBroadcast, isFalse);
      await expectLater(
        observed,
        emitsInOrder([same(progress), same(info), emitsDone]),
      );
      queue.enqueue([url, other]);
      await Future<void>.delayed(Duration.zero);
      expect(fetches, [if (!skipped) url, other]);
    });
  }
  test(
    'raw read errors and canceled subscriptions do not suppress warming',
    () async {
      final fetches = <String>[];
      final queue = PosterWarmQueue(
        fetch: (url) async {
          fetches.add(url);
        },
        isBlocked: (_) => false,
      );
      final error = StateError('failed direct read');
      final failed = observePosterRawRead(
        Stream<FileResponse>.error(error),
        queue: queue,
        url: url,
      );
      await expectLater(
        failed,
        emitsInOrder([emitsError(same(error)), emitsDone]),
      );
      final pending = StreamController<FileResponse>();
      final canceled = observePosterRawRead(
        pending.stream,
        queue: queue,
        url: other,
      ).listen((_) => fail('canceled read delivered data'));
      await canceled.cancel();
      await pending.close();
      queue.enqueue([url, other]);
      await Future<void>.delayed(Duration.zero);
      expect(fetches, [url, other]);
    },
  );
}
