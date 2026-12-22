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
    var emptyLegacyRangeInventory = false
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

  /// Fresh immutable episode range handoff while Dart is suspended. Submit
  /// through the package's usual dispatcher, allowing its native TaskStore,
  /// pause/resume state, events and platform session to remain authoritative.
  public static func enqueueImmutableRange(taskJSON: String, expectedTaskId: String) async -> Bool {
    guard !expectedTaskId.isEmpty, !expectedTaskId.utf8.contains(0),
          let task = taskFrom(jsonString: taskJSON), task.taskId == expectedTaskId,
          task.taskType == "DownloadTask", task.group == "animewitcher_parts",
          task.httpRequestMethod.caseInsensitiveCompare("GET") == .orderedSame,
          task.post?.isEmpty ?? true,
          task.retriesRemaining == 0 else { return false }
    return await TaskCoordinator.shared.animeWitcherEnqueueAbsentRange(task: task, taskJSON: taskJSON)
  }

  /// A paused/failed-resumable package row has no active writer. Do not lose
  /// its resume state: Dart still chooses package resume vs verified restart.
  public static func permitsForegroundRangeClaim(taskId: String) -> Bool {
    if let row = TaskStore.shared.getTask(taskId: taskId) {
      return row.state == .paused || row.state == .failedResumable
    }
    return TaskStore.shared.animeWitcherHasNoTask(taskId: taskId)
  }

  /// Only upgraded installs can have raw app-created episode tasks. A normal
  /// package inventory can omit canceling legacy executions and legacy tasks
  /// shadowed by a migrated row. Count the physical writer independently until
  /// the daemon confirms none survive; this binary never starts another one.
  public static func legacyRangeWriterIds() async -> Set<String>? {
    if hasEmptyLegacyRangeInventory() { return [] }
    UrlSessionDelegate.createUrlSession()
    guard let session = UrlSessionDelegate.urlSession else { return nil }
    let tasks = await session.allTasks
    let ids = Set(tasks.compactMap { urlTask -> String? in
      guard urlTask.state != .completed,
            case let .legacyTask(task, _)? = TaskDescriptionCodec.parse(urlTask.taskDescription),
            task.group == "animewitcher_parts", task.taskId.hasPrefix("aw_v2_")
      else { return nil }
      return task.taskId
    })
    if ids.isEmpty { noteEmptyLegacyRangeInventory() }
    return ids
  }

  private static func hasEmptyLegacyRangeInventory() -> Bool {
    state.lock.lock()
    defer { state.lock.unlock() }
    return state.emptyLegacyRangeInventory
  }

  private static func noteEmptyLegacyRangeInventory() {
    state.lock.lock()
    defer { state.lock.unlock() }
    state.emptyLegacyRangeInventory = true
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

extension TaskCoordinator {
  fileprivate func animeWitcherEnqueueAbsentRange(task: Task, taskJSON: String) async -> Bool {
    // Refuse to replace any package row, including a resumable checkpoint.
    // The runner's dispatch claim prevents a competing Dart range submission
    // while enqueue awaits. Its per-parent governor has already reserved a
    // slot, so a separate native HoldingQueue must not mask this admission.
    guard taskStore.animeWitcherHasNoTask(taskId: task.taskId) else { return false }
    return await enqueue(
      taskJsonString: taskJSON, decodedTask: task, notificationConfigJsonString: nil,
      bypassHoldingQueue: true
    )
  }
}
