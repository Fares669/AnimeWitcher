"""Exercise patched session selection and range admission at fake native boundaries.

Requires ruby, swiftc and either flutter pub get or an extracted package at
BACKGROUND_DOWNLOADER_PLUGIN_ROOT. This exercises the CocoaPods patch
against the installed package, not a duplicate of its scheduling expression.
It does not simulate Apple's scheduling or replace an iOS device test.
"""
from pathlib import Path
import json
import os
import re
import shutil
import subprocess
import tempfile
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[2]
if os.environ.get('BACKGROUND_DOWNLOADER_PLUGIN_ROOT'):
    plugin = Path(os.environ['BACKGROUND_DOWNLOADER_PLUGIN_ROOT'])
else:
    packages = json.loads((ROOT / '.dart_tool/package_config.json').read_text())['packages']
    package = next(p for p in packages if p['name'] == 'background_downloader')
    plugin = Path(urlparse(package['rootUri']).path)
    if not plugin.is_absolute():
        plugin = (ROOT / '.dart_tool' / plugin).resolve()
relative = Path('ios/background_downloader/Sources/background_downloader')

FAKES = r'''
import Foundation
final class URLSessionConfiguration {
  var identifier: String?
  var timeoutIntervalForRequest = 45.0
  var timeoutIntervalForResource = 900.0
  var connectionProxyDictionary: [AnyHashable: Any]? = ["proxy": "test"]
  var httpMaximumConnectionsPerHost = 6
  var allowsCellularAccess = false
  var allowsExpensiveNetworkAccess = false
  var allowsConstrainedNetworkAccess = false
  var waitsForConnectivity = false
  static var `default`: URLSessionConfiguration { URLSessionConfiguration() }
}
public class URLSessionTask {
  enum State { case running, suspended, canceling, completed }
  var state = State.running
  var taskDescription: String?
  let taskIdentifier = 1
  let session: URLSession?
  init(session: URLSession? = nil) { self.session = session }
}
final class URLSessionUploadTask: URLSessionTask {}
final class URLSession {
  let configuration: URLSessionConfiguration
  let delegateQueue: OperationQueue
  var tasks: [URLSessionTask] = []
  init(configuration: URLSessionConfiguration, delegate: AnyObject?, delegateQueue: OperationQueue?) {
    self.configuration = configuration
    self.delegateQueue = delegateQueue ?? OperationQueue()
  }
  var allTasks: [URLSessionTask] { get async { tasks } }
  func downloadTask(with request: String) -> URLSessionTask { URLSessionTask(session: self) }
  func downloadTask(withResumeData data: Data) -> URLSessionTask { URLSessionTask(session: self) }
}
enum UrlSessionDelegate {
  static let instance = NSObject()
  static func createUrlSession() {}
  static var urlSession: URLSession? = {
    let config = URLSessionConfiguration()
    config.identifier = "background"
    return URLSession(configuration: config, delegate: instance, delegateQueue: nil)
  }()
}
struct PageTask: Codable, Equatable {
  var taskId: String
  var taskType = "DownloadTask"
  var group = "animewitcher_parts"
  var httpRequestMethod = "GET"
  var post: String? = nil
  var retriesRemaining = 0
}
typealias Task = PageTask
func taskFrom(jsonString: String) -> Task? {
  try? JSONDecoder().decode(Task.self, from: Data(jsonString.utf8))
}
struct TestResolvedTask {
  let task: PageTask
  let generation: Int64?
  let isSentinel: Bool
}
enum TaskDescriptionCodec {
  enum Description {
    case v2(String, Int64, Bool)
    case legacyTask(PageTask, String?)
  }
  static func parse(_ description: String?) -> Description? {
    switch description {
    case "current": return .v2("episode", 7, false)
    case "stale": return .v2("episode", 6, false)
    case "wrong-id": return .v2("wrong", 7, false)
    case "sentinel": return .v2("episode", 7, true)
    case "legacy": return .legacyTask(PageTask(taskId: "episode"), nil)
    default:
      if let description, let task = taskFrom(jsonString: description) {
        return .legacyTask(task, nil)
      }
      return nil
    }
  }
  static func resolve(urlSessionTask task: URLSessionTask) -> TestResolvedTask? {
    guard parse(task.taskDescription) != nil else { return nil }
    return TestResolvedTask(task: PageTask(taskId: "episode"), generation: 7, isSentinel: false)
  }
}
func jsonStringFor(task: PageTask) -> String? { task.taskId }
final class TaskStore {
  enum State: Equatable { case running, queued, scheduled, retrying, dependent, paused, failedResumable }
  struct Row { let state: State }
  static let shared = TaskStore()
  var availableAndNoTask = true
  var rangeRow: Row?
  func getTask(taskId: String) -> Row? { rangeRow }
  func animeWitcherHasNoTask(taskId: String) -> Bool { availableAndNoTask && rangeRow == nil }
}
actor TaskCoordinator {
  static let shared = TaskCoordinator()
  let taskStore = TaskStore.shared
  struct Admission {
    let json: String
    let task: Task
    let notification: String?
    let bypassHoldingQueue: Bool
  }
  private var admissions = [Admission]()
  func enqueue(
    taskJsonString: String,
    decodedTask: Task,
    notificationConfigJsonString: String?,
    bypassHoldingQueue: Bool
  ) async -> Bool {
    admissions.append(Admission(json: taskJsonString, task: decodedTask,
                                notification: notificationConfigJsonString,
                                bypassHoldingQueue: bypassHoldingQueue))
    return true
  }
  func observedAdmissions() -> [Admission] { admissions }
}
final class Uploader {
  let output: URL
  init(_ output: URL) { self.output = output }
  func outputFileUrl() -> URL { output }
}
'''
CHECKS = r'''
@main enum SessionChecks {
  static func main() async {
    let page = "aw_v2_manga_421dc0c7ff38d8deb02f962e5a88c399_g1_p0001"
    let background = UrlSessionDelegate.urlSession!
    let oldLease = NSObject(), newLease = NSObject()
    precondition(select(page) === background, "no lease uses daemon transport")
    AnimeWitcherDownloadSessions.activate(oldLease)
    precondition(select(page) === background,
                 "foreground page transfers must use the daemon-owned background URLSession")
    AnimeWitcherDownloadSessions.setForeground(false)
    let direct = select(page)
    precondition(direct !== background && direct.configuration.identifier == nil,
                 "a live continued lease must start manga pages without discretionary background scheduling")
    precondition(select(page, resumeData: Data([1])) === direct,
                 "resume data must use the same lease-selected session")
    precondition(direct.delegateQueue === background.delegateQueue, "preserve serial delegate ordering")
    precondition(direct.configuration.timeoutIntervalForRequest == 45)
    precondition(direct.configuration.timeoutIntervalForResource == 900)
    precondition(direct.configuration.connectionProxyDictionary?["proxy"] as? String == "test")
    precondition(!direct.configuration.allowsCellularAccess &&
                 !direct.configuration.allowsExpensiveNetworkAccess &&
                 !direct.configuration.allowsConstrainedNetworkAccess,
                 "direct session preserves the network policies of the background session")
    precondition(direct.configuration.waitsForConnectivity)
    for id in ["aw_v2_video_x_g1", "aw_v2_manga_x_g1_p0001", page + ".part.0", "unrelated"] {
      precondition(select(id) === background, "other transfers keep background ownership")
    }
    AnimeWitcherDownloadSessions.activate(newLease)
    AnimeWitcherDownloadSessions.deactivate(oldLease)
    precondition(select(page) === direct, "stale expiration cannot revoke a replacement lease")
    AnimeWitcherDownloadSessions.setForeground(true)
    precondition(select(page) === background, "foreground return must select durable transport for new work")
    AnimeWitcherDownloadSessions.setForeground(false)
    let backgroundTask = URLSessionTask(), directTask = URLSessionTask()
    background.tasks = [backgroundTask]; direct.tasks = [directTask]
    let all = await AnimeWitcherDownloadSessions.allTasks()!
    precondition(all.count == 2 && all.contains { $0 === directTask } && all.contains { $0 === backgroundTask },
                 "pause/cancel/recovery inventory must see both sessions despite duplicate numeric task IDs")
    directTask.taskDescription = "current"
    precondition(AnimeWitcherDownloadSessions.taskJSON(for: directTask) == "episode",
                 "package-side resolver grants JSON only to the same current generation and task ID")
    for description in ["stale", "wrong-id", "sentinel", "legacy"] {
      directTask.taskDescription = description
      precondition(AnimeWitcherDownloadSessions.taskJSON(for: directTask) == nil)
    }

    precondition(AnimeWitcherDownloadSessions.canDispatchUnownedLegacyTask(
      description: "legacy", expectedTaskId: "episode"))
    precondition(!AnimeWitcherDownloadSessions.canDispatchUnownedLegacyTask(
      description: "legacy", expectedTaskId: "other"))
    precondition(!AnimeWitcherDownloadSessions.canDispatchUnownedLegacyTask(
      description: "current", expectedTaskId: "episode"))
    TaskStore.shared.availableAndNoTask = false
    precondition(!AnimeWitcherDownloadSessions.canDispatchUnownedLegacyTask(
      description: "legacy", expectedTaskId: "episode"))

    let range = PageTask(taskId: "aw_v2_dl_421dc0c7ff38d8deb02f962e5a88c399_g1.part.1")
    func json(_ task: PageTask) -> String {
      String(data: try! JSONEncoder().encode(task), encoding: .utf8)!
    }
    func enqueue(_ task: PageTask, expectedId: String? = nil) async -> Bool {
      await AnimeWitcherDownloadSessions.enqueueImmutableRange(
        taskJSON: json(task), expectedTaskId: expectedId ?? task.taskId
      )
    }
    precondition(!AnimeWitcherDownloadSessions.permitsForegroundRangeClaim(taskId: range.taskId))
    let deniedUnknown = await enqueue(range)
    precondition(!deniedUnknown, "failed store read is not proof of no package owner")
    TaskStore.shared.availableAndNoTask = true
    let statuses: [TaskStore.State] = [
      .running, .queued, .scheduled, .retrying, .dependent, .paused, .failedResumable
    ]
    for status in statuses {
      TaskStore.shared.rangeRow = TaskStore.Row(state: status)
      let canClaim = AnimeWitcherDownloadSessions.permitsForegroundRangeClaim(taskId: range.taskId)
      precondition(canClaim == (status == .paused || status == .failedResumable),
                   "only quiescent resumable rows allow foreground recovery")
      let accepted = await enqueue(range)
      precondition(!accepted, "native fresh admission must not overwrite any package row")
    }
    TaskStore.shared.rangeRow = nil
    precondition(AnimeWitcherDownloadSessions.permitsForegroundRangeClaim(taskId: range.taskId))
    let wrongID = await enqueue(range, expectedId: range.taskId + ".extra")
    precondition(!wrongID)
    let invalidJSON = await AnimeWitcherDownloadSessions.enqueueImmutableRange(
      taskJSON: "{", expectedTaskId: range.taskId
    )
    precondition(!invalidJSON)
    for invalid in [
      PageTask(taskId: range.taskId, taskType: "ParallelDownloadTask"),
      PageTask(taskId: range.taskId, group: "chunk"),
      PageTask(taskId: range.taskId, httpRequestMethod: "POST"),
      PageTask(taskId: range.taskId, post: "request body"),
      PageTask(taskId: range.taskId, retriesRemaining: 2)
    ] {
      let accepted = await enqueue(invalid)
      precondition(!accepted, "only exact zero-retry DownloadTask range GETs reach TaskCoordinator")
    }
    let beforeDispatch = await TaskCoordinator.shared.observedAdmissions()
    precondition(beforeDispatch.isEmpty)
    let accepted = await enqueue(range)
    precondition(accepted)
    let admissions = await TaskCoordinator.shared.observedAdmissions()
    precondition(admissions.count == 1 && admissions[0].task == range &&
                 taskFrom(jsonString: admissions[0].json) == range &&
                 admissions[0].notification == nil && admissions[0].bypassHoldingQueue,
                 "one package-native admission preserves the immutable task, without separate app transport")

    UrlSessionDelegate.urlSession = nil
    let impossibleInventory = await AnimeWitcherDownloadSessions.legacyRangeWriterIds()
    precondition(impossibleInventory == nil, "missing native inventory cannot authorize a replacement")
    UrlSessionDelegate.urlSession = background
    let legacyRunning = URLSessionTask(), legacyCanceling = URLSessionTask(), legacyFinished = URLSessionTask()
    let unrelated = URLSessionTask()
    legacyRunning.taskDescription = json(range)
    let cancelingID = range.taskId + "0"
    legacyCanceling.taskDescription = json(PageTask(taskId: cancelingID))
    legacyCanceling.state = .canceling
    legacyFinished.taskDescription = json(PageTask(taskId: range.taskId + "1"))
    legacyFinished.state = .completed
    unrelated.taskDescription = json(PageTask(taskId: range.taskId + "2", group: "chunk"))
    background.tasks = [backgroundTask, legacyRunning, legacyCanceling, legacyFinished, unrelated]
    let upgraded = await AnimeWitcherDownloadSessions.legacyRangeWriterIds()
    precondition(upgraded == Set([range.taskId, cancelingID]),
                 "upgrade inventories legacy physical writers, including canceling tasks, independently of package state")
    background.tasks = [backgroundTask]
    let cleanInventory = await AnimeWitcherDownloadSessions.legacyRangeWriterIds()
    precondition(cleanInventory?.isEmpty == true)
    UrlSessionDelegate.urlSession = nil
    let cleanCache = await AnimeWitcherDownloadSessions.legacyRangeWriterIds()
    precondition(cleanCache?.isEmpty == true, "only proven-empty legacy inventory is process-cacheable")
    UrlSessionDelegate.urlSession = background

    let uploadTask = URLSessionUploadTask(session: background)
    let uploadKey = AnimeWitcherSessionTaskKey(session: background, taskIdentifier: uploadTask.taskIdentifier)
    let directKey = AnimeWitcherSessionTaskKey(session: direct, taskIdentifier: directTask.taskIdentifier)
    precondition(uploadKey != directKey, "task identifiers are scoped to a native session")
    let uploadFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    precondition(FileManager.default.createFile(atPath: uploadFile.path, contents: Data()))
    ActiveTransferRegistry.shared.registerUploader(Uploader(uploadFile), forSessionTaskKey: uploadKey)
    cleanUploader(for: directTask, in: direct)
    precondition(FileManager.default.fileExists(atPath: uploadFile.path),
                 "a page completion cannot retire an upload with the same session-local numeric ID")
    cleanUploader(for: uploadTask, in: background)
    precondition(!FileManager.default.fileExists(atPath: uploadFile.path))
    AnimeWitcherDownloadSessions.deactivate(newLease)
    precondition(select(page) === background, "expired lease restores daemon fallback for NEW work")
    let retained = await AnimeWitcherDownloadSessions.allTasks()!
    precondition(retained.count == 2 && direct.tasks.count == 1,
                 "expiry must not cancel, hide or recreate already-submitted direct transfers")
    print("PASS: package range admission, paused owner safety, lease selection and session-qualified inventory")
  }
}
'''
with tempfile.TemporaryDirectory(prefix='continued-download-session-') as directory:
    temp = Path(directory)
    shutil.copytree(plugin / relative, temp / relative)
    shutil.copyfile(plugin / 'pubspec.yaml', temp / 'pubspec.yaml')
    patch = ROOT / 'ios/downloader_continued_session_patch.rb'
    if patch.exists():
        invocation = f"require {json.dumps(str(patch))}; patch_background_downloader_continued_session(ARGV[0])"
        # Reject unsupported dependencies before touching any plugin source.
        original_version = (temp / 'pubspec.yaml').read_text()
        (temp / 'pubspec.yaml').write_text(re.sub(r'^version:.*$', 'version: 9.7.0', original_version, flags=re.M))
        original = {p.name: p.read_bytes() for p in (temp / relative).glob('*.swift')}
        rejected = subprocess.run(['ruby', '-e', invocation, str(temp)], capture_output=True)
        assert rejected.returncode != 0
        assert original == {p.name: p.read_bytes() for p in (temp / relative).glob('*.swift')}
        (temp / 'pubspec.yaml').write_text(original_version)
        subprocess.run(['ruby', '-e', invocation, str(temp)], check=True)
        before = {p.name: p.read_bytes() for p in (temp / relative).glob('*.swift')}
        subprocess.run(['ruby', '-e', invocation, str(temp)], check=True)
        assert before == {p.name: p.read_bytes() for p in (temp / relative).glob('*.swift')}, 'patch must be idempotent'
    if patch.exists():
        # The real plugin exports a Task struct. A broad import would shadow
        # Swift's concurrency Task in the manager's actor-hop closures.
        module = temp / 'plugin.swift'
        module.write_text('public struct Task { public init(url: String) {} }\n'
                          'public enum AnimeWitcherDownloadSessions {}\n')
        subprocess.run(['swiftc', '-emit-module', '-module-name', 'background_downloader',
                        str(module), '-emit-module-path', str(temp / 'background_downloader.swiftmodule')], check=True)
        manager = (ROOT / 'ios/Runner/DownloadContinuedProcessingManager.swift').read_text()
        imported = next(line for line in manager.splitlines() if line.startswith('import ') and 'background_downloader' in line)
        probe = temp / 'import.swift'
        probe.write_text(imported + '\nfunc launch() { Task { @MainActor in } }\n')
        subprocess.run(['swiftc', '-typecheck', '-I', str(temp), str(probe)], check=True)
        subprocess.run(['swiftc', '-frontend', '-parse', '-target', 'arm64-apple-ios15.0',
                        *map(str, (temp / relative).glob('*.swift'))], check=True)
    # The app's scene lifecycle must feed the plugin selection cache.
    runner = (ROOT / 'ios/Runner/DownloadNativeWaitingQueue.swift').read_text()
    assert 'AnimeWitcherDownloadSessions.setForeground(active)' in runner
    dispatcher = (temp / relative / 'TransferDispatcher.swift').read_text()
    lane = next(line.strip() for line in dispatcher.splitlines()
                if 'let urlSession = AnimeWitcherDownloadSessions.session(forTaskId:' in line)
    creation = re.search(
        r'let urlSessionDownloadTask = resumeData == nil\n[ \t]*\? urlSession\.downloadTask\(with: request\)\n'
        r'[ \t]*: urlSession\.downloadTask\(withResumeData: resumeData!\)', dispatcher
    ).group()
    selection = '''func select(_ id: String, resumeData: Data? = nil) -> URLSession {
      let task = PageTask(taskId: id), request = "test"
      %s
      %s
      return urlSessionDownloadTask.session!
    }
''' % (lane, creation)

    delegate = (temp / relative / 'UrlSessionDelegate.swift').read_text()
    cleanup = re.search(
        r'let sessionTaskKey = AnimeWitcherSessionTaskKey\(session: session, taskIdentifier: task\.taskIdentifier\)'
        r'.*?ActiveTransferRegistry\.shared\.notifySessionTaskCompleted\(sessionTaskKey: sessionTaskKey\)',
        delegate, re.S
    ).group()
    registry = (temp / relative / 'ActiveTransferRegistry.swift').read_text()
    method_start = registry.index('    func registerUploader(')
    method_end = registry.index('    func setTempUploadFilePath(', method_start)
    fields = '\n'.join(line for line in registry.splitlines()
                       if 'private var uploaderBySessionTaskId' in line
                       or 'private var sessionTaskCompletionCallbacks' in line)
    assert fields.count('AnimeWitcherSessionTaskKey') == 2
    registry_code = ('''final class ActiveTransferRegistry {
      static let shared = ActiveTransferRegistry()
      private let lock = NSLock()
    ''' + fields + '\n' + registry[method_start:method_end] + '\n}\n')

    # Coordinator uses TransferDispatcher's inventory, including for its
    # retry watchdog / holding queue. URLSessionDelegate also queries it.
    assert 'UrlSessionDelegate.urlSession?.allTasks' not in dispatcher
    assert 'UrlSessionDelegate.urlSession?.allTasks' not in delegate
    helper_source = (temp / relative / 'AnimeWitcherDownloadSessions.swift').read_text()
    swift = temp / 'checks.swift'
    swift.write_text(FAKES + helper_source.replace('import Foundation', '') + '\n' +
                     selection + registry_code +
                     'func cleanUploader(for task: URLSessionTask, in session: URLSession) {\n' +
                     cleanup + '\n}\n' + CHECKS)
    executable = temp / 'checks'
    subprocess.run(['swiftc', '-parse-as-library', str(swift), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
