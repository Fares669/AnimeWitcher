import 'dart:convert';

import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'native Android only counts an exact zero-byte parallel child marker',
    () async {
      DownloadTask child(
        String id, {
        String group = 'chunk',
        String parent = 'aw_v2_android_run_1',
        String range = 'bytes=0-99',
      }) => DownloadTask(
        taskId: id,
        url: 'http://127.0.0.1/fixture',
        group: group,
        headers: {'Range': range},
        metaData: jsonEncode({'parentTaskId': parent, 'from': 0, 'to': 99}),
      );

      final zero = child('zero');
      final partial = child('partial');
      final rows = <String, ResumeData>{
        'zero': ResumeData(zero, ''),
        'partial': ResumeData(partial, '/owned/partial', 4, '"tag"'),
        'offset': ResumeData(child('offset'), '', 1),
        'etag': ResumeData(child('etag'), '', 0, '"tag"'),
        'ordinary': ResumeData(child('ordinary', group: 'downloads_v2'), ''),
        'wrongParent': ResumeData(child('wrongParent', parent: 'foreign'), ''),
        'wrongRange': ResumeData(child('wrongRange', range: 'bytes=0-100'), ''),
        'wrongId': ResumeData(zero, ''),
      };
      final native = _ReadOnlyNativeCheckpoints(rows);
      final android = DownloadPersistentStorageV2(
        nativeCheckpoints: native,
        androidCheckpoints: true,
      );
      final other = DownloadPersistentStorageV2(
        nativeCheckpoints: native,
        androidCheckpoints: false,
      );
      final ids = [...rows.keys, 'missing'];
      expect(await android.countResumeDataForTasks(ids), 2);
      expect(await other.countResumeDataForTasks(ids), 1);
      expect(await android.hasResumeData('zero'), isFalse);
      expect(await android.matchesNativeResumeCheckpoint(zero), isFalse);
    },
  );
}

final class _ReadOnlyNativeCheckpoints extends NativePersistentStorage {
  _ReadOnlyNativeCheckpoints(this.rows);
  final Map<String, ResumeData> rows;

  @override
  Future<ResumeData?> retrieveResumeData(String taskId) async => rows[taskId];
}
