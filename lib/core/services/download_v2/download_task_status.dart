/// App-owned download task lifecycle status, decoupled from any transport engine.
enum TaskStatus {
  /// Task is enqueued and waiting to start.
  enqueued,

  /// Task is actively transferring.
  running,

  /// Task has completed successfully (final state).
  complete,

  /// Task failed because the URL was not found (HTTP 404; final state).
  notFound,

  /// Task failed due to an error (final state).
  failed,

  /// Task was canceled by the user or system (final state).
  canceled,

  /// Task failed and is waiting to retry.
  waitingToRetry,

  /// Task is paused and may be able to resume.
  paused;

  /// True if this state is final and no further state transitions are expected.
  bool get isFinalState => switch (this) {
    complete || notFound || failed || canceled => true,
    enqueued || running || waitingToRetry || paused => false,
  };
}
