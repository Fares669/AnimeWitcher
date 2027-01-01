import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body), status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

Map<String, dynamic> _media(int malId, String title) => {
  'id': malId + 100,
  'idMal': malId,
  'format': 'TV',
  'title': {'romaji': title, 'english': title},
  'startDate': {'year': 2026, 'month': 1, 'day': 1},
  'coverImage': {'large': 'https://fixture.invalid/art/$malId.jpg'},
  'relations': {'edges': []},
};

int _requestedMalId(RequestOptions request) {
  expect(request.method, 'POST');
  expect(request.uri.host, 'graphql.anilist.co');
  expect(request.data['query'], contains(r'Media(idMal: $malId, type: ANIME)'));
  expect(request.data['query'], contains('relations'));
  expect(request.data['query'], isNot(contains('description')));
  return request.data['variables']['malId'] as int;
}

void main() {
  var fixtureId = 1900718000;
  for (final mode in ['success', 'stale', 'missing', 'offline']) {
    test('external franchise and seasons share one pending graph ($mode)', () async {
      final id = fixtureId += 2;
      final other = id + 1;
      final started = Completer<void>();
      final release = Completer<void>();
      final ids = <int>[];
      var recovery = false;
      var isCurrent = true;
      final adapter = FirestoreWireAdapter((request) async {
        final malId = _requestedMalId(request);
        ids.add(malId);
        if (malId == id) {
          if (!started.isCompleted) started.complete();
          await release.future;
          if (!recovery && mode == 'offline') {
            return _wire({'errors': [{'message': 'unavailable'}]}, status: 503);
          }
          if (!recovery && mode == 'missing') {
            return _wire({'data': {'Media': null}});
          }
        }
        return _wire({'data': {'Media': _media(malId, 'Work $malId')}});
      });
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final service = AniListFranchiseService(dio);
      final graph = service.fetchConfirmedFranchise(id, isCurrent: () => isCurrent);
      final graphCheck = mode == 'offline'
          ? expectLater(graph, throwsA(isA<DioException>()))
          : graph.then<void>((works) {
              expect(works.keys, mode == 'missing' || mode == 'stale' ? isEmpty : [id]);
            });
      await started.future.timeout(const Duration(seconds: 5));
      final seasons = service.fetchByMalId(id);
      final seasonsCheck = mode == 'offline'
          ? expectLater(seasons, throwsA(isA<DioException>()))
          : seasons.then<void>((node) {
              if (mode == 'missing') {
                expect(node, isNull);
              } else {
                expect(node?.item.title, 'Work $id');
                expect(node?.item.url, 'anilist-mal:$id');
              }
            });
      try {
        // Different IDs complete while the original graph request is held.
        final independent = await service.fetchByMalId(other)
            .timeout(const Duration(seconds: 5));
        expect(independent?.item.title, 'Work $other');
        if (mode == 'stale') isCurrent = false;
      } finally {
        release.complete();
      }
      await Future.wait<void>([graphCheck, seasonsCheck]);
      expect(ids, [id, other]);
      recovery = true;
      expect((await service.fetchByMalId(id))?.item.title, 'Work $id');
      // Keep existing successful LRU; never cache a null or failed graph.
      expect(ids, mode == 'offline' || mode == 'missing' ? [id, other, id] : [id, other]);
    });
  }

  test('pending graph requests do not join across Dio service instances', () async {
    const id = 1900718999;
    final started = Completer<void>();
    final release = Completer<void>();
    final olderWire = FirestoreWireAdapter((request) async {
      expect(_requestedMalId(request), id);
      started.complete();
      await release.future;
      return _wire({'data': {'Media': _media(id, 'Older transport')}});
    });
    final newerWire = FirestoreWireAdapter((request) {
      expect(_requestedMalId(request), id);
      return _wire({'data': {'Media': _media(id, 'Newer transport')}});
    });
    final olderDio = Dio()..httpClientAdapter = olderWire;
    final newerDio = Dio()..httpClientAdapter = newerWire;
    addTearDown(olderDio.close);
    addTearDown(newerDio.close);
    final older = AniListFranchiseService(olderDio).fetchByMalId(id);
    await started.future.timeout(const Duration(seconds: 5));
    try {
      final newer = await AniListFranchiseService(newerDio).fetchByMalId(id)
          .timeout(const Duration(seconds: 5));
      expect(newer?.item.title, 'Newer transport');
    } finally {
      release.complete();
    }
    expect((await older)?.item.title, 'Older transport');
    expect(olderWire.requests, hasLength(1));
    expect(newerWire.requests, hasLength(1));
  });
}
