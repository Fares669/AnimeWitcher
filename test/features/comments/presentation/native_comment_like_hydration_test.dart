import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_NATIVE_COMMENT_LIKES_STOCK');
const _staleStock = bool.fromEnvironment('AW_STALE_COMMENT_LIKES_STOCK');
const _prefix =
    'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents';
const _collection = 'anime_list/anime/comments';
const _viewer = 'test-viewer';
const _token = 'offline-comment-like-token';
const _nextToken = 'offline-refreshed-comment-like-token';
const _refreshToken = 'offline-comment-refresh-token';
const _sessionKey = 'animewitcher_account_session_v1';
const _profileKey = 'animewitcher_account_profile_v1';
const _target = AnimeWitcherCommentTarget(
  collectionPath: _collection,
  sourceDocumentPath: 'anime_list/anime',
  title: 'أنمي الاختبار',
);
const _profile = AnimeWitcherProfile(
  documentId: _viewer,
  uid: 'test-viewer-uid',
  signInMethod: AnimeWitcherSignInMethod.email,
);

final class _Secure extends SecureTokenStorage {
  _Secure(super.storage, this.signedIn);
  final bool signedIn;
  final _changes = <String, String?>{};
  final savedTokens = <String>[];

  @override
  Future<String?> read(String key) async => _changes.containsKey(key)
      ? _changes[key]
      : !signedIn
      ? null
      : switch (key) {
          _sessionKey => jsonEncode(
            AnimeWitcherSession(
              uid: _profile.uid,
              idToken: _token,
              refreshToken: _refreshToken,
              expiresAt: DateTime.now().add(const Duration(days: 1)),
              signInMethod: AnimeWitcherSignInMethod.email,
            ).toJson(),
          ),
          _profileKey => jsonEncode(_profile.toJson()),
          _ => null,
        };

  @override
  Future<void> write(String key, String value) async {
    _changes[key] = value;
    if (key == _sessionKey) {
      savedTokens.add(
        AnimeWitcherSession.fromJson(jsonDecode(value) as Map<String, dynamic>)
            .idToken,
      );
    }
  }

  @override
  Future<void> delete(String key) async {
    _changes[key] = null;
  }
}

final class _Controller extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

enum _BatchBehavior {
  array,
  ndjson,
  denied,
  unauthenticated,
  missingRow,
  foreignRow,
  duplicate,
  ambiguous,
}

enum _RefreshBehavior { notNeeded, succeeds, denied }

final class _Wire implements HttpClientAdapter {
  _Wire({
    this.count = 20,
    this.owned = const {},
    this.batch = _BatchBehavior.array,
    this.forbiddenIndex,
    this.refresh = _RefreshBehavior.notNeeded,
    this.firstMarkerGate,
  });

  final int count;
  final Set<int> owned;
  final _BatchBehavior batch;
  final int? forbiddenIndex;
  final _RefreshBehavior refresh;
  final Completer<void>? firstMarkerGate;
  final firstMarkerStarted = Completer<void>();
  final secondMarkerStarted = Completer<void>();
  final queried = <Map<String, dynamic>>[];
  final requestedBatches = <List<String>>[];
  final individual = <String>[];
  final deleted = <String>[];
  final markerOperations = <(String, Object?)>[];
  final refreshes = <Object?>[];

  String marker(int index) => '$_collection/p$index/likes/$_viewer';
  bool hasLike(String name) => name == '$_prefix/${marker(0)}';

  Map<String, dynamic> comment(int index) => {
    'name': '$_prefix/$_collection/p$index',
    'fields': FirestoreValueCodec.encodeFields({
      'comment': 'تعليق منشور $index',
      'user_id': owned.contains(index) ? _viewer : 'other-$index',
      'user': {'name': 'كاتب $index'},
      'date': DateTime.utc(2023, 7, 1).subtract(Duration(days: index)),
      'published': true,
      'likes': index + 2,
      'replies': 0,
    }),
  };

