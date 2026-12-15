import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('old enabled preference cannot restart production file logging', () {
    final container = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(_PreviouslyEnabled()),
      ],
    );
    addTearDown(container.dispose);
    final diagnostics = container.read(downloadDiagnosticsV2Provider);
    expect(diagnostics, isA<NoopDownloadDiagnosticsV2>());
    expect(diagnostics.isTransportRecordingEnabled, isFalse);
    diagnostics.recordTransport('parallel.heartbeat', {'taskId': 'episode'});
  });
}

final class _PreviouslyEnabled extends SettingsRepository {
  _PreviouslyEnabled() : super(StorageService());

  @override
  bool getDownloadDiagnosticLog() => true;
}
