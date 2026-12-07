import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as gen;
import 'package:media_kit/media_kit.dart';
// The vendored media_kit library owns this exact dlopen choice (environment
// override included). Never reopen a possibly different libmpv.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';

import 'mpv_pass_evidence.dart';

/// The pinned media_kit GL render context does not set ADVANCED_CONTROL, so
/// vo-passes is unavailable. Use a *separate weak client* briefly at opt-in
/// time, not the player's normal event queue. Native event reads, filtering
/// and disposal are off the UI isolate; no log content is saved or returned.
class Anime4kMpvTrace {
  Anime4kMpvTrace._();
  final _ready = Completer<void>();
  final _result = Completer<bool>();
  final _port = ReceivePort();
  SendPort? _control;
  bool _cancelled = false;

  Future<bool> get result => _result.future;
  void cancel() {
    _cancelled = true;
    _control?.send(false);
  }

  static Future<Anime4kMpvTrace?> startClassic(
    NativePlayer player,
    String label,
    Duration limit,
  ) async {
    if (player.disposed || player.ctx == nullptr) return null;
    final w = player.mpv.mpv_create_weak_client(player.ctx, nullptr);
    if (w == nullptr) return null;
    final s = Anime4kMpvTrace._();
    s._port.listen((value) {
      if (value is SendPort) {
        s._control = value;
        if (!s._ready.isCompleted) s._ready.complete();
        if (s._cancelled) value.send(false);
      } else {
        // If the worker could not reopen this exact library, no native call
        // was made there. The creating isolate still owns the weak handle.
        if (value == 'unopened') player.mpv.mpv_destroy(w);
        if (!s._ready.isCompleted) s._ready.complete();
        if (!s._result.isCompleted) s._result.complete(value == true);
        s._port.close();
      }
    });
    try {
      await Isolate.spawn(
        _collectTrace,
        (
          lib: NativeLibrary.path,
          address: w.address,
          label: label,
          reply: s._port.sendPort,
          limit: limit.inMilliseconds,
        ),
        debugName: 'Anime4K mpv diagnostics',
        onExit: s._port.sendPort,
        onError: s._port.sendPort,
      );
    } catch (_) {
      player.mpv.mpv_destroy(w);
      s._port.close();
      return null;
    }
    try {
      await s._ready.future.timeout(limit);
    } on TimeoutException {
      s.cancel();
      return null;
    }
    return s._control != null && !s._result.isCompleted ? s : null;
  }
}

typedef _Args = ({
  String lib,
  int address,
  String label,
  SendPort reply,
  int limit,
});

Future<void> _collectTrace(_Args a) async {
  late final gen.MPV api;
  try {
    api = gen.MPV(DynamicLibrary.open(a.lib));
  } catch (_) {
    a.reply.send('unopened');
    return;
  }
  final handle = Pointer<gen.mpv_handle>.fromAddress(a.address);
  final stop = ReceivePort();
  var cancelled = false;
  var ok = false;
  stop.listen((_) => cancelled = true);
  try {
    final trace = 'trace'.toNativeUtf8();
    try {
      if (api.mpv_request_log_messages(handle, trace.cast()) < 0) return;
    } finally {
      malloc.free(trace);
    }
    a.reply.send(stop.sendPort);
    final timer = Stopwatch()..start();
    final proof = MpvPassEvidence.forClassicShader(a.label);
    while (!cancelled && timer.elapsedMilliseconds < a.limit) {
      for (var n = 0; n < 256; n++) {
        final e = api.mpv_wait_event(handle, 0).ref;
        if (e.event_id == gen.mpv_event_id.MPV_EVENT_NONE) break;
        if (e.event_id == gen.mpv_event_id.MPV_EVENT_SHUTDOWN ||
            e.event_id == gen.mpv_event_id.MPV_EVENT_QUEUE_OVERFLOW) {
          return;
        }
        if (e.event_id != gen.mpv_event_id.MPV_EVENT_LOG_MESSAGE) continue;
        final msg = e.data.cast<gen.mpv_event_log_message>().ref;
        final lvl = msg.log_level;
        if (lvl > 20 && lvl != 70 && lvl != 30) continue;
        final prefix = msg.prefix.cast<Utf8>().toDartString();
        if (prefix == 'overflow') return;
        if (!MpvPassEvidence.isRenderer(prefix)) continue;
        if (lvl > 0 && lvl <= 20) return;
        if (lvl != 70) continue;
        // Don't copy shader dumps, URLs or unrelated debug output.
        final b = msg.text.cast<Uint8>();
        if (b[0] != 112 /* p */ ) continue;
        proof.record(
          prefix: prefix,
          level: lvl,
          line: msg.text.cast<Utf8>().toDartString(),
        );
      }
      if (proof.accepted) {
        ok = true;
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
  } catch (_) {
    // Includes an unavailable optional ABI and malformed native log text.
    ok = false;
  } finally {
    stop.close();
    api.mpv_destroy(handle);
    a.reply.send(ok);
  }
}
