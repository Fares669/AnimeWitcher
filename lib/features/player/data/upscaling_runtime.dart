import 'dart:async';

typedef VideoPixelSize = ({int width, int height});
typedef Anime4kViewport = ({int width, int height, bool cover});

/// Avoid races across unrelated asynchronous owners of one mpv shader slot.
/// A new intent invalidates in-flight probes immediately; the next mutation
/// starts only after the previous writer has finished *including* rollback.
class UpscalingMutations {
  Future<void>? _tail;
  int _revision = 0;
  bool get busy => _tail != null;
  void invalidate() => ++_revision;

  Future<void> run(Future<void> Function(bool Function() current) apply) {
    final revision = ++_revision;
    bool current() => revision == _revision;
    final previous = _tail;
    final op = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // A failed previous operation must not strand the off switch.
        }
      }
      if (current()) await apply(current);
    }();
    _tail = op;
    void finish() {
      if (identical(_tail, op)) _tail = null;
    }

    op.then((_) => finish(), onError: (Object _, StackTrace _) => finish());
    return op;
  }
}
