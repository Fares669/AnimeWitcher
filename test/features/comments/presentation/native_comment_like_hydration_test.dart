import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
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
const _prefix =
    'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents';
const _collection = 'anime_list/anime/comments';
const _viewer = 'test-viewer';
const _token = 'offline-comment-like-token';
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

  @override
  Future<String?> read(String key) async => !signedIn
      ? null
      : switch (key) {
          'animewitcher_account_session_v1' => jsonEncode(
            AnimeWitcherSession(
              uid: _profile.uid,
              idToken: _token,
              refreshToken: 'not-used',
              expiresAt: DateTime.now().add(const Duration(days: 1)),
              signInMethod: AnimeWitcherSignInMethod.email,
            ).toJson(),
          ),
          'animewitcher_account_profile_v1' => jsonEncode(_profile.toJson()),
          _ => null,
        };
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

final class _Wire implements HttpClientAdapter {
  _Wire({
    this.count = 20,
    this.owned = const {},
    this.batch = _BatchBehavior.array,
    this.forbiddenIndex,
  });

  final int count;
  final Set<int> owned;
  final _BatchBehavior batch;
  final int? forbiddenIndex;
  final queried = <Map<String, dynamic>>[];
  final requestedBatches = <List<String>>[];
  final individual = <String>[];
  final deleted = <String>[];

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
    if (auth != 'Bearer $_token') throw StateError('Wrong fixture account');
    if (method == 'POST' && path.endsWith('/documents:batchGet')) {
      final names = List<String>.from(
        (options.data as Map)['documents'] as List,
      );
      requestedBatches.add(names);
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
      individual.add(markerPath);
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
}) async {
  final storage = MemoryStorageService();
  final dio = Dio()..httpClientAdapter = wire;
  addTearDown(dio.close);
  final service = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: _Secure(storage, signedIn),
    firestore: FirestoreRestClient(dio: dio),
  );
  await service.restoreCachedSession();
  return service;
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
}
