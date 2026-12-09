import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _episodeKey = 'https://downloads.fixture/linked';
const _extension = 'details.fixture.extension';
const _episodeId = 'ep';

LogicalDownloadRecordV2 _record(
  String id,
  File file,
  int timestamp, {
  String? provider = _extension,
  String unitKey = _episodeKey,
}) => LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId(id),
  mediaId: _episodeId,
  unitKey: unitKey,
  variantKey: id,
  generation: 1,
  taskId: 'task-$id',
  intent: DownloadUserIntent.active,
  destinationPath: file.path,
  sourceDescriptor: {if (provider != null) 'providerId': provider},
  updatedAtMillis: timestamp,
  completedAtMillis: 1,
  expectedBytes: 2,
);

MultimediaItem _item(String provider) => MultimediaItem(
  title: 'Details downloads fixture',
  url: _episodeKey,
  posterUrl: '',
  provider: provider,
);

DownloadedFiles _resolver(InMemoryLogicalDownloadStoreV2 store) {
  final container = ProviderContainer(
    overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  return container.read(downloadedFilesProvider.notifier);
}

Future<Directory> _temp() async {
  final root = await Directory.systemTemp.createTemp('aw-details-file-work-');
  addTearDown(() => root.delete(recursive: true));
  return root;
}

void main() {
  test(
    'file resolution avoids repeated provider scopes for the same unit',
    () async {
      final root = await _temp();
      final selected = await File('${root.path}/selected.mp4')
          .writeAsBytes([1, 2]);
      final foreign = await File('${root.path}/foreign.mp4')
          .writeAsBytes([3, 4]);
      final store = InMemoryLogicalDownloadStoreV2();
      for (var i = 0; i < 64; i++) {
        await store.put(_record('valid-$i', selected, i));
      }
      await store.put(
        _record(
          'wrong-provider',
          foreign,
          500,
          provider: 'unrelated.extension',
        ),
      );
      final resolver = _resolver(store);

      final previous = debugPrint;
      var scopeCalls = 0;
      debugPrint = (message, {wrapWidth}) {
        if (message == 'DETAILS0193_PROVIDER_SCOPE') scopeCalls++;
      };
      addTearDown(() => debugPrint = previous);
      final actual = await resolver.resolveFile(_item(_extension));
      expect(actual?.path, selected.path);
      if (const bool.fromEnvironment('AW_CYCLE0193_INSTRUMENTED')) {
        previous('DETAILS0193 provider scope calls=$scopeCalls');
        const stock = bool.fromEnvironment('AW_CYCLE0193_STOCK');
        expect(scopeCalls, stock ? 130 : 2);
      }
      expect(
        await resolver.resolveFile(
          _item(_extension),
          logicalId: 'wrong-provider',
        ),
        isNull,
      );
      expect(
        (await resolver.resolveFile(
          _item('  $_extension  '),
          logicalId: 'valid-7',
        ))?.path,
        selected.path,
      );
    },
  );

  test(
    'valid newest bypasses sorting; corruption and ties keep old choice',
    () async {
      final root = await _temp();
      final newest = await File('${root.path}/newest.mp4').writeAsBytes([1, 2]);
      final previous = await File('${root.path}/previous.mp4')
          .writeAsBytes([3, 4]);
      final oldest = await File('${root.path}/oldest.mp4').writeAsBytes([5, 6]);
      final store = InMemoryLogicalDownloadStoreV2();
      // Include enough variants to exercise the usual nonsingleton sort path.
      for (var i = 0; i < 60; i++) {
        await store.put(_record('older-$i', oldest, i));
      }
      await store.put(_record('old-but-valid', previous, 80));
      await store.put(_record('newest', newest, 81));
      final resolver = _resolver(store);
      final printBefore = debugPrint;
      var comparisons = 0;
      debugPrint = (message, {wrapWidth}) {
        if (message == 'DETAILS0194_FILE_COMPARE') comparisons++;
      };
      addTearDown(() => debugPrint = printBefore);
      final first = await resolver.resolveFile(_item(_extension));
      expect(first?.path, newest.path);
      if (const bool.fromEnvironment('AW_CYCLE0194_INSTRUMENTED')) {
        printBefore('DETAILS0194 valid-newest sort comparisons=$comparisons');
        const stock = bool.fromEnvironment('AW_CYCLE0194_STOCK');
        expect(comparisons, stock ? greaterThan(0) : 0);
      }

      await newest.writeAsBytes([1]);
      expect(
        (await resolver.resolveFile(_item(_extension)))?.path,
        previous.path,
      );
      expect(
        await resolver.resolveFile(_item(_extension), logicalId: 'newest'),
        isNull,
      );

      await newest.writeAsBytes([1, 2]);
      await store.put(_record('same-timestamp', newest, 80));
      await store.remove(const DownloadLogicalId('newest'));
      final same = (await store.all())
        ..sort((a, b) => b.updatedAtMillis.compareTo(a.updatedAtMillis));
      expect(
        (await resolver.resolveFile(_item(_extension)))?.path,
        same.first.destinationPath,
      );
    },
  );
}
