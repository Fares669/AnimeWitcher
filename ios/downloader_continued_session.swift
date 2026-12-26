import Foundation

/// URLSessionTask.taskIdentifier is unique only within a concrete session.
struct AnimeWitcherSessionTaskKey: Hashable, Sendable {
  let session: ObjectIdentifier
  let taskIdentifier: Int

  init(session: URLSession, taskIdentifier: Int) {
    self.session = ObjectIdentifier(session)
    self.taskIdentifier = taskIdentifier
  }
}

/// Copied into background_downloader by the Podfile patch. The package keeps
/// ownership of tasks, retries, files and callbacks on both sessions.
public enum AnimeWitcherDownloadSessions {
  private final class State: @unchecked Sendable {
    let lock = NSLock()
    var lease: ObjectIdentifier?
    var foreground = true
    var directSession: URLSession?
    var capacityBindings: [ObjectIdentifier: Binding] = [:]
  }
  private static let state = State()

  public static func activate(_ lease: AnyObject) {
    state.lock.lock()
    defer { state.lock.unlock() }
    state.lease = ObjectIdentifier(lease)
  }

  public static func deactivate(_ lease: AnyObject) {
    state.lock.lock()
    defer { state.lock.unlock() }
    if state.lease == ObjectIdentifier(lease) { state.lease = nil }
  }

  public static func setForeground(_ foreground: Bool) {
    state.lock.lock()
    defer { state.lock.unlock() }
    state.foreground = foreground
  }

  static func session(forTaskId taskId: String) -> URLSession {
    let background = UrlSessionDelegate.urlSession!
    state.lock.lock()
    defer { state.lock.unlock() }
    // Foreground-created background URLSession tasks survive suspension.
    // Only background-created pages use the lease-bound direct session to
    // avoid iOS scheduling those background-created requests discretionary.
    guard state.lease != nil, !state.foreground,
          taskId.range(of: #"^aw_v2_manga_[0-9a-f]{32}_g[1-9][0-9]*_p[0-9]{4,}$"#,
                       options: .regularExpression) != nil else { return background }
    if let session = state.directSession { return session }
    let original = background.configuration
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = original.timeoutIntervalForRequest
    config.timeoutIntervalForResource = original.timeoutIntervalForResource
    config.connectionProxyDictionary = original.connectionProxyDictionary
    config.httpMaximumConnectionsPerHost = original.httpMaximumConnectionsPerHost
    config.allowsCellularAccess = original.allowsCellularAccess
    config.allowsExpensiveNetworkAccess = original.allowsExpensiveNetworkAccess
    config.allowsConstrainedNetworkAccess = original.allowsConstrainedNetworkAccess
    config.waitsForConnectivity = true
    let session = URLSession(configuration: config,
      delegate: UrlSessionDelegate.instance, delegateQueue: background.delegateQueue)
    state.directSession = session
    return session
  }

  /// Resolve only a current, generation-fenced package task. Legacy task
  /// descriptions remain the consumer's separate compatibility concern.
  public static func taskJSON(for task: URLSessionTask) -> String? {
    guard case let .v2(id, generation, isSentinel)? =
      TaskDescriptionCodec.parse(task.taskDescription),
      generation > 0, !isSentinel,
      let exact = TaskDescriptionCodec.resolve(urlSessionTask: task),
      !exact.isSentinel, exact.generation == generation, exact.task.taskId == id
    else { return nil }
    return jsonStringFor(task: exact.task)
  }

  /// Preflight for the app's own claim-gated legacy native transfer. A failed
  /// SQLite read is not proof of absence. Caller still owns admission fencing.
  public static func canDispatchUnownedLegacyTask(
    description: String, expectedTaskId: String
  ) -> Bool {
    guard !expectedTaskId.isEmpty, !expectedTaskId.utf8.contains(0),
      case let .legacyTask(task, _)? = TaskDescriptionCodec.parse(description),
      task.taskId == expectedTaskId
    else { return false }
    return TaskStore.shared.animeWitcherHasNoTask(taskId: expectedTaskId)
  }

