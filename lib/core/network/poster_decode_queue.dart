import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// Bounds first-frame work, not image quality or the decoded image cache.
///
/// Large static images may temporarily keep their full-size native upload
/// buffers alive even when their final decoded target is a small thumbnail.
class PosterDecodeQueue {
  PosterDecodeQueue({this.concurrency = 4}) {
    if (concurrency < 1) throw ArgumentError.value(concurrency, 'concurrency');
  }

  static final shared = PosterDecodeQueue();
  final int concurrency;
  final Queue<_DecodePermit> _waiting = Queue<_DecodePermit>();
  int _active = 0;

  @visibleForTesting
  int get activeCount => _active;
  @visibleForTesting
  int get queuedCount => _waiting.length;

  bool _tryImmediateSlot() {
    if (_active >= concurrency) return false;
    _active++;
    return true;
  }

  _DecodePermit _waitForSlot() {
    final permit = _DecodePermit(this);
    _waiting.add(permit);
    return permit;
  }

  void _releaseSlot() {
    _active--;
    if (_waiting.isEmpty) return;
    final next = _waiting.removeFirst();
    // Reserve the transferred slot before completing the future. A newcomer
    // must not overtake this waiter or oversubscribe the native decode limit.
    _active++;
    next._state = _PermitState.reserved;
    next._ready.complete();
  }
}

enum _PermitState { waiting, reserved, running, released }

class _DecodePermit {
  _DecodePermit(this.queue);
  final PosterDecodeQueue queue;
  _PermitState _state = _PermitState.waiting;
  final _ready = Completer<void>();
  Future<void> get ready => _ready.future;

  void start() {
    if (_state != _PermitState.reserved) {
      throw StateError('Poster codec was disposed before decoding started.');
    }
    _state = _PermitState.running;
  }

  void cancelBeforeStart() {
    if (_state == _PermitState.waiting) {
      queue._waiting.remove(this);
      _state = _PermitState.released;
      _ready.completeError(
        StateError('Poster codec was disposed while waiting to decode.'),
      );
    } else if (_state == _PermitState.reserved) {
      release();
    }
    // An already-started native request retains its slot until it settles.
  }

  void release() {
    if (_state == _PermitState.released) return;
    assert(_state != _PermitState.waiting);
    _state = _PermitState.released;
    queue._releaseSlot();
  }
}

/// A static codec adapter that preserves one owned frame per requested call.
///
/// It does not deduplicate FrameInfo futures, retain decoded frames, or cancel
/// work merely because a widget has scrolled away. ImageCache can still own
/// that work. Animated codecs are returned unchanged by [wrap].
class PosterDecodeCodec implements ui.Codec {
  PosterDecodeCodec._(this._delegate, this._queue);

  static ui.Codec wrap(ui.Codec codec, {PosterDecodeQueue? queue}) =>
      codec.frameCount == 1
      ? PosterDecodeCodec._(codec, queue ?? PosterDecodeQueue.shared)
      : codec;

  final ui.Codec _delegate;
  final PosterDecodeQueue _queue;
  // Flutter normally requests one static frame per codec. Store its
  // permit directly and allocate a set only for overlapping first requests.
  _DecodePermit? _pending;
  Set<_DecodePermit>? _alsoPending;
  bool _firstFrameCompleted = false;
  bool _disposed = false;

  @override
  int get frameCount => _delegate.frameCount;
  @override
  int get repetitionCount => _delegate.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    if (_disposed) {
      return Future<ui.FrameInfo>.error(
        StateError('Poster codec is disposed.'),
      );
    }
    if (_firstFrameCompleted) return _delegate.getNextFrame();
    // An immediate native call starts on this stack, so it cannot need a
    // cancellable waiter. Waiters still reserve and transfer slots FIFO.
    if (_queue._tryImmediateSlot()) return _runFirstFrameNow();
    final permit = _queue._waitForSlot();
    if (_pending == null && (_alsoPending?.isEmpty ?? true)) {
      _pending = permit;
    } else {
      (_alsoPending ??= <_DecodePermit>{}).add(permit);
    }
    return _firstFrame(permit);
  }

  Future<ui.FrameInfo> _runFirstFrameNow() async {
    try {
      final frame = await _delegate.getNextFrame();
      _firstFrameCompleted = true;
      return frame;
    } finally {
      _queue._releaseSlot();
    }
  }

  Future<ui.FrameInfo> _firstFrame(_DecodePermit permit) async {
    try {
      await permit.ready;
      permit.start();
      final frame = await _delegate.getNextFrame();
      _firstFrameCompleted = true;
      return frame;
    } finally {
      if (identical(_pending, permit)) {
        _pending = null;
      } else {
        _alsoPending!.remove(permit);
      }
      permit.release();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pending?.cancelBeforeStart();
    final overlaps = _alsoPending;
    if (overlaps != null) {
      for (final permit in overlaps.toList(growable: false)) {
        permit.cancelBeforeStart();
      }
    }
    // Native Codec protects already-started callbacks independently of its
    // Dart wrapper. Preserve immediate disposal and caller-owned frame results.
    _delegate.dispose();
  }
}
