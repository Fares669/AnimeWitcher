import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Runs response bytes through Dio's real transformer, not an interceptor's
/// pre-decoded [Response]. Firestore's REST endpoints can stream response rows.
class FirestoreWireAdapter implements HttpClientAdapter {
  FirestoreWireAdapter(this.respond);

  final FutureOr<ResponseBody> Function(RequestOptions) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody firestoreNdjson(Iterable<Object?> rows, {int status = 200}) =>
    ResponseBody.fromString(
      '${rows.map(jsonEncode).join('\r\n')}\r\n',
      status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
