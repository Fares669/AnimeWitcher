import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_transport.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/witanime_library_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _measure = bool.fromEnvironment('AW_WITANIME_LIBRARY_PARSE_MEASURE');
const _stock = bool.fromEnvironment('AW_WITANIME_LIBRARY_PARSE_STOCK');
const _cookie = 'witanime_session=initial; stale=old';
const _origin = 'https://witanime.site';
const _update = '$_origin/livewire-fixture/update';

// Only the paired temporary instrumentation provides this getter. The final
// regression fixture runs without it or any change to the production API.
int? _parses(HttpWitanimeLibraryBackend backend) => _measure
    ? (backend as dynamic).debugLibraryDocumentParses as int
    : null;
void _checkParses(HttpWitanimeLibraryBackend backend, int stock, int candidate) {
  if (_measure) expect(_parses(backend), _stock ? stock : candidate);
}

String _component(String name, String snapshot, {String contents = ''}) =>
    "<div wire:name='$name' wire:snapshot='${const HtmlEscape(HtmlEscapeMode.attribute).convert(snapshot)}'>$contents</div>";
String _card(String slug, String title, {bool movie = false}) =>
    '<a href="/${movie ? 'movie' : 'anime'}/$slug"><img src="https://fixture.invalid/$slug.webp"><h3>$title</h3></a>';
MultimediaItem _item(String slug, String title, {bool movie = false}) => MultimediaItem(
  title: title,
  url: '$_origin/${movie ? 'movie' : 'anime'}/$slug',
  posterUrl: 'https://fixture.invalid/$slug.webp',
  provider: WitanimeProvider.id,
  contentType: movie ? MultimediaContentType.movie : MultimediaContentType.anime,
);
WitanimeStoredLibraryEntry _entry(String slug, String title, {LibraryCategory? category, bool favorite = false, bool movie = false}) => WitanimeStoredLibraryEntry(
  item: _item(slug, title, movie: movie), category: category, confirmedCategory: category,
  favorite: favorite, confirmedFavorite: favorite,
);
List<Map<String, Object?>> _json(Iterable<WitanimeStoredLibraryEntry> rows) => rows.map((row) => row.toJson()).toList();
WitanimeHttpResponse _response(String body, {int status = 200, Map<String, List<String>> headers = const {}}) =>
    WitanimeHttpResponse(statusCode: status, body: body, headers: headers);

typedef _Call = ({String method, Uri uri, Object? body, Map<String, String> headers, bool followRedirects, String operation});
class _Transport implements WitanimeTransport {
  _Transport(this.respond);
  final WitanimeHttpResponse Function(_Call) respond;
  final calls = <_Call>[];
  Future<WitanimeHttpResponse> _read(_Call call) async {
    calls.add(call);
    return respond(call);
  }
  @override
  Future<WitanimeHttpResponse> get(Uri uri, {Map<String, String> headers = const {}, bool followRedirects = true, bool inspectMedia = false, CancelToken? cancelToken, String operation = 'get'}) =>
      _read((method: 'GET', uri: uri, body: null, headers: headers, followRedirects: followRedirects, operation: operation));
  @override
  Future<WitanimeHttpResponse> post(Uri uri, {Object? body, Map<String, String> headers = const {}, bool followRedirects = true, CancelToken? cancelToken, String operation = 'post'}) =>
      _read((method: 'POST', uri: uri, body: body, headers: headers, followRedirects: followRedirects, operation: operation));
  @override
  Future<String> fetchHtml(Uri uri, {CancelToken? cancelToken, String operation = 'catalog'}) async => (await get(uri, cancelToken: cancelToken, operation: operation)).body;
  @override
  void close({bool force = false}) {}
}

