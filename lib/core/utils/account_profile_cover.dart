import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// Profile covers occur at different decode sizes in the drawer and account
/// pages. Share only an overlapping native transfer; let each visible surface
/// keep its own normal Flutter decode and cache entry.
ImageProvider<Object> accountProfileCover(String uid, String url) =>
    kIsWeb || uid.isEmpty
    ? NetworkImage(url)
    : AccountProfileCoverImage(uid, url);

@immutable
class AccountProfileCoverImage extends ImageProvider<AccountProfileCoverImage> {
  const AccountProfileCoverImage(this._uid, this._url);

  final String _uid;
  final String _url;

  static final _client = HttpClient()..autoUncompress = false;
  static const _maxSharedTransfers = 6;
  static final _pending = <(HttpClient, String, String), Future<Uint8List>>{};

  @override
  Future<AccountProfileCoverImage> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    AccountProfileCoverImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(codec: key._load(decode), scale: 1);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      return await decode(
        await ui.ImmutableBuffer.fromUint8List(await _bytes()),
      );
    } catch (_) {
      // Match NetworkImage retry behavior, including the unresized key.
      scheduleMicrotask(() => imageCache.evict(this));
      rethrow;
    }
  }

  Future<Uint8List> _bytes() {
    HttpClient? debugClient;
    assert(() {
      debugClient = debugNetworkImageHttpClientProvider?.call();
      return true;
    }());
    final client = debugClient ?? _client;
    // The full signed URL must match, without modifying its query, and it
    // must belong to the same account. Do not retain bytes after completion.
    final key = (client, _uid, _url);
    final existing = _pending[key];
    if (existing != null) return existing;
    if (_pending.length >= _maxSharedTransfers) return _fetch(client);
    return _pending[key] = _fetch(client).whenComplete(() {
      _pending.remove(key);
    });
  }

  Future<Uint8List> _fetch(HttpClient client) async {
    final resolved = Uri.base.resolve(_url);
    final request = await client.getUrl(resolved);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<List<int>>(<int>[]);
      throw NetworkImageLoadException(
        statusCode: response.statusCode,
        uri: resolved,
      );
    }
    final bytes = await consolidateHttpClientResponseBytes(response);
    if (bytes.isEmpty) {
      throw Exception('NetworkImage is an empty file: $resolved');
    }
    return bytes;
  }

  @override
  bool operator ==(Object other) =>
      other is AccountProfileCoverImage &&
      other._uid == _uid &&
      other._url == _url;

  @override
  int get hashCode => Object.hash(_uid, _url);
}
