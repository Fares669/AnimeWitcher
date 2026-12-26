import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_v2/download_file_planner_v2.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void _require(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

/// The adapter has delivered headers, but the body can still be active.
/// Exercise Dio's actual response handling instead of supplying a public
/// stream directly through an interceptor.
final class _PendingRangeAdapter implements HttpClientAdapter {
  _PendingRangeAdapter(this.status, this.rangeHeaders);

  final int status;
  final List<String> rangeHeaders;
  final calls = <RequestOptions>[];
  final canceled = Completer<void>();
  late final _body = StreamController<Uint8List>(onCancel: canceled.complete);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    if (options.method == 'HEAD') {
      return ResponseBody.fromBytes(
        const [],
        200,
        headers: const {
          'content-length': ['200'],
          'content-type': ['video/mp4'],
          'accept-ranges': ['bytes'],
          'content-disposition': ['attachment; filename=head.mp4'],
        },
      );
    }
    return ResponseBody(
      _body.stream,
      status,
      headers: {
        'content-length': ['300'],
        'content-type': ['video/webm'],
        if (rangeHeaders.isNotEmpty) 'content-range': rangeHeaders,
        'content-disposition': ['attachment; filename=range.mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) => unawaited(_body.close());
}

const cases = [
  ('ignored Range', 200, <String>[], 200, 'range.mp4', false),
  ('rejected response', 403, <String>[], 200, 'head.mp4', true),
  ('accepted Range', 206, ['bytes 0-0/300'], 300, 'range.mp4', true),
  (
    'malformed Range',
    206,
    ['bytes 0-0/300', 'bytes 0-0/400'],
    200,
    'head.mp4',
    true,
  ),
];

Future<void> exercise(
  int status,
  List<String> headers,
  int size,
  String filename,
  bool ranges,
) async {
  final adapter = _PendingRangeAdapter(status, headers);
  final dio = Dio()..httpClientAdapter = adapter;
  try {
    final metadata = await probeDownloadSourceV2(
      dio,
      'https://local-fixture.test/video',
      headers: const {'Cookie': 'fixture_session=local-only'},
    );

    _require(
      adapter.calls.map((options) => options.method).join(',') == 'HEAD,GET',
      'Probe request order changed',
    );
    for (final options in adapter.calls) {
      _require(
        options.headers['Accept-Encoding'] == 'identity',
        'Identity encoding changed',
      );
      _require(
        options.headers['Cookie'] == 'fixture_session=local-only',
        'Forwarded cookie changed',
      );
      _require(
        options.headers['Range'] ==
            (options.method == 'GET' ? 'bytes=0-0' : null),
        'Probe range changed',
      );
    }
    _require(metadata?.size == size, 'Wrong size: ${metadata?.size}');
    _require(
      metadata?.filename == filename,
      'Wrong filename: ${metadata?.filename}',
    );
    _require(
      metadata?.mimeType == 'video/mp4',
      'Wrong MIME: ${metadata?.mimeType}',
    );
    _require(
      metadata?.supportsRanges == ranges,
      'Wrong range capability: ${metadata?.supportsRanges}',
    );
    // Let cancellation microtasks run; assert before closing the adapter, with
    // no elapsed-time or socket-scheduling assumption in this regression.
    await Future<void>.delayed(Duration.zero);
    _require(
      adapter.canceled.isCompleted,
      'Probe raw response remained active',
    );
  } finally {
    dio.close(force: true);
  }
}

void main() {
  for (final (label, status, headers, size, filename, ranges) in cases) {
    test(
      '$label ends the underlying response without changing metadata',
      () => exercise(status, headers, size, filename, ranges),
    );
  }
}
