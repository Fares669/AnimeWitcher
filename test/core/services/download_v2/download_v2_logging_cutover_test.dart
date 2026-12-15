import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('production diagnostics are inert regardless of old saved settings', () {
    final settings = File(
      'lib/features/settings/presentation/general_settings_provider.dart',
    ).readAsStringSync();
    final v2Provider = File(
      'lib/core/services/download_v2/download_v2_provider.dart',
    ).readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    final swift = File('ios/Runner/DownloadNativeWaitingQueue.swift')
        .readAsStringSync();
    final logger = swift.substring(
      swift.indexOf('enum DownloadNativeDiagnosticLog'),
      swift.indexOf('import ObjectiveC'),
    );

    expect(settings, isNot(contains('setDownloadDiagnosticLog')));
    expect(v2Provider, contains('const NoopDownloadDiagnosticsV2()'));
    expect(v2Provider, isNot(contains('FileDownloadDiagnosticsV2')));
    expect(v2Provider, isNot(contains('getDownloadDiagnosticLog')));
    expect(v2Provider, isNot(contains('onConnectivityChanged')));
    expect(main, isNot(contains('addTimingsCallback')));
    expect(main, isNot(contains('AppFpsLayer')));
    expect(logger, isNot(contains('UserDefaults')));
    expect(logger, isNot(contains('FileHandle')));
    expect(logger, isNot(contains('queue.sync')));
  });
}
