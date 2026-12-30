import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _variables(RequestOptions options) =>
    (options.data as Map<String, dynamic>)['variables'] as Map<String, dynamic>;
Map<String, dynamic> _row(int id, {String tag = 'page'}) => {
  'idMal': id,
  'coverImage': {'extraLarge': 'https://fixture.invalid/$tag/$id', 'large': 'https://fixture.invalid/smaller/$id'},
  'bannerImage': ' https://fixture.invalid/banner/$id ',
};
Map<String, dynamic> _page(List<Map<String, dynamic>> rows, {bool more = false}) => {
  'data': {'Page': {'pageInfo': {'hasNextPage': more}, 'media': rows}},
};
void _resolve(RequestOptions options, RequestInterceptorHandler handler, Map<String, dynamic> data) => handler.resolve(Response<Map<String, dynamic>>(requestOptions: options, statusCode: 200, data: data));

void main() {
  for (final count in [30, 50]) {
    test('$count numeric manga IDs use one request with exact missing/reordered results', () async {
      final ids = List.generate(count, (i) => 98300000 + count * 100 + i);
      final missing = ids[3];
      var requests = 0;
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        requests++;
        expect(options.uri.host, 'graphql.anilist.co');
        final body = options.data as Map<String, dynamic>;
        expect(body['query'], allOf(contains('Page(perPage: 50)'), contains(r'idMal_in: $ids, type: MANGA'), contains('pageInfo { hasNextPage }')));
        expect(_variables(options), {'ids': ids});
        _resolve(options, handler, _page([for (final id in ids.reversed) if (id != missing) _row(id)]));
      }));
      final service = ArtworkFallbackService(dio, StorageService());
      final work = [for (final id in ids) service.mangaArtwork(malId: id)];
      expect(service.mangaArtwork(malId: ids.first, title: 'ignored'), same(work.first));
      final results = await Future.wait(work);
      expect(requests, 1);
      for (final (index, id) in ids.indexed) {
        final art = results[index];
        expect(art.cover, id == missing ? null : 'https://fixture.invalid/page/$id');
        expect(art.banner, id == missing ? null : 'https://fixture.invalid/banner/$id');
        expect(service.hasResolvedManga(id, ''), isTrue);
      }
      expect((await service.mangaArtwork(malId: missing)).cover, isNull);
      expect((await service.mangaArtwork(malId: ids.first)).cover, 'https://fixture.invalid/page/${ids.first}');
      expect(requests, 1, reason: 'complete Page misses and hits are cached');
    });
  }

  for (final (index, failure) in ['429', '403', 'transport', 'graphql', 'malformed'].indexed) {
    test('manga ID batch $failure does not fan out or cache failure', () async {
      final ids = List.generate(30, (i) => 98310000 + index * 100 + i);
      var requests = 0;
      var reject = true;
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
        requests++;
        expect(_variables(options), {'ids': ids});
        if (!reject) {
          _resolve(options, handler, _page([for (final id in ids) _row(id)]));
        } else if (failure == 'graphql') {
          _resolve(options, handler, {
            ..._page([_row(ids.first)]),
            'errors': [{'message': 'Synthetic denial'}],
          });
        } else if (failure == 'malformed') {
          _resolve(options, handler, {'data': null});
        } else {
          final status = int.tryParse(failure);
          handler.reject(DioException(
            requestOptions: options,
            type: status == null ? DioExceptionType.connectionError : DioExceptionType.badResponse,
            response: status == null ? null : Response<Map<String, dynamic>>(requestOptions: options, statusCode: status),
          ));
        }
      }));
      final service = ArtworkFallbackService(dio, StorageService());
      final failed = await Future.wait([for (final id in ids) service.mangaArtwork(malId: id)]);
      expect(requests, 1);
      expect(failed.every((art) => art.cover == null && art.banner == null), isTrue);
      expect(ids.any((id) => service.hasResolvedManga(id, '')), isFalse);
      reject = false;
      final recovered = await Future.wait([for (final id in ids) service.mangaArtwork(malId: id)]);
      expect(requests, 2);
      expect(recovered.map((art) => art.cover), ids.map((id) => 'https://fixture.invalid/page/$id'));
    });
  }

  test('only ambiguous or incomplete manga IDs retry exact aliases', () async {
    final ids = List.generate(30, (i) => 98320000 + i);
    final duplicate = ids[4];
    final omitted = ids[7];
    final requests = <Map<String, dynamic>>[];
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      final vars = _variables(options);
      requests.add(vars);
      if (vars['ids'] != null) {
        _resolve(options, handler, _page([
          for (final id in ids.reversed) if (id != omitted) _row(id),
          _row(duplicate, tag: 'ambiguous'),
        ], more: true));
      } else {
        final query = (options.data as Map<String, dynamic>)['query'];
        expect(query, contains(r'idMal: $m0, type: MANGA'));
        final aliases = vars.cast<String, int>();
        _resolve(options, handler, {'data': {
          for (final entry in aliases.entries) entry.key: {'media': [_row(entry.value, tag: 'exact')]},
        }});
      }
    }));
    final service = ArtworkFallbackService(dio, StorageService());
    final result = await Future.wait([for (final id in ids) service.mangaArtwork(malId: id)]);
    expect(requests, [ {'ids': ids}, {'m0': duplicate, 'm1': omitted} ]);
    for (final (index, id) in ids.indexed) {
      final tag = id == duplicate || id == omitted ? 'exact' : 'page';
      expect(result[index].cover, 'https://fixture.invalid/$tag/$id');
      expect(result[index].banner, 'https://fixture.invalid/banner/$id');
      expect(service.hasResolvedManga(id, ''), isTrue);
    }
  });
}
