import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

AnimeWitcherNativeProvider _provider(Dio dio) => AnimeWitcherNativeProvider(
  dio,
  SettingsRepository(StorageService()),
);

void main() {
  for (final mode in ['success', 'denied', 'missing', 'malformed', 'reset', 'invalidate', 'provider']) {
    test('trailer reads share only identical pending public documents ($mode)', () async {
      const primary = 'https://animewitcher.com/watch/show-a%20';
      const duplicate = '$primary?aw_data=%7B%22name%22%3A%22Alias%22%7D';
      const distinct = 'https://animewitcher.com/watch/show-a';
      const targetId = 'show-a ';
      const otherId = 'show-a';
      const timeout = Duration(seconds: 5);
      final restarting = mode == 'reset' || mode == 'invalidate' || mode == 'provider';
      final emptyFirst = mode == 'denied' || mode == 'missing' || mode == 'malformed';
      final firstStarted = Completer<void>();
      final secondStarted = Completer<void>();
      final releaseOld = Completer<void>();
      final releaseNewer = Completer<void>();
      final ids = <String>[];
      var targetReads = 0;
      var revision = 1;
      String video(int value) => 'clipId0000$value';
      String trailerUrl(String id) => 'https://www.youtube.com/watch?v=$id';
      ResponseBody wire(Object json, {int status = 200}) => ResponseBody.fromString(
        jsonEncode(json),
        status,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
      ResponseBody document(String id, Map<String, dynamic> fields) => wire({
        'name': 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/$id/details/anime_trailer',
        'fields': FirestoreValueCodec.encodeFields(fields),
      });
      final adapter = FirestoreWireAdapter((request) async {
        final uri = request.uri;
        expect(request.method, 'GET');
        expect(request.headers['Accept'], 'application/json');
        expect(request.headers['Authorization'], isNull);
        expect(uri.host, 'firestore.googleapis.com');
        expect(uri.query, isEmpty);
        final path = uri.pathSegments;
        final id = path[path.length - 3];
        expect([targetId, otherId], contains(id));
        expect(path.skip(path.length - 4), ['anime_list', id, 'details', 'anime_trailer']);
        ids.add(id);
        if (id == otherId) {
          return document(id, {'youtubeVideoId': {'youtubeVideoId': 'https://youtu.be/legacy12345'}});
        }
        final ownRevision = revision;
        if (++targetReads == 1) {
          firstStarted.complete();
          await releaseOld.future;
        } else {
          if (!secondStarted.isCompleted) secondStarted.complete();
          await (restarting ? releaseNewer.future : releaseOld.future);
        }
        if (ownRevision == 1 && mode == 'denied') {
          return wire({'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}, status: 403);
        }
        if (ownRevision == 1 && mode == 'missing') {
          return wire({'error': {'code': 404, 'status': 'NOT_FOUND'}}, status: 404);
        }
        if (ownRevision == 1 && mode == 'malformed') {
          return document(id, {'youtube_video_id': 'invalid token'});
        }
        return document(id, {'youtube_video_id': 'https://www.youtube.com/shorts/${video(ownRevision)}'});
      });
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final provider = _provider(dio);
      final first = provider.getTrailers(primary);
      await firstStarted.future.timeout(timeout);
      if (restarting) revision = 2;
      if (mode == 'reset') provider.prepareForNetworkRetry();
      if (mode == 'invalidate') provider.invalidateDetailCaches(primary);
      final target = mode == 'provider' ? _provider(dio) : provider;
      final second = target.getTrailers(duplicate);
      Future<List<Trailer>>? afterOld;
      try {
        if (restarting) {
          await secondStarted.future.timeout(timeout);
          releaseOld.complete();
          expect((await first).single.url, trailerUrl(video(1)));
          // Old completion must not detach the still-pending newer request.
          afterOld = target.getTrailers(primary);
        }
        final independent = await target.getTrailers(distinct).timeout(timeout);
        expect(independent.single.url, trailerUrl('legacy12345'));
      } finally {
        if (!releaseOld.isCompleted) releaseOld.complete();
        releaseNewer.complete();
      }
      final results = await Future.wait([
        first, second, if (afterOld case final joined?) joined,
      ]);
      if (emptyFirst) {
        expect(results, everyElement(isEmpty));
      } else {
        expect(results.map((list) => list.single.url), restarting
          ? [trailerUrl(video(1)), trailerUrl(video(2)), trailerUrl(video(2))]
          : [trailerUrl(video(1)), trailerUrl(video(1))]);
        final a = results[results.length - 2];
        final b = results.last;
        expect(a, isNot(same(b)));
        expect(a.single, isNot(same(b.single)));
        expect(b.single.headers, isNull);
        a.clear();
        expect(b.single.url, trailerUrl(video(revision)));
      }
      // Baseline ordinary overlaps issue two target GETs. Candidate only one.
      // Reset/refresh/provider change starts a new one, then joins that one.
      expect(ids, restarting ? [targetId, targetId, otherId] : [targetId, otherId]);
      revision++;
      expect((await target.getTrailers(primary)).single.url, trailerUrl(video(revision)));
      expect(ids, restarting
        ? [targetId, targetId, otherId, targetId]
        : [targetId, otherId, targetId]);
      expect(await target.getTrailers(''), isEmpty);
      expect(adapter.requests.length, restarting ? 4 : 3);
    });
  }
}