void _post(_Call call, {required String update, required String referer, required String cookie, required String csrf, required String snapshot, required String method, required List<Object?> params, required String operation}) {
  expect(call.method, 'POST');
  expect(call.uri.toString(), update);
  expect(call.followRedirects, isTrue);
  expect(call.operation, operation);
  expect(call.headers, {
    'Cookie': cookie, 'Content-Type': 'application/json', 'Accept': 'application/json',
    'X-Livewire': '1', 'Origin': _origin, 'Referer': referer,
  });
  expect(jsonDecode(call.body as String), {
    '_token': csrf,
    'components': [{'snapshot': snapshot, 'updates': <String, Object?>{}, 'calls': [{'method': method, 'params': params, 'metadata': <String, Object?>{}}]}],
  });
}
String _watchSnapshot(String status, bool favorite, String revision) => jsonEncode({'data': {'status': status, 'isFavorite': favorite}, 'checksum': revision});

void main() {
  test('modern authenticated 300-card library parses initial HTML once, preserves all tab payloads and cookie/snapshot rollover', () async {
    final initialSnapshot = jsonEncode({'data': {'tab': 'watching', 'page': 1}, 'checksum': 'initial'});
    final favoriteSnapshot = <String, Object?>{'data': {'tab': 'favorites', 'page': 1}, 'checksum': 'favorite'};
    final watching = _component('my-anime-list', initialSnapshot, contents: '''
      <button wire:click="setTab('favorites')"><span>2</span></button>
      <button wire:click="setTab('watching')"><span>300</span></button>
      <button wire:click="setTab('completed')"><span>2</span></button>
      <button wire:click="setTab('plan')"><span>0</span></button>
      ${[for (var i = 0; i < 300; i++) _card('show-$i', 'عنوان $i')].join()}
    ''');
    late final HttpWitanimeLibraryBackend backend;
    var postIndex = 0;
    final transport = _Transport((call) {
      if (call.method == 'GET') {
        expect(call.uri.toString(), '$_origin/profile/lists');
        expect(call.operation, 'library_lists');
        expect(call.followRedirects, isFalse);
        expect(call.headers, {'Cookie': _cookie});
        return _response('''<html><head><!-- name='csrf-token' content='raw-token' -->
          <meta name="csrf-token" content="  meta-token  ">
          <script data-csrf="script-token" data-update-uri="/livewire-fixture/update"></script>
          </head><body>$watching</body></html>''', headers: const {
          'set-cookie': ['witanime_session=rotated-first; Path=/', 'stale=deleted; Max-Age=0', 'csrf_aux=hello; Path=/'],
        });
      }
      if (postIndex++ == 0) {
        _checkParses(backend, 2, 1);
        _post(call, update: _update, referer: '$_origin/profile/lists', cookie: 'witanime_session=rotated-first; csrf_aux=hello', csrf: 'meta-token', snapshot: initialSnapshot, method: 'setTab', params: ['favorites'], operation: 'library_lists_tab');
        return _response(jsonEncode({'components': [{'snapshot': favoriteSnapshot, 'effects': {'html': '<div>${_card('show-0', 'Ignore replacement')}${_card('fav-only', 'Favorite movie', movie: true)}</div>'}}]}), headers: const {
          'set-cookie': ['witanime_session=rotated-second; Path=/', 'csrf_aux=; Max-Age=0'],
        });
      }
      expect(postIndex, 2);
      _checkParses(backend, 3, 2);
      _post(call, update: _update, referer: '$_origin/profile/lists', cookie: 'witanime_session=rotated-second', csrf: 'meta-token', snapshot: jsonEncode(favoriteSnapshot), method: 'setTab', params: ['completed'], operation: 'library_lists_tab');
      return _response(jsonEncode({'components': [{'snapshot': '{}', 'effects': {'html': '<div>${_card('show-0', 'Ignore again')}${_card('completed-only', 'Completed')}</div>'}}]}));
    });
    backend = HttpWitanimeLibraryBackend(transport);
    final actual = await backend.fetchLists(sessionCookie: _cookie);
    final expected = [
      _entry('show-0', 'عنوان 0', category: LibraryCategory.completed, favorite: true),
      for (var i = 1; i < 300; i++) _entry('show-$i', 'عنوان $i', category: LibraryCategory.watching),
      _entry('fav-only', 'Favorite movie', favorite: true, movie: true),
      _entry('completed-only', 'Completed', category: LibraryCategory.completed),
    ];
    expect(_json(actual), _json(expected));
    expect(transport.calls.map((call) => call.operation), ['library_lists', 'library_lists_tab', 'library_lists_tab']);
    _checkParses(backend, 4, 3);
    debugPrintSynchronously('WITANIME_LIBRARY_DOM_FIXTURE stock=$_stock document_parses=${_parses(backend)} rows=${actual.length} requests=${transport.calls.length} json_sha=${sha256.convert(utf8.encode(jsonEncode(_json(actual))))}');
  });

  test('legacy lists win over modern snapshot; invalid snapshot and denied reads remain unchanged', () async {
    var body = '''<main><div data-list-section="watching">${_card('legacy', 'Legacy')}</div>
      <div data-list-section="favorites">${_card('legacy', 'Ignored')}</div>
      ${_component('my-anime-list', '{invalid')}</main>''';
    var status = 200;
    final transport = _Transport((call) {
      expect(call.method, 'GET'); expect(call.uri.toString(), '$_origin/profile/lists');
      expect(call.headers, {'Cookie': _cookie}); expect(call.followRedirects, isFalse);
      return _response(body, status: status);
    });
    final backend = HttpWitanimeLibraryBackend(transport);
    final legacy = await backend.fetchLists(sessionCookie: _cookie);
    expect(_json(legacy), _json([_entry('legacy', 'Legacy', category: LibraryCategory.watching, favorite: true)]));
    _checkParses(backend, 1, 1);
    body = '<meta name="csrf-token" content="token">${_component('my-anime-list', '{invalid')}';
    expect(await backend.fetchLists(sessionCookie: _cookie), isEmpty);
    _checkParses(backend, 3, 2);
    status = 403;
    await expectLater(backend.fetchLists(sessionCookie: _cookie), throwsA(isA<WitanimePermanentRejectionException>().having((e) => e.statusCode, 'status', 403)));
    _checkParses(backend, 3, 2);
    status = 429;
    await expectLater(backend.fetchLists(sessionCookie: _cookie), throwsA(isA<WitanimeTransientSyncException>().having((e) => e.statusCode, 'status', 429)));
    _checkParses(backend, 3, 2);
    expect(transport.calls, hasLength(4));
  });

  test('modern membership priority, legacy markers, malformed and non-map snapshot data reuse the same local document', () async {
    final transport = _Transport((call) {
      expect(call.method, 'GET'); expect(call.operation, 'library_read'); expect(call.headers, {'Cookie': _cookie});
      switch (call.uri.pathSegments.last) {
        case 'modern':
          return _response('<script data-csrf="script-token"></script>${_component('watchlist-button', _watchSnapshot('watching', false, 'modern'))}<div data-user-list-status="completed" data-user-favorite="1"></div>');
        case 'legacy':
          return _response('<div data-user-list-status="plan" data-user-favorite="1"></div>');
        case 'malformed':
          return _response('<meta name="csrf-token" content="token">${_component('watchlist-button', '{invalid')}<select name="list_status"><option selected value="completed">Done</option></select><div data-user-favorite="true"></div>');
        case 'scalar':
          return _response('<script data-csrf="script-token"></script>${_component('watchlist-button', jsonEncode({'data': 'scalar'}))}<div data-user-list-status="watching" data-user-favorite="0"></div>');
        case 'missing': return _response('<main>Nothing available</main>');
        case 'denied': return _response('<div data-user-list-status="watching"></div>', status: 403);
        default: throw StateError('Unexpected fixture route');
      }
    });
    final backend = HttpWitanimeLibraryBackend(transport);
    Future<LibraryMembership?> read(String slug) => backend.fetchMembership(sessionCookie: _cookie, workUrl: '$_origin/anime/$slug');
    expect(await read('modern'), (category: LibraryCategory.watching, favorite: false));
    _checkParses(backend, 1, 1);
    expect(await read('legacy'), (category: LibraryCategory.planToWatch, favorite: true));
    _checkParses(backend, 3, 2);
    expect(await read('malformed'), (category: LibraryCategory.completed, favorite: true));
    _checkParses(backend, 5, 3);
    expect(await read('scalar'), (category: LibraryCategory.watching, favorite: false));
    _checkParses(backend, 7, 4);
    expect(await read('missing'), isNull);
    _checkParses(backend, 9, 5);
    expect(await read('denied'), isNull);
    _checkParses(backend, 9, 5);
    expect(transport.calls, hasLength(6));
    debugPrintSynchronously('WITANIME_LIBRARY_DOM_MEMBERSHIP stock=$_stock document_parses=${_parses(backend)} requests=${transport.calls.length}');
  });

  test('watchlist login/error decisions and 419 fresh context retry retain exact raw CSRF fallback', () async {
    var retryReads = 0;
    var retryPosts = 0;
    final snapshot1 = _watchSnapshot('watching', false, 'first');
    final snapshot2 = _watchSnapshot('watching', false, 'second');
    final transport = _Transport((call) {
      if (call.method == 'POST') {
        retryPosts++;
        final first = retryPosts == 1;
        _post(call, update: _update, referer: '$_origin/anime/retry', cookie: 'witanime_session=${first ? 'first' : 'second'}; stale=old', csrf: first ? 'raw-fallback' : 'script-token', snapshot: first ? snapshot1 : snapshot2, method: 'setStatus', params: ['completed'], operation: 'library_write_category');
        return _response('{}', status: first ? 419 : 200);
      }
      expect(call.operation, 'library_csrf'); expect(call.headers, {'Cookie': _cookie});
      switch (call.uri.pathSegments.last) {
        case 'login': return _response('<form action="/login"></form>');
        case 'missing': return _response('<main>${_component('watchlist-button', _watchSnapshot('watching', true, 'no-csrf'))}</main>');
        case 'denied': return _response('<form action="/login"></form>', status: 403);
        case 'throttled': return _response('', status: 429);
        case 'retry':
          retryReads++;
          final first = retryReads == 1;
          return _response('''<html><head>
              ${first ? "<!-- name='csrf-token' content='raw-fallback' --><script data-update-uri='/livewire-fixture/update'></script>" : '<meta name="csrf-token" content=" "><script data-csrf="script-token" data-update-uri="/livewire-fixture/update"></script>'}
              </head><body>${_component('watchlist-button', first ? snapshot1 : snapshot2)}</body></html>''', headers: {
            'set-cookie': ['witanime_session=${first ? 'first' : 'second'}; Path=/'],
          });
        default: throw StateError('Unexpected fixture route');
      }
    });
    final backend = HttpWitanimeLibraryBackend(transport);
    Future<void> write(String slug) => backend.setCategory(sessionCookie: _cookie, workUrl: '$_origin/anime/$slug', category: LibraryCategory.completed);
    await expectLater(write('login'), throwsA(isA<WitanimePermanentRejectionException>().having((e) => e.statusCode, 'status', 401)));
    _checkParses(backend, 2, 1);
    await expectLater(write('missing'), throwsA(isA<WitanimeTransientSyncException>().having((e) => e.statusCode, 'status', isNull)));
    _checkParses(backend, 4, 2);
    await expectLater(write('denied'), throwsA(isA<WitanimePermanentRejectionException>().having((e) => e.statusCode, 'status', 403)));
    await expectLater(write('throttled'), throwsA(isA<WitanimeTransientSyncException>().having((e) => e.statusCode, 'status', 429)));
    _checkParses(backend, 4, 2);
    await write('retry');
    expect(retryReads, 2); expect(retryPosts, 2);
    _checkParses(backend, 6, 4);
    expect(transport.calls.map((call) => call.method), ['GET', 'GET', 'GET', 'GET', 'GET', 'POST', 'GET', 'POST']);
    debugPrintSynchronously('WITANIME_LIBRARY_DOM_CONTEXT stock=$_stock document_parses=${_parses(backend)} requests=${transport.calls.length}');
  });
}
