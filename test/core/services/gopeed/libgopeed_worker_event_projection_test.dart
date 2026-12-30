import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:animewitcher/core/services/gopeed/gopeed_models.dart';
import 'package:animewitcher/core/services/gopeed/libgopeed_worker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// Exercise the shipped worker, native listener callback, matching C ABI,
// SendPort and receive-side stream. This host-only library never starts a
// download or contacts a server. Each emitted C string must be freed by Dart.
const _fixtureSource = r'''
#include <stdint.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct Start_return {
  long long r0;
  char *r1;
};

static _Atomic uint64_t emitted = 0;
static _Atomic uint64_t freed = 0;
static _Atomic uint64_t mask_seen = 0;
static _Atomic uint64_t unsubscribe_count = 0;
static _Atomic uint64_t stop_count = 0;
static _Atomic uintptr_t active_callback = 0;

static char *copy_string(const char *source) {
  size_t length = strlen(source) + 1;
  char *copy = malloc(length);
  if (copy == NULL) abort();
  memcpy(copy, source, length);
  return copy;
}

static void emit(void (*callback)(char *), const char *payload) {
  emitted++;
  callback(copy_string(payload));
}

struct Start_return Start(char *cfg) {
  if (cfg == NULL || strlen(cfg) == 0) abort();
  return (struct Start_return){12345, NULL};
}

void Stop(void) {
  stop_count++;
}

void FreeCString(char *value) {
  if (value == NULL) abort();
  freed++;
  free(value);
}

void SubscribeTaskEvents(uint64_t mask, uintptr_t callback_address) {
  mask_seen = mask;
  active_callback = callback_address;
  if (mask == 0) {
    if (callback_address != 0) abort();
    unsubscribe_count++;
    return;
  }
  if (callback_address == 0) abort();
  void (*callback)(char *) = (void (*)(char *))callback_address;

  // Null pointers, invalid JSON and non-map payloads must not deliver.
  callback(NULL);
  emit(callback, "{");
  emit(callback, "[]");
  // This map's strict cast fails in the receiving Dart isolate, preserving
  // the legacy error path rather than silently dropping the receiver error.
  emit(callback, "{\"type\":42,\"taskId\":\"wrong-type\"}");

  const char *types[] = {
    "task.start", "task.progress", "task.pause",
    "task.done", "task.error", "task.delete"
  };
  for (int i = 0; i < 128; i++) {
    if (i < 20) {
      if (i % 2 == 0) {
        emit(callback, "{\"type\":\"unknown\",\"taskId\":\"unknown\"}");
      } else {
        emit(callback, "{\"type\":\"task.progress\",\"taskId\":\"\"}");
      }
    }
    char payload[512];
    int filled = i % 2 == 0;
    int length = snprintf(
        payload, sizeof(payload),
        "{\"type\":\"%s\",\"taskId\":\"fixture-%d\",\"name\":\"%s\","
        "\"displayName\":\"%s\",\"groupId\":\"%s\",\"groupName\":\"%s\","
        "\"groupTotal\":%s,\"error\":\"%s\"}",
        types[i % 6], i, filled ? "حلقة" : "",
        filled ? "display" : "", filled ? "group" : "",
        filled ? "chapter" : "", filled ? "12.5" : "0",
        i % 6 == 4 ? "fixture failure" : "");
    if (length <= 0 || (size_t)length >= sizeof(payload)) abort();
    emit(callback, payload);
  }
}

void InvokeAsync(char *method, char *path, char *query, char *body,
                 uint64_t request_id, uintptr_t callback_address) {
  void (*callback)(uint64_t, int32_t, char *) =
      (void (*)(uint64_t, int32_t, char *))callback_address;
  char payload[256];
  int success = strcmp(method, "GET") == 0 &&
                strcmp(path, "/fixture") == 0 &&
                strcmp(query, "value=1") == 0 &&
                strcmp(body, "") == 0;
  int length = snprintf(
      payload, sizeof(payload),
      "{\"emitted\":%llu,\"freed\":%llu,\"mask\":%llu,"
      "\"unsubscribes\":%llu,\"requestId\":%llu}",
      (unsigned long long)emitted, (unsigned long long)freed,
      (unsigned long long)mask_seen, (unsigned long long)unsubscribe_count,
      (unsigned long long)request_id);
  if (length <= 0 || (size_t)length >= sizeof(payload)) abort();
  callback(request_id, success, copy_string(payload));
}

uint64_t FixtureFreed(void) { return freed; }
uint64_t FixtureStopped(void) { return stop_count; }
uint64_t FixtureUnsubscribes(void) { return unsubscribe_count; }
uint64_t FixtureHasCallback(void) { return active_callback != 0; }
''';

const _wait = Duration(seconds: 8);
const _eventCount = 128;
const _allocatedEvents = _eventCount + 20 + 3;

