import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/notifications/presentation/animewitcher_notifications_screen.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_INBOX_RETIREMENT_STOCK');
const _documentId = 'same-profile-document';
const _documentRoot =
    'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents';
const _bellKey = ValueKey('account-notifications-button');

class _MemorySecrets extends SecureTokenStorage {
  _MemorySecrets(super.storage);

  final _values = <String, String>{};

  void seed(String owner) {
    _values['animewitcher_account_session_v1'] = jsonEncode(
      AnimeWitcherSession(
        uid: owner,
        idToken: 'fixture-$owner',
        refreshToken: 'offline-only',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    _values['animewitcher_account_profile_v1'] = jsonEncode(
      AnimeWitcherProfile(
        documentId: _documentId,
        uid: owner,
        signInMethod: AnimeWitcherSignInMethod.email,
        userName: 'الحساب المحلي',
      ).toJson(),
    );
  }

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    throw StateError('The fixture must not refresh auth');
  }
}

class _ReadyAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;

  void replace(AnimeWitcherAccountSnapshot snapshot) {
    state = AsyncData(snapshot);
  }
}

final class _Query {
  _Query(this.options);

  final RequestOptions options;
  final reply = Completer<(int, Uint8List)>();
  int cancelled = 0;
  int delivered = 0;
  int deliveredBytes = 0;
  int offeredBytes = 0;

  Map get structured => (options.data as Map)['structuredQuery'] as Map;
  String? get authorization => options.headers['Authorization'] as String?;
  String? get cursor =>
      (((structured['startAt'] as Map?)?['values'] as List?)?.last
              as Map?)?['referenceValue']
          as String?;

  void respond(String idPrefix, String label, {int count = 20}) {
    _respond([
      for (var index = 0; index < count; index++)
        {
          'document': {
            'name':
                '$_documentRoot/users/$_documentId/notifications/$idPrefix-$index',
            'fields': FirestoreValueCodec.encodeFields({
              'type': 'episode_comment_reply',
              'date': DateTime.utc(2025, 1, 1, 12, 40 - index),
              'user': {'name': '$label $index'},
              'clicked': false,
            }),
          },
        },
    ]);
  }

  void fail() => _respond({
    'error': {'message': 'offline fixture'},
  }, status: 503);

  void _respond(Object data, {int status = 200}) {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    offeredBytes = bytes.length;
    reply.complete((status, bytes));
  }
}

// No network calls leave the fixture. Real Dio dispatch/cancellation, JSON
// decoding, account/session fences and the actual page widgets still run.
final class _Transport implements HttpClientAdapter {
  final queries = <_Query>[];
  final seenWrites = <RequestOptions>[];
  final badgeReads = <RequestOptions>[];
  final unexpected = <RequestOptions>[];

