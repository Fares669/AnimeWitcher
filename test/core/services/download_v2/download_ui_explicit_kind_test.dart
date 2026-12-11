import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'UI625R explicit archive playback rejects a record reclassified as manga',
    () async {
      final temp = await Directory.systemTemp.createTemp('aw-kind-guard-');
      addTearDown(() => temp.delete(recursive: true));
      final selected = await File('${temp.path}/selected.mp4')
          .writeAsBytes([1, 2]);
      final other = await File('${temp.path}/other.mp4').writeAsBytes([3, 4]);
      final item = MultimediaItem(
        title: 'Saved series',
        url: 'show://kind-guard',
        posterUrl: '',
        provider: 'offline.fixture',
        contentType: MultimediaContentType.series,
      );
      final episode = Episode(name: 'Saved episode', url: 'episode://shared');
      final store = InMemoryLogicalDownloadStoreV2();
      final chosen = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: const DownloadLogicalId('picked'),
        mediaId: item.url,
        unitKey: episode.url,
        variantKey: 'chosen',
        generation: 1,
        taskId: 'picked-task',
        intent: DownloadUserIntent.active,
        destinationPath: selected.path,
        sourceDescriptor: const {'providerId': 'offline.fixture'},
        updatedAtMillis: 1,
        completedAtMillis: 1,
        expectedBytes: 2,
      );
      await store.put(chosen);
      await store.put(
        chosen.copyWith(
          logicalId: const DownloadLogicalId('other'),
          taskId: 'other-task',
          variantKey: 'alternative',
          destinationPath: other.path,
          updatedAtMillis: 2,
        ),
      );
      final container = ProviderContainer(
        overrides: [logicalDownloadStoreV2Provider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);
      final files = container.read(downloadedFilesProvider.notifier);
      Future<File?> chooseSavedRow() => files.resolveFile(
        item,
        episode: episode,
        logicalId: chosen.logicalId.value,
      );
      expect((await chooseSavedRow())?.path, selected.path);

      // Simulate inconsistent local metadata for the exact archive selection.
      // Its ID, unit, provider and video-looking bytes are still all valid;
      // only the authoritative application's media kind has changed.
      await store.put(
        chosen.copyWith(mediaKind: DownloadMediaKind.mangaChapter),
      );
      expect(await chooseSavedRow(), isNull);
      expect(
        (await files.resolveFile(item, episode: episode))?.path,
        other.path,
      );
      expect(await selected.readAsBytes(), [1, 2]);
      expect(await other.readAsBytes(), [3, 4]);
    },
  );
}
