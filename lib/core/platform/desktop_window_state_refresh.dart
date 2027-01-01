import 'dart:async';

typedef DesktopWindowState = ({bool maximized, bool fullScreen});

/// Coalesces desktop title-bar window events before querying native state.
///
/// The first request in a burst waits for the OS transition to settle. Later
/// requests in that window share its read, without continually postponing it.
/// Native reads are serialized; an event arriving during a read schedules a
/// trailing refresh and prevents the outdated result from being published.
final class DesktopWindowStateRefresh {
  DesktopWindowStateRefresh({
    required Future<bool> Function() readMaximized,
    required Future<bool> Function() readFullScreen,
    required void Function(DesktopWindowState) onChanged,
    void Function(Object error, StackTrace stackTrace)? onError,
  }) : _readMaximized = readMaximized,
       _readFullScreen = readFullScreen,
       _onChanged = onChanged,
       _onError = onError;

  static const settleDelay = Duration(milliseconds: 150);

  final Future<bool> Function() _readMaximized;
  final Future<bool> Function() _readFullScreen;
  final void Function(DesktopWindowState) _onChanged;
  final void Function(Object error, StackTrace stackTrace)? _onError;

  Timer? _timer;
  int _generation = 0;
  DesktopWindowState? _lastPublished;
  bool _ready = false;
  bool _reading = false;
  bool _disposed = false;

  void request() {
    if (_disposed) return;
    _generation++;
    _timer ??= Timer(settleDelay, () {
      _timer = null;
      _ready = true;
      _drain();
    });
  }

  void _drain() {
    if (_disposed || _reading || !_ready) return;
    _ready = false;
    _reading = true;
    unawaited(_read(_generation));
  }

  Future<void> _read(int generation) async {
    try {
      final maximized = await _readMaximized();
      if (_disposed) return;
      final fullScreen = await _readFullScreen();
      if (_disposed || generation != _generation) return;
      final next = (maximized: maximized, fullScreen: fullScreen);
      if (next == _lastPublished) return;
      _onChanged(next);
      _lastPublished = next;
    } catch (error, stackTrace) {
      if (!_disposed) _onError?.call(error, stackTrace);
    } finally {
      _reading = false;
      _drain();
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _ready = false;
  }
}