  ResponseBody _json(Object body, {int status = 200}) =>
      ResponseBody.fromString(
        jsonEncode(body),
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
    await requestStream?.drain<void>();
    final path = options.uri.path;
    if (path.endsWith('/documents/users/$_documentId:runQuery')) {
      expect(options.method, 'POST');
      final query = _Query(options);
      queries.add(query);
      final response = query.reply.future;
      final (status, bytes) = await (cancelFuture == null
          ? response
          : Future.any([
              response,
              cancelFuture.then<(int, Uint8List)>((_) {
                query.cancelled++;
                throw options.cancelToken!.cancelError!;
              }),
            ]));
      query.delivered++;
      return ResponseBody(
        Stream.value(bytes).map((chunk) {
          query.deliveredBytes += chunk.length;
          return chunk;
        }),
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (path.endsWith('/documents/users/$_documentId')) {
      if (options.method == 'GET') {
        expect(options.cancelToken, isNull);
        badgeReads.add(options);
        return _json({
          'name': '$_documentRoot/users/$_documentId',
          'fields': FirestoreValueCodec.encodeFields({
            'statistics': {'not_seen_notif': seenWrites.isEmpty ? 7 : 0},
          }),
        });
      }
      if (options.method == 'PATCH') {
        expect(options.cancelToken, isNull);
        seenWrites.add(options);
        return _json({
          'name': '$_documentRoot/users/$_documentId',
          'fields': <String, dynamic>{},
        });
      }
    }
    unexpected.add(options);
    return _json({
      'error': {'message': 'unexpected fixture input'},
    }, status: 503);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _frames(WidgetTester tester, {int count = 8}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('Arabic inbox aborts only retired page reads and preserves retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final storage = MemoryStorageService();
    final secrets = _MemorySecrets(storage)..seed('first-owner');
    final transport = _Transport();
    final dio = Dio()..httpClientAdapter = transport;
    addTearDown(() => dio.close(force: true));
    final service = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: secrets,
      firestore: FirestoreRestClient(dio: dio),
    );
    final account = _ReadyAccount();
    expect((await service.restoreCachedSession()).profile?.uid, 'first-owner');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          secureTokenStorageProvider.overrideWithValue(secrets),
          animeWitcherAccountServiceProvider.overrideWithValue(service),
          animeWitcherAccountControllerProvider.overrideWith(() => account),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AnimeWitcherAccountScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('الإشعارات، 7 غير مشاهدة'), findsOneWidget);
    final inbox = find.byType(AnimeWitcherNotificationsScreen);
    final refresh = find.byTooltip('تحديث').hitTestable();
    final error = find.text('تعذر تحميل الإشعارات');
    final retry = find.text('إعادة المحاولة');
    Finder row(String label) => find.textContaining(label).hitTestable();
    Future<void> open() async {
      await tester.tap(find.byKey(_bellKey).hitTestable());
      await _frames(tester);
    }

    void page(int index, {required String owner, String? cursor}) {
      final query = transport.queries[index];
      expect(query.authorization, 'Bearer fixture-$owner');
      expect(query.cursor, cursor);
      expect(query.structured['limit'], animeWitcherNotificationPageSize);
      expect(query.structured['from'], [
        {'collectionId': 'notifications'},
      ]);
      expect(query.structured['orderBy'], [
        {
          'field': {'fieldPath': 'date'},
          'direction': 'DESCENDING',
        },
        {
          'field': {'fieldPath': '__name__'},
          'direction': 'DESCENDING',
        },
      ]);
      expect(query.options.cancelToken == null, _stock);
    }

    await open();
    expect(inbox, findsOneWidget);
    expect(Directionality.of(tester.element(inbox)), TextDirection.rtl);
    expect(transport.queries, hasLength(1));
    page(0, owner: 'first-owner');
    transport.queries[0].respond('initial', 'المستخدم الأول');
    await tester.pumpAndSettle();
    expect(row('المستخدم الأول 0'), findsOneWidget);
    expect(transport.seenWrites, hasLength(1));

    final loadMore = find.text('تحميل المزيد').hitTestable();
    final feed = find.descendant(of: inbox, matching: find.byType(ListView));
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: inbox, matching: find.byType(Scrollable)),
        )
        .position;
    // Exercise a real touch scroll; if a viewport offers an explicit paging
    // control before the threshold has fired, use that same visible button.
    for (
      var attempt = 0;
      attempt < 18 && transport.queries.length == 1;
      attempt++
    ) {
      if (loadMore.evaluate().isNotEmpty) {
        await tester.tap(loadMore);
      } else {
        await tester.drag(feed, const Offset(0, -500));
      }
      await _frames(tester, count: 2);
    }
    expect(
      transport.queries,
      hasLength(2),
      reason:
          'touch scroll offset=${scroll.pixels} max=${scroll.maxScrollExtent} '
          'moreButton=${loadMore.evaluate().length} error=${error.evaluate().length} '
          'unexpected=${transport.unexpected.map((call) => call.uri).toList()}',
    );
    // Drag flings can continue shifting a loaded scrollable. The append
    // remains deliberately held; let its scroll activity settle externally.
    await _frames(tester);
    page(
      1,
      owner: 'first-owner',
      cursor: '$_documentRoot/users/$_documentId/notifications/initial-19',
    );

    // The visible toolbar allows a full refresh while an append is held.
    await tester.tap(refresh);
    await _frames(tester);
    expect(transport.queries, hasLength(3));
    page(2, owner: 'first-owner');
    final retiredAppend = transport.queries[1];
    expect(retiredAppend.cancelled, _stock ? 0 : 1);
    retiredAppend.respond('append', 'متقاعد من التمرير');
    transport.queries[2].respond('fresh', 'تحديث حاضر', count: 3);
    await tester.pumpAndSettle();
    expect(row('تحديث حاضر 0'), findsOneWidget);
    expect(row('تحديث حاضر 1'), findsOneWidget);
    expect(row('تحديث حاضر 2'), findsOneWidget);
    expect(
      tester.getTopLeft(row('تحديث حاضر 0')).dy,
      lessThan(tester.getTopLeft(row('تحديث حاضر 1')).dy),
    );
    expect(row('متقاعد من التمرير'), findsNothing);
    expect(error, findsNothing);
    expect(transport.seenWrites, hasLength(2));

    // Retire the old identity even when both profiles use the same document.
    await tester.tap(refresh);
    await _frames(tester);
    expect(transport.queries, hasLength(4));
    page(3, owner: 'first-owner');
    final retiredOwner = transport.queries[3];
    secrets.seed('replacement-owner');
    account.replace(await service.restoreCachedSession());
    await _frames(tester);
    expect(transport.queries, hasLength(5));
    page(4, owner: 'replacement-owner');
    expect(retiredOwner.cancelled, _stock ? 0 : 1);
    retiredOwner.respond('oldowner', 'خصوصية قديمة');
    transport.queries[4].respond('newowner', 'الحساب البديل', count: 2);
    await tester.pumpAndSettle();
    expect(row('الحساب البديل 0'), findsOneWidget);
    expect(row('خصوصية قديمة'), findsNothing);
    expect(error, findsNothing);
    expect(transport.seenWrites, hasLength(3));

    await tester.tap(refresh);
    await _frames(tester);
    expect(transport.queries, hasLength(6));
    page(5, owner: 'replacement-owner');
    final abandoned = transport.queries[5];
    await tester.tap(find.byType(AppBackButton).hitTestable());
    await tester.pumpAndSettle();
    expect(inbox, findsNothing);
    expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
    expect(abandoned.cancelled, _stock ? 0 : 1);
    abandoned.respond('abandoned', 'مسار مغلق');
    await tester.pumpAndSettle();
    expect(error, findsNothing);
    expect(transport.seenWrites, hasLength(3));

    // A new navigation loads immediately; a genuine current error still has
    // the same visible retry, unlike any retired owner/cancellation.
    await open();
    expect(transport.queries, hasLength(7));
    page(6, owner: 'replacement-owner');
    transport.queries[6].fail();
    await tester.pumpAndSettle();
    expect(error, findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
    expect(transport.seenWrites, hasLength(3));
    await tester.tap(retry.hitTestable());
    await _frames(tester);
    expect(transport.queries, hasLength(8));
    page(7, owner: 'replacement-owner');
    transport.queries[7].respond('retry', 'إعادة ناجحة', count: 1);
    await tester.pumpAndSettle();
    expect(row('إعادة ناجحة 0'), findsOneWidget);
    expect(error, findsNothing);

    final retired = [retiredAppend, retiredOwner, abandoned];
    final fresh = [
      for (final i in [0, 2, 4, 6, 7]) transport.queries[i],
    ];
    for (final query in retired) {
      expect(query.delivered, _stock ? 1 : 0);
      expect(query.deliveredBytes, _stock ? query.offeredBytes : 0);
    }
    for (final query in fresh) {
      expect(query.cancelled, 0);
      expect(query.delivered, 1);
      expect(query.deliveredBytes, query.offeredBytes);
    }
    expect(
      transport.seenWrites.map((request) => request.headers['Authorization']),
      [
        'Bearer fixture-first-owner',
        'Bearer fixture-first-owner',
        'Bearer fixture-replacement-owner',
        'Bearer fixture-replacement-owner',
      ],
    );
    expect(transport.unexpected, isEmpty);
    expect(tester.takeException(), isNull);
    debugPrint(
      'INBOX_PAGE_RETIREMENT queries=${transport.queries.length} '
      'seen=${transport.seenWrites.length} badges=${transport.badgeReads.length} '
      'cancelled=${retired.fold<int>(0, (n, q) => n + q.cancelled)} '
      'retired_delivered=${retired.fold<int>(0, (n, q) => n + q.delivered)} '
      'retired_bytes=${retired.fold<int>(0, (n, q) => n + q.deliveredBytes)} '
      'retired_offered=${retired.fold<int>(0, (n, q) => n + q.offeredBytes)} '
      'fresh_bytes=${fresh.fold<int>(0, (n, q) => n + q.deliveredBytes)}',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
