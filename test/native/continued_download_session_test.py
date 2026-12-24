"""Run patched production session selection with fake Foundation transport boundaries.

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
  enum State { case running, completed, canceling }; var state: State = .running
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
  func getAllTasks(completionHandler: @escaping ([URLSessionTask])->Void) { completionHandler(tasks) }
  var allTasks: [URLSessionTask] { get async { tasks } }
  func downloadTask(with request: String) -> URLSessionTask { URLSessionTask(session: self) }
  func downloadTask(withResumeData data: Data) -> URLSessionTask { URLSessionTask(session: self) }
}
enum UrlSessionDelegate {
  static let instance = NSObject()
  static var urlSession: URLSession? = {
    let config = URLSessionConfiguration()
    config.identifier = "background"
    return URLSession(configuration: config, delegate: instance, delegateQueue: nil)
  }()
}
struct PageTask { var taskId: String }
struct TestResolvedTask {
  let task: PageTask
  let generation: Int64?
  let isSentinel: Bool
}
enum TaskDescriptionCodec {
  enum Description {
    case v2(String, Int64, Bool)
    case legacySentinel(String)
    case legacyTask(PageTask, String?)
  }
  static func parse(_ description: String?) -> Description? {
    switch description {
    case "current": return .v2("episode", 7, false)
    case "stale": return .v2("episode", 6, false)
    case "wrong-id": return .v2("wrong", 7, false)
    case "sentinel": return .v2("episode", 7, true)
    case "legacy": return .legacyTask(PageTask(taskId: "episode"), nil)
    default: return nil
    }
  }
  static func resolve(urlSessionTask task: URLSessionTask) -> TestResolvedTask? {
    guard parse(task.taskDescription) != nil else { return nil }
    return TestResolvedTask(task: PageTask(taskId: "episode"), generation: 7, isSentinel: false)
  }
}
func jsonStringFor(task: PageTask) -> String? { task.taskId }
final class TaskStore {
  static let shared = TaskStore()
  var rows: [String]? = []
  func animeWitcherCapacityRows() -> [(String,Int64,String,Bool)]? { rows?.map { ($0,1,"{}",false) } }
  var availableAndNoTask = true
  func animeWitcherHasNoTask(taskId: String) -> Bool { availableAndNoTask }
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

    let actual = URLSessionTask(), otherExecution = URLSessionTask()
    let tag = #"{"parentTaskId":"aw_v2_x","attemptGeneration":2,"awCapacityClaimId":"original"}"#
    AnimeWitcherDownloadSessions.bindCapacity(actual,id:"aw_v2_x.part.1",metadata:tag,generation:7)
    precondition(AnimeWitcherDownloadSessions.capacityBinding(actual)?.token == "original" &&
      AnimeWitcherDownloadSessions.capacityBinding(actual)?.generation == 7 &&
      AnimeWitcherDownloadSessions.capacityBinding(otherExecution) == nil)
    let candidate: Set<String> = ["episode", "Q", "absent"]
    var proof: Set<String>?
    backgroundTask.taskDescription = "stale"; backgroundTask.state = .canceling
    TaskStore.shared.rows = ["Q"]
    AnimeWitcherDownloadSessions.checkedInactiveCapacityIds(candidate) { proof = $0 }
    precondition(proof == ["absent"], "canceling compact daemon and pending database row are not absent")
    TaskStore.shared.rows = nil
    AnimeWitcherDownloadSessions.checkedInactiveCapacityIds(candidate) { proof = $0 }
    precondition(proof == nil, "failed DB read is not proof of absence")
    TaskStore.shared.rows = []; backgroundTask.taskDescription = "unreadable"
    AnimeWitcherDownloadSessions.checkedInactiveCapacityIds(candidate) { proof = $0 }
    precondition(proof == nil, "unresolved live daemon task denies release")
    backgroundTask.state = .completed
    AnimeWitcherDownloadSessions.checkedInactiveCapacityIds(candidate) { proof = $0 }
    precondition(proof == candidate, "no retriable DB row nor daemon execution")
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
    print("PASS: lease-bound selection, stale expiry, config, inventory, upload ID safety, expiry fallback")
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
    # Use a real SQLite database and the exact installed Swift DB method. A read
    # of nil/closed/damaged storage is a failure, not an empty active inventory.
    db_method = (temp / relative / 'TaskStore.swift').read_text()
    db_method = db_method[db_method.index('    func animeWitcherCapacityRows('):]
    db_method = db_method[:db_method.index('\n    }') + 6]
    sql = temp / 'sqlmod'; sql.mkdir()
    (sql / 'shim.h').write_text('#include <sqlite3.h>\n')
    (sql / 'module.modulemap').write_text('module AWCapacitySQLite [system] { header "shim.h" link "sqlite3" export * }\n')
    dbswift = temp / 'db.swift'
    dbswift.write_text('''import Foundation
import AWCapacitySQLite
private let taskStoreSqliteTransient = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
enum TaskState:String { case running; case paused; case failedResumable = "failed_resumable" }
final class NativeStore {
  var db: OpaquePointer?
  func withDatabase<T>(_ body:(OpaquePointer?)->T)->T { body(db) }
}
final class TaskStore {
  let nativeStore = NativeStore()
''' + db_method + '''
}
let store = TaskStore()
precondition(store.animeWitcherCapacityRows() == nil)
precondition(sqlite3_open(":memory:",&store.nativeStore.db) == SQLITE_OK)
let db = store.nativeStore.db!
precondition(store.animeWitcherCapacityRows() == nil)
func exec(_ sql:String){ precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK) }
exec("CREATE TABLE tasks(task_id TEXT NOT NULL, task_group TEXT NOT NULL, state TEXT NOT NULL, generation INTEGER NOT NULL, task_json TEXT NOT NULL)")
precondition(store.animeWitcherCapacityRows()?.isEmpty == true)
for (i, state) in ["dependent","scheduled","queued","running","retrying","paused","failed_resumable","unknown"].enumerated() {
  exec("INSERT INTO tasks VALUES('id-\\(i)','animewitcher_parts','\\(state)',9,'{}')")
}
exec("INSERT INTO tasks VALUES('other','other_group','running',3,'{}')")
precondition(Set(store.animeWitcherCapacityRows()!.map { $0.0 }) == Set(["id-0","id-1","id-2","id-3","id-4","id-7"]))
exec("DROP TABLE tasks"); precondition(store.animeWitcherCapacityRows() == nil)
precondition(sqlite3_close(db) == SQLITE_OK)
print("PASS: actual SQLite holding/retry/unknown rows retained; missing DB/table fails closed")
''')
    sqlflags = []
    if os.environ.get('AW_SQLITE_INCLUDE'):
        sqlflags += ['-Xcc', '-I' + os.environ['AW_SQLITE_INCLUDE']]
    if os.environ.get('AW_SQLITE_LIB'):
        sqlflags += ['-L', os.environ['AW_SQLITE_LIB']]
    subprocess.run(['swiftc', '-I', str(sql), *sqlflags, str(dbswift), '-o', str(temp / 'dbcheck')],check=True)
    subprocess.run([str(temp / 'dbcheck')],check=True)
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
