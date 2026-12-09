import 'dart:async';

import 'package:animewitcher/core/network/poster_retry_evictions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('twelve cards with one failed URL share one eviction', () async {
    final active = <String, Completer<bool>>{};
    final calls = <String>[];
    final evictions = PosterRetryEvictions((url) {
      calls.add(url);
      return (active[url] = Completer<bool>()).future;
    });

    final shared = List.generate(12, (_) => evictions.run('poster'));
    final independent = evictions.run('banner');
    expect(calls, ['poster', 'banner']);
    expect(shared, everyElement(same(shared.first)));
    active.remove('banner')!.complete(true);
    expect(await independent, isTrue);
    active.remove('poster')!.complete(false);
    expect(await Future.wait(shared), everyElement(isFalse));

    final retry = evictions.run('poster');
    expect(calls, ['poster', 'banner', 'poster']);
    active.remove('poster')!.complete(true);
    expect(await retry, isTrue);
  });

  test('an eviction that fails cannot pin its URL in the queue', () async {
    var attempts = 0;
    final evictions = PosterRetryEvictions((_) {
      if (++attempts == 1) throw StateError('simulated disk failure');
      return Future.value(true);
    });
    await expectLater(evictions.run('poster'), throwsStateError);
    expect(await evictions.run('poster'), isTrue);
    expect(attempts, 2);
  });
}
