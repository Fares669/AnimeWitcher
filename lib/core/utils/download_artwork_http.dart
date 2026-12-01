import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Stream a default artwork response into the already-owned staging file.
Future<bool> downloadArtworkResponseToStage(
  Uri uri,
  File stage, {
  required int maxBytes,
  required Duration timeout,
  required bool Function() allowed,
  bool Function(List<int>)? acceptsHeader,
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  var expired = false;
  var writingStage = false;
  bool active() => !expired && allowed();

  Future<bool> transfer() async {
    final request = await client.getUrl(uri);
    request.maxRedirects = 3;
    final response = await request.close();
    if (!active() ||
        response.statusCode != HttpStatus.ok ||
        response.contentLength > maxBytes) {
      return false;
    }

    if (maxBytes <= 0) return false;
    final headerSize = math.min(64, maxBytes);
    final capacity = math.min(
      512 * 1024,
      math.max(
        headerSize,
        response.contentLength > 0 ? response.contentLength : maxBytes,
      ),
    );
    var headerChecked = acceptsHeader == null;
    var buffer = Uint8List(headerChecked ? capacity : headerSize);
    var used = 0;
    var received = 0;
    var started = false;

    Future<bool> writeBlock({required bool flush}) async {
      if (!active()) return false;
      writingStage = true;
      try {
        await stage.writeAsBytes(
          used == capacity ? buffer : Uint8List.sublistView(buffer, 0, used),
          mode: started ? FileMode.append : FileMode.write,
          flush: flush,
        );
        started = true;
        return active();
      } finally {
        // Don't keep an open staging descriptor while awaiting network data.
        writingStage = false;
      }
    }

    await for (final chunk in response) {
      if (!active() || chunk.length > maxBytes - received) return false;
      received += chunk.length;
      var offset = 0;
      while (offset < chunk.length) {
        // Hold the final block for the durable flush, including exact fills.
        if (used == capacity) {
          if (!await writeBlock(flush: false)) return false;
          used = 0;
        }
        final copied = math.min(buffer.length - used, chunk.length - offset);
        buffer.setRange(used, used + copied, chunk, offset);
        used += copied;
        offset += copied;
        // An unsupported representation must not allocate the body buffer or
        // write a staging file before the next artwork fallback is tried.
        if (!headerChecked && used == headerSize) {
          if (!acceptsHeader!(buffer)) return false;
          headerChecked = true;
          if (buffer.length < capacity) {
            buffer = Uint8List(capacity)..setRange(0, used, buffer);
          }
        }
      }
    }
    if (received == 0 ||
        (!headerChecked &&
            !acceptsHeader!(Uint8List.sublistView(buffer, 0, used)))) {
      return false;
    }
    return writeBlock(flush: true);
  }

  try {
    final pending = transfer();
    return await pending.timeout(timeout, onTimeout: () {
      expired = true;
      client.close(force: true);
      // A late DNS/connection reply cannot start a write after expiry.
      // If the fd already exists, wait for its close before a fallback can
      // reuse this staging filename.
      return writingStage ? pending : false;
    });
  } catch (_) {
    return false;
  } finally {
    client.close(force: true);
  }
}
