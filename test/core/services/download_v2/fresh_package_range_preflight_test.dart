import 'dart:io';

import 'package:animewitcher/core/network/http_defaults.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late List<(String, String?, String?, String?)> calls;
  DownloadTaskSpecV2 spec(
    String scenario, {
    int width = 32,
    Map<String, String> headers = const {},
  }) => DownloadTaskSpecV2(
    taskId: 'preflight',
    url: 'http://127.0.0.1:${server.port}/$scenario',
    destinationPath: '/app/out.bin',
    headers: headers,
    allowPause: true,
    retries: 2,
    parallelChunks: width,
    expectedBytes: 400,
  );
  setUp(() async {
    calls = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final s = req.uri.path.substring(1);
      calls.add((
        req.method,
        req.headers.value('range'),
        req.headers.value('accept-encoding'),
        req.headers.value('user-agent'),
      ));
      final res = req.response..statusCode = s == 'ignored' ? 200 : 206;
      if (s == 'date') {
        res.headers.set('Last-Modified', 'Tue, 01 Jul 2025 12:30:00 GMT');
        res.headers.set('Date', 'Tue, 01 Jul 2025 14:00:00 GMT');
      } else if (s != 'missing') {
        res.headers.set('etag', s == 'weak' ? 'W/"abc"' : '"abc"');
      }
      res.headers.set(
        'Content-Range',
        s == 'wrong'
            ? 'bytes 1-1/400'
            : s == 'size'
            ? 'bytes 0-0/403'
            : 'bytes 0-0/400',
      );
      if (s == 'encoded') res.headers.set('content-encoding', 'gzip');
      if (s != 'empty') res.add(s == 'overlong' ? [3, 5] : [3]);
      await res.close();
    });
  });
  tearDown(() => server.close(force: true));
  for (final w in [1, 2, 4, 8, 16, 32]) {
    test(
      'fresh $w exact representation retains selected connections',
      () async {
        final a = spec('ok', width: w, headers: {'X-Cdn-Token': 'synthetic'});
        final b = await prepareFreshPackageRangeSpecV2(a);
        expect(b.parallelChunks, w);
        expect(b.expectedBytes, 400);
        expect(b.headers['X-Cdn-Token'], 'synthetic');
        if (w == 1) {
          expect(calls, isEmpty);
          expect(identical(a, b), isTrue);
        } else {
          expect(calls, [
            ('GET', 'bytes=0-0', 'identity', kDefaultBrowserUserAgent),
          ]);
          expect(b.headers['If-Match'], '"abc"');
          expect(b.headers['Accept-Encoding'], 'identity');
        }
      },
    );
  }
  for (final mode in ['weak', 'missing', 'date']) {
    test(
      'fresh source $mode retains selected connections without invalid If-Match when strong ETag is optional',
      () async {
        final a = spec(
          mode,
          width: 16,
          headers: {'Authorization': 'synthetic', 'User-Agent': 'CustomUA/1.0'},
        );
        final b = await prepareFreshPackageRangeSpecV2(
          a,
          requireStrongETag: false,
        );
        expect(b.parallelChunks, 16);
        expect(b.expectedBytes, 400);
        expect(b.headers['Authorization'], 'synthetic');
        expect(b.headers['User-Agent'], 'CustomUA/1.0');
        expect(b.headers['Accept-Encoding'], 'identity');
        expect(
          b.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('if-match')),
        );
        expect(calls, [('GET', 'bytes=0-0', 'identity', 'CustomUA/1.0')]);
      },
    );
    test(
      'fresh source $mode uses a whole file when Android requires a strong ETag',
      () async {
        final a = spec(
          mode,
          width: 16,
          headers: {'Authorization': 'synthetic', 'User-Agent': 'CustomUA/1.0'},
        );
        final b = await prepareFreshPackageRangeSpecV2(
          a,
          requireStrongETag: true,
        );
        expect(b.parallelChunks, 1);
        expect(b.headers, a.headers);
        expect(b.taskId, a.taskId);
        expect(b.destinationPath, a.destinationPath);
        expect(calls, [('GET', 'bytes=0-0', 'identity', 'CustomUA/1.0')]);
      },
    );
  }
  for (final mode in [
    'ignored',
    'wrong',
    'empty',
    'overlong',
    'size',
    'encoded',
  ]) {
    test(
      'fresh source $mode uses a whole file without changing user headers',
      () async {
        final a = spec(mode, headers: {'Authorization': 'synthetic'});
        final b = await prepareFreshPackageRangeSpecV2(a);
        expect(b.parallelChunks, 1);
        expect(b.headers, a.headers);
        expect(b.taskId, a.taskId);
        expect(b.destinationPath, a.destinationPath);
        expect(calls, hasLength(1));
      },
    );
  }
  test(
    'existing caller conditions are never replaced by a new entity tag',
    () async {
      for (final h in [
        {'if-MATCH': '"other"'},
        {'Range': 'bytes=70-90'},
        {'If-None-Match': '*'},
      ]) {
        final next = await prepareFreshPackageRangeSpecV2(
          spec('ok', headers: h),
        );
        expect(next.parallelChunks, 1);
        expect(next.headers, h);
      }
      expect(calls, isEmpty);
    },
  );
}