void main() {
  test(
    'desktop native task callbacks preserve event projection and receiver errors',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aw-worker-events-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final source = await File(p.join(directory.path, 'fixture.c'))
          .writeAsString(_fixtureSource);
      final libraryPath = p.join(directory.path, 'libgopeed_fixture.so');
      final compiled = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-std=c11',
        '-Wall',
        '-Wextra',
        '-Werror',
        '-o',
        libraryPath,
        source.path,
      ]).timeout(_wait);
      expect(compiled.exitCode, 0, reason: compiled.stderr.toString());

      final native = ffi.DynamicLibrary.open(libraryPath);
      int inspect(String name) =>
          native.lookupFunction<ffi.Uint64 Function(), int Function()>(name)();
      final worker = LibgopeedWorker(libraryPath: libraryPath);
      final events = <GopeedTaskEvent>[];
      final receiverErrors = <Object>[];
      final streamErrors = <Object>[];
      final received = Completer<void>();
      final closed = Completer<void>();
      final subscription = worker.taskEvents.listen(
        (event) {
          events.add(event);
          if (events.length == _eventCount) received.complete();
        },
        onError: (Object error, StackTrace _) => streamErrors.add(error),
        onDone: closed.complete,
      );

      Future<Map<String, dynamic>> stats() async =>
          jsonDecode(await worker.invoke(
                'GET',
                '/fixture',
                query: 'value=1',
              ).timeout(_wait))
              as Map<String, dynamic>;

      Future<void> exercise() async {
        try {
          expect(
            await worker.start(const GopeedStartConfig()).timeout(_wait),
            12345,
          );
          await worker
              .subscribeTaskEvents(GopeedTaskEventType.all)
              .timeout(_wait);
          await received.future.timeout(_wait);
          expect(events, hasLength(_eventCount));

          // The final valid payload was decoded and every previous native
          // string freed before the worker can handle this invocation.
          expect(await stats(), {
            'emitted': _allocatedEvents,
            'freed': _allocatedEvents,
            'mask': GopeedTaskEventType.all.mask,
            'unsubscribes': 0,
            'requestId': 3,
          });
          const types = [
            GopeedTaskEventType.start,
            GopeedTaskEventType.progress,
            GopeedTaskEventType.pause,
            GopeedTaskEventType.done,
            GopeedTaskEventType.error,
            GopeedTaskEventType.delete,
          ];
          for (var i = 0; i < _eventCount; i++) {
            final event = events[i];
            final filled = i.isEven;
            expect(
              (
                event.type,
                event.taskId,
                event.name,
                event.displayName,
                event.groupId,
                event.groupName,
                event.groupTotal,
                event.error,
              ),
              (
                types[i % types.length],
                'fixture-$i',
                filled ? 'حلقة' : '',
                filled ? 'display' : null,
                filled ? 'group' : null,
                filled ? 'chapter' : null,
                filled ? 12 : null,
                i % 6 == 4 ? 'fixture failure' : null,
              ),
            );
          }
          // Invalid JSON, arrays, unknown kinds and empty IDs delivered no
          // events. A strictly malformed map still raises the old main-zone
          // TypeError and does not fail the worker isolate or its stream.
          expect(receiverErrors, hasLength(1));
          expect(receiverErrors.single, isA<TypeError>());
          expect(streamErrors, isEmpty);

          await worker
              .subscribeTaskEvents(const <GopeedTaskEventType>{})
              .timeout(_wait);
          expect(await stats(), {
            'emitted': _allocatedEvents,
            'freed': _allocatedEvents + 1,
            'mask': 0,
            'unsubscribes': 1,
            'requestId': 5,
          });
          expect(inspect('FixtureHasCallback'), 0);
        } finally {
          await worker.stop().timeout(_wait);
          await closed.future.timeout(_wait);
          await subscription.cancel();
        }
        expect(events, hasLength(_eventCount));
        expect(receiverErrors, hasLength(1));
        expect(streamErrors, isEmpty);
        expect(worker.isolate, isNull);
        expect(inspect('FixtureStopped'), 1);
        expect(inspect('FixtureUnsubscribes'), 2);
        expect(inspect('FixtureHasCallback'), 0);
        expect(inspect('FixtureFreed'), _allocatedEvents + 2);
      }

      // _ensureIsolate registers ReceivePort.listen in this zone. Capture
      // the intentionally uncaught legacy receiver exception independently
      // of the test's own asynchronous result; every wait has a deadline.
      final finished = Completer<void>();
      runZonedGuarded<void>(
        () {
          unawaited(exercise().then<void>(
            (_) => finished.complete(),
            onError: (Object error, StackTrace stack) =>
                finished.completeError(error, stack),
          ));
        },
        (error, _) => receiverErrors.add(error),
      );
      await finished.future.timeout(const Duration(seconds: 30));
    },
    timeout: const Timeout(Duration(seconds: 40)),
    skip: !Platform.isLinux ? 'Host Linux C ABI fixture' : false,
  );
}