  // Capacity is not ownership: retain even a stale compact ID while the
  // concrete daemon writer is canceling. Never trust an unreadable DB as [].
  public static func capacityTaskId(_ task: URLSessionTask) -> String? {
    switch TaskDescriptionCodec.parse(task.taskDescription) {
    case let .v2(id, _, _), let .legacySentinel(id): return id
    case let .legacyTask(model, _): return model.taskId
    case nil: return nil
    }
  }

  public typealias CapacityRow = (id: String, parent: String?, attempt: Int?, token: String?, generation: Int64, running: Bool)
  private final class Binding {
    weak var task: URLSessionTask?
    let row: CapacityRow
    init(_ task: URLSessionTask, _ row: CapacityRow) { self.task = task; self.row = row }
  }

  private static func capacityRow(_ id: String, _ metadata: String?, _ gen: Int64, _ running: Bool) -> CapacityRow {
    let fields = metadata?.data(using: .utf8).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    return (id, fields?["parentTaskId"] as? String, fields?["attemptGeneration"] as? Int,
      fields?["awCapacityClaimId"] as? String, gen, running)
  }

  // A compact row is resolved dynamically by the package; capture the exact
  // immutable admission on this concrete execution instead. No credential,
  // strong task reference, persistent write, or network header is added.
  static func bindCapacity(_ task: URLSessionTask, id: String, metadata: String, generation: Int64) {
    let row = capacityRow(id, metadata, generation, true)
    guard let token = row.token, !token.isEmpty else { return }
    state.lock.lock(); defer { state.lock.unlock() }
    state.capacityBindings = state.capacityBindings.filter { $0.value.task != nil }
    state.capacityBindings[ObjectIdentifier(task)] = Binding(task, row)
  }

  public static func capacityBinding(_ task: URLSessionTask) -> CapacityRow? {
    state.lock.lock(); defer { state.lock.unlock() }
    let value = state.capacityBindings[ObjectIdentifier(task)]
    return value?.task === task ? value?.row : nil
  }

  public static func capacityRows() -> [CapacityRow]? {
    TaskStore.shared.animeWitcherCapacityRows()?.map { id, gen, text, running in
      let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
      let metadata = json?["taskId"] as? String == id ? json?["metaData"] as? String : nil
      return capacityRow(id, metadata, gen, running)
    }
  }

  public static func checkedInactiveCapacityIds(_ candidates: Set<String>, completion: @escaping (Set<String>?) -> Void) {
    // All V2 range tasks, including resumeData, use the daemon session. Direct
    // session selection is restricted to manga pages. Re-read SQLite after
    // enumeration to catch a held/scheduled/retrying task which has no wire yet.
    guard let daemon = UrlSessionDelegate.urlSession, let before = capacityRows() else { completion(nil); return }
    daemon.getAllTasks { tasks in
      guard let rows = capacityRows() else { completion(nil); return }
      var inactive = candidates.subtracting(before.map { $0.id }).subtracting(rows.map { $0.id })
      for task in tasks where task.state != .completed {
        guard let id = capacityTaskId(task) else { completion(nil); return }
        inactive.remove(id)
      }
      completion(inactive)
    }
  }

  private static func directSession() -> URLSession? {
    state.lock.lock()
    defer { state.lock.unlock() }
    return state.directSession
  }

  // Retain upstream's optional inventory shape so every guarded package read
  // can use this combined view for pause/cancel, reconciliation and admission.
  // Expiration changes NEW task selection; existing tasks stay discoverable.
  static func allTasks() async -> [URLSessionTask]? {
    let backgroundTasks = await UrlSessionDelegate.urlSession?.allTasks ?? []
    let directTasks = await directSession()?.allTasks ?? []
    return backgroundTasks + directTasks
  }
}
