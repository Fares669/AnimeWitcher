import 'package:animewitcher/core/services/download_parallel.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('adaptive parallel downloads', () {
    test('manual powers-of-two only; migrates Auto and invalid to four', () {
      expect(kDownloadPartChoices, [1, 2, 4, 8, 16, 32]);
      for (final value in kDownloadPartChoices) {
        expect(normalizeDownloadPartPreference(value), value);
        expect(normalizeDownloadPartPreference(value.toString()), value);
        expect(normalizeDownloadPartPreference(value.toDouble()), value);
      }
      for (final value in [null, 0, -1, 33, 99, true, double.nan, 2.4, 'bad']) {
        expect(normalizeDownloadPartPreference(value), 4);
      }
      expect(normalizeDownloadPartPreference(3), 2);
      expect(normalizeDownloadPartPreference(5), 4);
      expect(normalizeDownloadPartPreference(15), 8);
      expect(normalizeDownloadPartPreference(17), 16);
      expect(normalizeDownloadPartPreference(31), 16);
    });

    test(
      'Manga old Auto uses manual default and explicit widths stay exact',
      () {
        expect(mangaChapterPageConnectionsFromPreference(0), 4);
        expect(mangaChapterPageConnectionsFromPreference(1), 1);
        expect(mangaChapterPageConnectionsFromPreference(16), 16);
        expect(mangaChapterPageConnectionsFromPreference(32), 32);
      },
    );

    test('never splits without proven Range support and size', () {
      expect(
        selectAdaptiveDownloadParts(
          preference: 16,
          totalBytes: 900 * 1024 * 1024,
          supportsRanges: false,
        ),
        1,
      );
      expect(
        selectAdaptiveDownloadParts(
          preference: 16,
          totalBytes: -1,
          supportsRanges: true,
        ),
        1,
      );
    });

    test('manual width does not change as the file size changes', () {
      const mib = 1024 * 1024;
      for (final n in [1, 99, 100, 199, 200, 399, 400, 799, 800, 2048]) {
        expect(
          selectAdaptiveDownloadParts(
            preference: 0,
            totalBytes: n * mib,
            supportsRanges: true,
          ),
          4,
        );
        for (final width in kDownloadPartChoices) {
          expect(
            selectAdaptiveDownloadParts(
              preference: width,
              totalBytes: n * mib,
              supportsRanges: true,
            ),
            width,
          );
        }
      }
    });

    test('iOS V2 preserves manual width when metadata Range support is inconclusive', () {
      const mib = 1024 * 1024;
      expect(
        selectV2DownloadParts(
          preference: 16,
          totalBytes: 392 * mib,
          metadataSupportsRanges: false,
          isIOS: true,
        ),
        16,
      );
      expect(
        selectV2DownloadParts(
          preference: 16,
          totalBytes: 392 * mib,
          metadataSupportsRanges: false,
          isIOS: false,
        ),
        1,
      );
    });

    test('iOS V2 old Auto migrates to default even before Range is proven', () {
      const mib = 1024 * 1024;
      expect(
        selectV2DownloadParts(
          preference: 0,
          totalBytes: 392 * mib,
          metadataSupportsRanges: false,
          isIOS: true,
        ),
        4,
      );
      expect(
        selectV2DownloadParts(
          preference: 0,
          totalBytes: 99 * mib,
          metadataSupportsRanges: false,
          isIOS: true,
        ),
        4,
      );
    });

    test('manual preference can request the full thirty-two', () {
      const mib = 1024 * 1024;
      expect(
        selectAdaptiveDownloadParts(
          preference: 32,
          totalBytes: 2 * 1024 * mib,
          supportsRanges: true,
        ),
        32,
      );
    });

    test('legacy preference helper preserves the selected width', () {
      expect(
        effectiveDownloadPartsForPlatform(selectedParts: 16, isIOS: true),
        16,
      );
      expect(
        effectiveDownloadPartsForPlatform(selectedParts: 8, isIOS: true),
        8,
      );
      expect(
        effectiveDownloadPartsForPlatform(selectedParts: 1, isIOS: true),
        1,
      );
      expect(
        effectiveDownloadPartsForPlatform(selectedParts: 16, isIOS: false),
        16,
      );
    });

    test('fresh exact width only when large-range proof is qualified', () {
      const mib = 1024 * 1024;
      for (final width in kDownloadPartChoices) {
        int plan(int size, DownloadFreshRangeLayout layout) =>
            selectFreshDownloadWorkUnitCount(
              connections: width,
              totalBytes: size,
              layout: layout,
            );
        expect(
          plan(
            width * 8 * mib,
            DownloadFreshRangeLayout.connectionWidthWithinIOSProof,
          ),
          width,
        );
        expect(
          plan(
            width * 8 * mib + 1,
            DownloadFreshRangeLayout.connectionWidthWithinIOSProof,
          ),
          selectDownloadWorkUnitCount(
            connections: width,
            totalBytes: width * 8 * mib + 1,
          ),
        );
        expect(
          plan(width * 8 * mib + 1, DownloadFreshRangeLayout.connectionWidth),
          width,
        );
        expect(
          plan(1, DownloadFreshRangeLayout.connectionWidthWithinIOSProof),
          1,
        );
      }
      expect(kDownloadGlobalConnectionBudget, 32);
      expect(kDownloadIOSHistoricalRangeProofBytes, 8 * mib);
    });

    test('large ranges keep spare tail work without adding connections', () {
      const mib = 1024 * 1024;
      expect(
        selectDownloadWorkUnitCount(connections: 4, totalBytes: 4 * mib),
        8,
      );
      expect(
        selectDownloadWorkUnitCount(connections: 16, totalBytes: 16 * mib),
        32,
      );
      expect(kDownloadWorkUnitsMax, 128);
      expect(kDownloadLegacyWorkUnitsMax, 512);
    });

    test('large episodes keep the durable work queue bounded', () {
      const mib = 1024 * 1024;
      expect(
        selectDownloadWorkUnitCount(connections: 16, totalBytes: 752 * mib),
        128,
        reason:
            'connection parallelism stays at sixteen while the immutable '
            'checkpoint queue must not fan out to hundreds of 1 MiB tasks',
      );
      expect(kDownloadCheckpointTargetBytes, 4 * mib);
    });

    test('work units never outnumber the bytes in a tiny file', () {
      expect(selectDownloadWorkUnitCount(connections: 16, totalBytes: 1), 1);
      expect(selectDownloadWorkUnitCount(connections: 16, totalBytes: 3), 3);
      expect(selectDownloadWorkUnitCount(connections: 16, totalBytes: 16), 16);
    });

    test('tail work never creates tiny extra ranges', () {
      const mib = 1024 * 1024;
      expect(
        selectDownloadWorkUnitCount(connections: 16, totalBytes: 4 * mib),
        16,
      );
      expect(
        selectDownloadWorkUnitCount(connections: 1, totalBytes: 2 * 1024 * mib),
        128,
        reason:
            'one native writer still needs a bounded durable work queue; '
            'connection count and checkpoint count are separate concerns',
      );
    });

    test('Gopeed-style ramp reaches thirty-two gradually', () {
      expect(downloadConnectionRampBatches(1), [1]);
      expect(downloadConnectionRampBatches(4), [1, 2, 1]);
      expect(downloadConnectionRampBatches(8), [1, 2, 4, 1]);
      expect(downloadConnectionRampBatches(16), [1, 2, 4, 8, 1]);
      expect(downloadConnectionRampBatches(32), [1, 2, 4, 8, 16, 1]);
      expect(downloadConnectionRampBatches(99), [1, 2, 4, 8, 16, 1]);
    });

    test('builds one logical parent with the same taskId', () {
      final normal = DownloadTask(
        taskId: 'episode-12',
        url: 'https://example.com/episode.mp4',
        filename: 'episode.mp4',
        displayName: 'Episode 12',
        directory: 'downloads',
        headers: const {'Referer': 'https://example.com'},
        updates: Updates.statusAndProgress,
        allowPause: true,
        group: kLogicalDownloadGroup,
        metaData: 'episode:12',
      );
      final parallel = buildAdaptiveDownloadTask(template: normal, parts: 16);
      expect(parallel, isA<ParallelDownloadTask>());
      expect(parallel.taskId, normal.taskId);
      expect(parallel.filename, normal.filename);
      expect(parallel.metaData, normal.metaData);
      expect(parallel.group, kLogicalDownloadGroup);
      expect(downloadTaskPartCount(parallel), 16);
    });

    test('persistent child metadata resolves only its logical parent', () {
      final child = DownloadTask(
        taskId: 'episode.part.0',
        url: 'https://cdn.test/video',
        group: kPersistentDownloadChunkGroup,
        metaData: '{"parentTaskId":"episode"}',
      );
      final malformed = child.copyWith(metaData: 'not-json');
      final logical = DownloadTask(
        taskId: 'episode',
        url: 'https://cdn.test/video',
        group: kLogicalDownloadGroup,
        metaData: '{"parentTaskId":"wrong"}',
      );

      expect(downloadInternalParentTaskId(child), 'episode');
      expect(downloadInternalParentTaskId(malformed), isNull);
      expect(downloadInternalParentTaskId(logical), isNull);
    });

    test('internal chunks are never logical episode tasks', () {
      final child = DownloadTask(
        url: 'https://example.com/episode.mp4',
        group: FileDownloader.chunkGroup,
      );
      final parent = ParallelDownloadTask(
        url: 'https://example.com/episode.mp4',
        chunks: 16,
      );
      expect(isInternalDownloaderChunk(child), isTrue);
      expect(isLogicalEpisodeDownloadTask(child), isFalse);
      expect(kPersistentDownloadChunkGroup, isNot(kLogicalDownloadGroup));
      expect(isLogicalEpisodeDownloadTask(parent), isTrue);
    });
    test('range probe parser accepts HTTP case and whitespace variants', () {
      expect(parseRangeProbeTotalBytesV2('bytes 0-0/123'), 123);
      expect(parseRangeProbeTotalBytesV2('  ByTeS  0 - 0 / 456  '), 456);
      expect(parseRangeProbeTotalBytesV2('bytes 0-0/*'), isNull);
      expect(parseRangeProbeTotalBytesV2('bytes 1-1/123'), isNull);
    });
  });
}
