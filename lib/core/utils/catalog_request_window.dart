import 'dart:async';

/// Bounds one catalogue surface's wait without taking ownership of a shared
/// transport. Replacing a title or leaving the route releases the caller and
/// its deadline immediately. Callers still check their generation before
/// updating the screen, and may cancel a transport they exclusively own.
final class CatalogRequestWindow {
  void Function()? _release;

  void cancel() {
    final release = _release;
    _release = null;
    release?.call();
  }

  Future<T> run<T>(Future<T> Function() read) async {
    cancel();
    final stopped = Completer<T>();
    final timer = Timer(const Duration(seconds: 30), () {
      stopped.completeError(TimeoutException('Catalogue request timed out.'));
    });

    void release() {
      timer.cancel();
      if (!stopped.isCompleted) {
        stopped.completeError(StateError('Catalogue request superseded.'));
      }
    }

    _release = release;
    try {
      // Future.any observes both completions, even a late provider error after
      // the user has already retried. Future.sync also handles a sync throw.
      return await Future.any<T>([stopped.future, Future<T>.sync(read)]);
    } finally {
      timer.cancel();
      if (identical(_release, release)) _release = null;
    }
  }
}
