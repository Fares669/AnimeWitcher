import 'package:animewitcher/core/services/download_v2/current_download_task_owners.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native telemetry retains first-owner order across reuse and removal', () {
    final owners = CurrentDownloadTaskOwners();
    const first = DownloadLogicalId('first');
    const second = DownloadLogicalId('second');
    const third = DownloadLogicalId('third');
    owners[first] = 'first-before';
    owners[second] = 'shared';
    owners[third] = 'shared';
    expect(owners.ownerOf('shared'), second);

    // Updating an old logical ID preserves its earlier insertion order.
    owners[first] = 'shared';
    expect(owners.ownerOf('first-before'), isNull);
    expect(owners.ownerOf('shared'), first);
    expect(owners.remove(first), 'shared');
    expect(owners.ownerOf('shared'), second);

    owners[second] = 'next-generation';
    expect(owners.ownerOf('shared'), third);
    expect(owners.ownerOf('next-generation'), second);
    owners[first] = 'next-generation';
    expect(owners.ownerOf('next-generation'), second);
    expect(owners[first], 'next-generation');
  });

  test('cache eviction and unrelated mutation preserve exact ownership', () {
    final owners = CurrentDownloadTaskOwners();
    for (var index = 0; index < 12; index++) {
      final id = DownloadLogicalId('logical-$index');
      owners[id] = 'task-$index';
      expect(owners.ownerOf('task-$index'), id);
    }
    expect(owners.ownerOf('task-0'), const DownloadLogicalId('logical-0'));
    expect(owners.ownerOf('unknown'), isNull);
    owners[const DownloadLogicalId('logical-0')] = 'moved';
    expect(owners.ownerOf('task-0'), isNull);
    expect(owners.ownerOf('moved'), const DownloadLogicalId('logical-0'));
    expect(owners.ownerOf('task-11'), const DownloadLogicalId('logical-11'));
  });
  test('legacy ownership remains ambiguous until every other alias moves', () {
    final owners = LegacyDownloadTaskOwners();
    const first = DownloadLogicalId('first');
    const second = DownloadLogicalId('second');
    const third = DownloadLogicalId('third');
    const fourth = DownloadLogicalId('fourth');
    final canonical = DownloadLogicalId('dl_${'a' * 32}');
    owners.add(first, 'old');
    owners.add(second, 'old');
    owners.add(third, 'old');
    final generated = taskIdForGeneration(canonical, 1);
    owners.add(canonical, generated);
    expect(owners.contains(generated), isFalse);
    expect(owners.canControl(first, 'old'), isFalse);
    expect(owners.canControl(fourth, 'old'), isFalse);
    owners.remove('old', () => [(first, 'old'), (third, 'old')]);
    expect(owners.canControl(first, 'old'), isFalse);
    owners.remove('old', () => [(first, 'old'), (third, 'new')]);
    expect(owners.canControl(first, 'old'), isTrue);
    expect(owners.canControl(third, 'old'), isFalse);
    owners.remove('old', () => throw StateError('unique owner never scans'));
    expect(owners.canControl(fourth, 'old'), isTrue);
  });

}
