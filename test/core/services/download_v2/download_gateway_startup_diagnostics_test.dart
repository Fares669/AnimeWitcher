import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'disabled diagnostics do not inventory paused downloads at startup',
    () async {
      const count = 120;
      final storage = _InventoryStorage(count);
      final native = _InventoryDownloader(storage);
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: native,
        isIOS: () => false,
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
        diagnostics: FileDownloadDiagnosticsV2(
          enabled: () => false,
          directoryProvider: () => throw StateError('File logging is disabled'),
        ),
      );
      await gateway.initialize();

      expect(native.starts, 1);
      expect(
        storage.recordLists,
        1,
        reason: 'normal restoration still reads task records',
      );
      expect(native.nativeLists, 0);
      expect(storage.pausedLists, 0);
      expect(storage.resumeReads, 0);
    },
  );

  test('enabled diagnostics still report complete startup inventory', () async {
    const count = 120;
    final storage = _InventoryStorage(count);
    final native = _InventoryDownloader(storage);
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    final gateway = PackageBackgroundDownloaderGateway(
      downloader: native,
      isIOS: () => false,
      notificationPreferences: () => DownloadNotificationPrefs.disabled,
      diagnostics: diagnostics,
    );
    await gateway.initialize();

    expect(native.starts, 1);
    expect(storage.recordLists, 2);
    expect(native.nativeLists, 1);
    expect(storage.pausedLists, 1);
    expect(storage.resumeReads, count);
    expect(
      diagnostics.transportEvents.single,
      containsPair('event', 'startup.inventory'),
    );
    expect(
      diagnostics.transportEvents.single,
      containsPair('pausedTaskCount', count),
    );
    expect(
      diagnostics.transportEvents.single,
      containsPair('resumeDataCount', 1),
    );
  });
}

final class _InventoryStorage implements PersistentStorage {
  _InventoryStorage(int count)
    : paused = List<Task>.generate(
        count,
        (i) => DownloadTask(
          taskId: 'paused-$i',
          url: 'https://example.invalid/offline-fixture',
        ),
      );

  final List<Task> paused;
  int recordLists = 0;
  int pausedLists = 0;
  int resumeReads = 0;

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() async {
    recordLists++;
    return [];
  }

  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) async => null;

  @override
  Future<List<Task>> retrieveAllPausedTasks() async {
    pausedLists++;
    return paused;
  }

  @override
  Future<ResumeData?> retrieveResumeData(String taskId) async {
    resumeReads++;
    return taskId == 'paused-0' ? ResumeData(paused.first, 'fixture') : null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _InventoryDatabase implements Database {
  _InventoryDatabase(this.storage);

  @override
  final PersistentStorage storage;

  @override
  Future<List<TaskRecord>> allRecords({String? group}) =>
      storage.retrieveAllTaskRecords();

  @override
  Future<TaskRecord?> recordForId(String taskId) =>
      storage.retrieveTaskRecord(taskId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _InventoryDownloader implements FileDownloader {
  _InventoryDownloader(_InventoryStorage storage)
    : database = _InventoryDatabase(storage);

  @override
  final Database database;

  int starts = 0;
  int nativeLists = 0;

  @override
  Stream<TaskUpdate> get updates => const Stream.empty();

  @override
  Future<List<(String, String)>> configure({
    dynamic globalConfig,
    dynamic androidConfig,
    dynamic iOSConfig,
    dynamic desktopConfig,
  }) async => [];

  @override
  Future<void> start({
    bool doTrackTasks = true,
    bool markDownloadedComplete = true,
    bool doRescheduleKilledTasks = true,
    bool autoCleanDatabase = false,
  }) async {
    starts++;
  }

  @override
  Future<List<Task>> allTasks({
    String group = FileDownloader.defaultGroup,
    bool includeTasksWaitingToRetry = true,
    bool allGroups = false,
  }) async {
    nativeLists++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