  ResponseBody response(Object data, [int status = 200]) =>
      ResponseBody.fromString(
        data is String ? data : jsonEncode(data),
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    final method = options.method;
    final auth = options.headers['Authorization'];
    if (method == 'POST' &&
        options.uri.host == 'securetoken.googleapis.com' &&
        path == '/v1/token') {
      final form = options.data as Map<String, dynamic>;
      expect(form['grant_type'], 'refresh_token');
      expect(auth, isNull);
      refreshes.add(form['refresh_token']);
      markerOperations.add(('refresh', null));
      switch (refresh) {
        case _RefreshBehavior.notNeeded:
        case _RefreshBehavior.denied:
          return response({
            'error': {'message': 'INVALID_REFRESH_TOKEN'},
          }, 400);
        case _RefreshBehavior.succeeds:
          return response({
            'user_id': _profile.uid,
            'id_token': _nextToken,
            'refresh_token': _refreshToken,
            'expires_in': '3600',
          });
      }
    }
    if (method == 'POST' &&
        path.endsWith('/documents/anime_list/anime:runQuery')) {
      if (auth != null) throw StateError('Public comments must stay public');
      final query =
          (options.data as Map)['structuredQuery'] as Map<String, dynamic>;
      queried.add(query);
      if (query.containsKey('startAt')) {
        return response([
          {'document': comment(count)},
        ]);
      }
      return response([
        for (var index = 0; index < count; index++)
          {'document': comment(index)},
      ]);
    }
    final old = auth == 'Bearer $_token';
    if (!old && auth != 'Bearer $_nextToken') {
      throw StateError('Wrong fixture account');
    }
    final rejectsToken = old && refresh != _RefreshBehavior.notNeeded;
    if (method == 'POST' && path.endsWith('/documents:batchGet')) {
      markerOperations.add(('batch', auth));
      final names = List<String>.from(
        (options.data as Map)['documents'] as List,
      );
      requestedBatches.add(names);
      if (rejectsToken) {
        return response({
          'error': {'status': 'UNAUTHENTICATED'},
        }, 401);
      }
      final rows = <Map<String, Object>>[
        for (final name in names.reversed)
          if (hasLike(name))
            {
              'found': {'name': name},
            }
          else
            {'missing': name},
      ];
      switch (batch) {
        case _BatchBehavior.array:
          return response(rows);
        case _BatchBehavior.ndjson:
          return response(rows.map(jsonEncode).join('\n'));
        case _BatchBehavior.denied:
          return response({
            'error': {'status': 'PERMISSION_DENIED'},
          }, 403);
        case _BatchBehavior.unauthenticated:
          return response({
            'error': {'status': 'UNAUTHENTICATED'},
          }, 401);
        case _BatchBehavior.missingRow:
          return response(rows.skip(1).toList());
        case _BatchBehavior.foreignRow:
          rows[0] = {
            'found': {
              'name':
                  'projects/foreign/databases/(default)/documents/${marker(0)}',
            },
          };
          return response(rows);
        case _BatchBehavior.duplicate:
          return response([...rows, rows.first]);
        case _BatchBehavior.ambiguous:
          rows[0] = {
            'found': {'name': names.last},
            'missing': names.last,
          };
          return response(rows);
      }
    }
    final markerPath = path.split('/documents/').last;
    if (method == 'GET' && markerPath.contains('/likes/')) {
      markerOperations.add(('get', auth));
      individual.add(markerPath);
      if (rejectsToken) {
        return response({
          'error': {'status': 'UNAUTHENTICATED'},
        }, 401);
      }
      final gate = firstMarkerGate;
      if (gate != null && markerPath == marker(0)) {
        firstMarkerStarted.complete();
        await gate.future;
      }
      if (gate != null && markerPath == marker(1)) {
        secondMarkerStarted.complete();
      }
      if (forbiddenIndex case final index? when markerPath == marker(index)) {
        return response({
          'error': {'status': 'PERMISSION_DENIED'},
        }, 403);
      }
      return hasLike('$_prefix/$markerPath')
          ? response({'name': '$_prefix/$markerPath'})
          : response({
              'error': {'status': 'NOT_FOUND'},
            }, 404);
    }
    if (method == 'DELETE' && markerPath == marker(0)) {
      deleted.add(markerPath);
      return response({});
    }
    throw StateError('Unexpected offline fixture request: $method $path');
  }

  @override
  void close({bool force = false}) {}
}

Future<AnimeWitcherAccountService> _service(
  _Wire wire, {
  bool signedIn = true,
  void Function(_Secure)? inspectSecure,
}) async {
  final storage = _Memory();
  final dio = Dio()..httpClientAdapter = wire;
  addTearDown(dio.close);
  final secure = _Secure(storage, signedIn);
  inspectSecure?.call(secure);
  final service = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: secure,
    auth: FirebaseAuthRestClient(dio: dio, apiKey: 'offline-fixture-key'),
    firestore: FirestoreRestClient(dio: dio),
  );
  await service.restoreCachedSession();
  return service;
}

final class _Memory extends MemoryStorageService {
  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }
}

Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle(
  const Duration(milliseconds: 16),
  EnginePhase.sendSemanticsUpdate,
  const Duration(seconds: 5),
);

