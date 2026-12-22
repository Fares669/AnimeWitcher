import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_source_verification.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'packed byte verification seeks to the exact committed extent',
    () async {
      const from = 65539;
      const length = 256 * 1024 + 73;
      const to = from + length - 1;
      const total = to + 65536;
      const version = '"source-v1"';
      const renewedVersion = '"source-v2"';

      final directory = await Directory.systemTemp.createTemp('packed-verify-');
      addTearDown(() => directory.delete(recursive: true));
      final packed = File('${directory.path}/episode.part');
      final bytes = Uint8List.fromList(
        List<int>.generate(
          length,
          (index) => (index * 53 + index ~/ 249 + 7) & 255,
        ),
      );
      final output = await packed.open(mode: FileMode.write);
      try {
        await output.setPosition(from);
        await output.writeFrom(bytes);
        await output.flush();
      } finally {
        await output.close();
      }

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <(String?, String?, String?)>[];
      server.listen((request) async {
        final path = request.uri.path;
        requests.add((
          request.headers.value(HttpHeaders.rangeHeader),
          request.headers.value(HttpHeaders.acceptEncodingHeader),
          request.headers.value(HttpHeaders.ifRangeHeader),
        ));
        final body = path == '/wrong-body'
            ? (Uint8List.fromList(bytes)..[8192] ^= 0x80)
            : bytes;
        final response = request.response;
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $from-$to/${path == '/wrong-total' ? total + 1 : total}',
        );
        response.headers.set(
          HttpHeaders.etagHeader,
          path == '/new-validator' ? renewedVersion : version,
        );
        response.contentLength = body.length;
        try {
          response.add(body);
          await response.close();
        } on SocketException {
          // Contradictory evidence can close the response early.
        } on HttpException {
          // Dart can report that same close as an HTTP error.
        }
      });

      Future<({bool matches, String? validator})> probe(
        String path, {
        int localOffset = from,
        bool pin = true,
      }) => verifySavedRangeSourceV2(
        DownloadTask(
          taskId: 'packed-fixture',
          filename: 'fixture.part',
          url: 'http://127.0.0.1:${server.port}$path',
          headers: {
            HttpHeaders.rangeHeader: 'bytes=$from-$to',
            if (pin) HttpHeaders.ifRangeHeader: version,
          },
        ),
        packed,
        length,
        total,
        localFileOffset: localOffset,
      );

      expect(await probe('/exact'), (matches: true, validator: version));
      expect(requests, [('bytes=$from-$to', 'identity', version)]);
      expect((await probe('/wrong-body')).matches, isFalse);
      expect((await probe('/wrong-total')).matches, isFalse);
      expect((await probe('/new-validator')).matches, isFalse);
      expect(await probe('/new-validator', pin: false), (
        matches: true,
        validator: renewedVersion,
      ));
      expect((await probe('/exact', localOffset: 0)).matches, isFalse);

      final requestCount = requests.length;
      await expectLater(
        probe('/exact', localOffset: to + 1),
        throwsA(
          isA<DownloadSourceVerificationException>().having(
            (error) => error.reason,
            'reason',
            DownloadSourceVerificationFailure.localFile,
          ),
        ),
      );
      expect(requests, hasLength(requestCount));
    },
  );
}
