import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('disabled diagnostics do not inspect transport payloads', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-log-');
    addTearDown(() => directory.delete(recursive: true));
    var enabled = false;
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => enabled,
    );
    final fields = _ObservedDiagnosticFields();

    diagnostics.recordTransport('parallel.candidate', fields);
    await diagnostics.flush();
    expect(fields.inspected, 0);
    expect(await diagnostics.listFiles(), isEmpty);

    enabled = true;
    diagnostics.recordTransport('parallel.candidate', fields);
    await diagnostics.flush();
    expect(fields.inspected, 1);
    expect(await diagnostics.listFiles(), hasLength(1));
  });

  test(
    'snapshot sampling checks the switch once without changing enabled fields',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aw-v2-snapshot-',
      );
      addTearDown(() => directory.delete(recursive: true));
      var enabled = false;
      var settingReads = 0;
      final diagnostics = FileDownloadDiagnosticsV2(
        directoryProvider: () async => directory,
        enabled: () {
          settingReads++;
          return enabled;
        },
      );
      const logical = DownloadLogicalId('local-chapter');
      const snapshot = DownloadTransportSnapshot(
        taskId: 'chapter-v2',
        status: DownloadTransportStatus.held,
        progress: 0,
        completedPages: 2,
        totalPages: 8,
        transferredBytes: 512,
        activeConnections: 0,
      );
      diagnostics.recordSnapshot(logical, 1, snapshot);
      await diagnostics.flush();
      expect(settingReads, 1);
      expect(await diagnostics.listFiles(), isEmpty);

      enabled = true;
      diagnostics.recordSnapshot(logical, 1, snapshot);
      await diagnostics.flush();
      expect(settingReads, 2);
      final file = (await diagnostics.listFiles()).single;
      final payload = jsonDecode((await file.readAsLines()).single) as Map;
      expect(payload['logicalId'], logical.value);
      expect(payload['status'], 'held');
      expect(payload['holdCategory'], 'packageHeld');
      expect(payload['progress'], .25);
      expect(payload['transferredBytes'], 512);
      expect(payload['activeConnections'], 0);
    },
  );
}

final class _ObservedDiagnosticFields extends MapBase<String, Object?> {
  final Map<String, Object?> _values = {'order': 1};
  int inspected = 0;

  @override
  Iterable<MapEntry<String, Object?>> get entries {
    inspected++;
    return _values.entries;
  }

  @override
  Object? operator [](Object? key) => _values[key];

  @override
  void operator []=(String key, Object? value) => _values[key] = value;

  @override
  void clear() => _values.clear();

  @override
  Iterable<String> get keys => _values.keys;

  @override
  Object? remove(Object? key) => _values.remove(key);
}