void main() {
  testWidgets(
    'Arabic comments route batches marker reads; order and like stay exact',
    (tester) async {
      final wire = _Wire();
      final service = await _service(wire);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeWitcherAccountServiceProvider.overrideWithValue(service),
            animeWitcherAccountControllerProvider.overrideWith(_Controller.new),
          ],
          child: MaterialApp(
            navigatorKey: nav,
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: Text('صفحة الأنمي')),
          ),
        ),
      );
      nav.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const AnimeWitcherCommentsScreen(target: _target),
        ),
      );
      await _settle(tester);
      expect(find.text('التعليقات'), findsOneWidget);
      final first = find.text('تعليق منشور 0');
      final second = find.text('تعليق منشور 1');
      expect(first, findsOneWidget);
      expect(second, findsOneWidget);
      expect(
        tester.getTopLeft(first).dy,
        lessThan(tester.getTopLeft(second).dy),
      );
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsWidgets);
      expect(wire.queried, hasLength(1));
      expect(wire.queried.single['limit'], 20);
      expect(
        wire.queried.single['where']['fieldFilter']['field']['fieldPath'],
        'published',
      );
      expect(wire.queried.single['orderBy'][0]['field']['fieldPath'], 'date');
      if (_stock) {
        expect(wire.requestedBatches, isEmpty);
        expect(wire.individual, [for (var i = 0; i < 20; i++) wire.marker(i)]);
      } else {
        expect(wire.requestedBatches, [
          [for (var i = 0; i < 20; i++) '$_prefix/${wire.marker(i)}'],
        ]);
        expect(wire.individual, isEmpty);
      }
      debugPrint(
        'NATIVE_COMMENTS_LIKES first_page=20 calls=${wire.requestedBatches.length + wire.individual.length} '
        'batch=${wire.requestedBatches.length} individual=${wire.individual.length}',
      );

      // A confirmed liked marker still drives the real route's delete action.
      await tester.tap(find.byIcon(Icons.favorite_rounded));
      await _settle(tester);
      expect(wire.deleted, [wire.marker(0)]);
      expect(find.byIcon(Icons.favorite_rounded), findsNothing);

      // The final one-comment page uses one direct GET in either arm.
      final controller = tester
          .widget<ListView>(
            find.descendant(
              of: find.byType(AnimeWitcherCommentsScreen),
              matching: find.byType(ListView),
            ),
          )
          .controller!;
      controller.jumpTo(controller.position.maxScrollExtent);
      // It may need processing after the test scroll starts another viewport.
      for (var i = 0; i < 20 && wire.queried.length < 2; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await _settle(tester);
      expect(wire.queried, hasLength(2));
      final cursor = wire.queried.last['startAt'];
      expect(
        cursor['values'][1]['referenceValue'],
        '$_prefix/$_collection/p19',
      );
      expect(cursor['before'], isFalse);
      expect(wire.individual.last, wire.marker(20));
      controller.jumpTo(controller.position.maxScrollExtent);
      await _settle(tester);
      expect(find.text('تعليق منشور 20'), findsOneWidget);
      nav.currentState!.pop();
      await _settle(tester);
      expect(find.text('صفحة الأنمي'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final behavior in _BatchBehavior.values) {
    test(
      'public comments and optional markers preserve parity: ${behavior.name}',
      () async {
        final wire = _Wire(
          count: 3,
          owned: const {2},
          batch: behavior,
          forbiddenIndex: 1,
        );
        final service = await _service(wire);
        final page = await service.loadComments(_target);
        expect(page.items.map((comment) => comment.id), ['p0', 'p1', 'p2']);
        expect(page.items.map((comment) => comment.likedByMe), [
          true,
          false,
          false,
        ]);
        expect(page.items.map((comment) => comment.likes), [2, 3, 4]);
        expect(page.cursor?.id, 'p2');
        expect(page.hasMore, isFalse);
        expect(wire.queried, hasLength(1));
        expect(wire.refreshes, isEmpty);
        if (_stock) {
          expect(wire.requestedBatches, isEmpty);
        } else {
          expect(wire.requestedBatches, [
            ['$_prefix/${wire.marker(0)}', '$_prefix/${wire.marker(1)}'],
          ]);
        }
        final success =
            behavior == _BatchBehavior.array ||
            behavior == _BatchBehavior.ndjson;
        expect(
          wire.individual,
          !_stock && success ? isEmpty : [wire.marker(0), wire.marker(1)],
        );
      },
    );
  }

  test(
    'guest, self-authored and one-marker paths keep the small-case behavior',
    () async {
      for (final (signedIn, owned, expectedGets) in [
        (false, <int>{}, <int>[]),
        (true, {0, 1}, <int>[]),
        (true, {1}, [0]),
      ]) {
        final wire = _Wire(count: 2, owned: owned);
        final service = await _service(wire, signedIn: signedIn);
        final page = await service.loadComments(_target);
        expect(page.items.map((comment) => comment.id), ['p0', 'p1']);
        expect(page.items.map((comment) => comment.likedByMe), [
          expectedGets.isNotEmpty,
          false,
        ]);
        expect(wire.queried, hasLength(1));
        expect(wire.requestedBatches, isEmpty);
        expect(wire.individual, expectedGets.map(wire.marker));
      }
    },
  );

  for (final refresh in [_RefreshBehavior.succeeds, _RefreshBehavior.denied]) {
    test('locally fresh token rejected by both endpoints: ${refresh.name}', () async {
      final wire = _Wire(refresh: refresh);
      late _Secure secure;
      final service = await _service(
        wire,
        inspectSecure: (value) => secure = value,
      );
      final page = await service.loadComments(_target);
      final recovered = !_staleStock && refresh == _RefreshBehavior.succeeds;
      expect(page.items.map((row) => row.id), [
        for (var i = 0; i < 20; i++) 'p$i',
      ]);
      expect(page.items.map((row) => row.likes), [
        for (var i = 0; i < 20; i++) i + 2,
      ]);
      expect(page.items.map((row) => row.likedByMe), [
        recovered,
        for (var i = 1; i < 20; i++) false,
      ]);
      expect(page.cursor?.id, 'p19');
      expect(page.hasMore, isTrue);
      expect(wire.queried, hasLength(1));
      final names = [for (var i = 0; i < 20; i++) '$_prefix/${wire.marker(i)}'];
      expect(wire.requestedBatches, [names, if (recovered) names]);
      expect(wire.individual, [
        for (var i = 0; i < (_staleStock ? 20 : 1); i++) wire.marker(i),
      ]);
      expect(wire.refreshes, _staleStock ? isEmpty : [_refreshToken]);
      expect(secure.savedTokens, recovered ? [_nextToken] : isEmpty);
      expect(wire.markerOperations, [
        ('batch', 'Bearer $_token'),
        for (var i = 0; i < (_staleStock ? 20 : 1); i++)
          ('get', 'Bearer $_token'),
        if (!_staleStock) ('refresh', null),
        if (recovered) ('batch', 'Bearer $_nextToken'),
      ]);
      debugPrint(
        'STALE_COMMENT_LIKES refresh=${refresh.name} '
        'public=${wire.queried.length} batch=${wire.requestedBatches.length} '
        'individual=${wire.individual.length} refreshes=${wire.refreshes.length} '
        'firstLiked=${page.items.first.likedByMe}',
      );
    });
  }

  test('batch-only 401 uses both original markers without a refresh', () async {
    final gate = Completer<void>();
    final wire = _Wire(
      count: 2,
      batch: _BatchBehavior.unauthenticated,
      firstMarkerGate: gate,
    );
    final service = await _service(wire);
    final pending = service.loadComments(_target);
    await wire.firstMarkerStarted.future;
    if (_staleStock) await wire.secondMarkerStarted.future;
    final beforeFirstReturned = wire.individual.length;
    expect(beforeFirstReturned, _staleStock ? 2 : 1);
    gate.complete();
    final page = await pending;
    expect(page.items.map((row) => row.id), ['p0', 'p1']);
    expect(page.items.map((row) => row.likedByMe), [true, false]);
    expect(wire.refreshes, isEmpty);
    expect(wire.requestedBatches, hasLength(1));
    expect(wire.individual, [wire.marker(0), wire.marker(1)]);
    debugPrint(
      'BATCH_ONLY_401_MARKER_ORDER before_first=$beforeFirstReturned '
      'final=${wire.individual.length} refreshes=${wire.refreshes.length}',
    );
  });

  test(
    'sign-out during a delayed individual fallback leaves public comments',
    () async {
      final gate = Completer<void>();
      final wire = _Wire(
        count: 2,
        batch: _BatchBehavior.unauthenticated,
        firstMarkerGate: gate,
      );
      final service = await _service(wire);
      final pending = service.loadComments(_target);
      await wire.firstMarkerStarted.future;
      await service.signOut();
      gate.complete();
      final page = await pending;
      expect(page.items.map((row) => row.id), ['p0', 'p1']);
      expect(page.items.map((row) => row.likedByMe), [_staleStock, false]);
      expect(wire.queried, hasLength(1));
      expect(wire.refreshes, isEmpty);
      expect(wire.individual, [
        wire.marker(0),
        if (_staleStock) wire.marker(1),
      ]);
    },
  );
}
