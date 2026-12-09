import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_BROADCAST_FALLBACK_STOCK');

final class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

ResponseBody _json(Object data, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

Map<String, Object> _str(String value) => {'stringValue': value};

Map<String, Object> _fields(Map<String, Object> fields) => {
  'mapValue': {'fields': fields},
};

final class _FireRequest {
  _FireRequest(this.options);

  final RequestOptions options;
  final payload = Completer<Uint8List>();
  int cancelled = 0;
  int delivered = 0;
  int wireBytes = 0;
  int offeredBytes = 0;

  String get day {
    final request = options.data as Map;
    final query = request['structuredQuery'] as Map;
    final filter = ((query['where'] as Map)['fieldFilter'] as Map);
    return (filter['value'] as Map)['stringValue'] as String;
  }

  void release(String label, {int count = 12}) {
    final data = jsonEncode([
      for (var index = 0; index < count; index++)
        {
          'document': {
            'name':
                'projects/fixture/databases/(default)/documents/anime_list/$label-$index',
            'fields': {
              'name': _str('$label $index'),
              'show_time': _str(day),
              'type': _str('مسلسل'),
              'details': _fields({
                'state': _str('مستمر'),
                'description': _str('نص وصف للتجربة' * 8),
              }),
            },
          },
        },
    ]);
    final bytes = Uint8List.fromList(utf8.encode(data));
    offeredBytes = bytes.length;
    payload.complete(bytes);
  }
}

// Deterministic transport only; actual Dio dispatch, cancellation, JSON
// decoding, native provider fallback, and Flutter card construction run.
final class _Transport implements HttpClientAdapter {
  final requests = <_FireRequest>[];
  final queries = <RequestOptions>[];
  final unexpected = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await requestStream?.drain<void>();
    final uri = options.uri;
    if (uri.path.contains('Settings/constants') &&
        uri.host.contains('firestore')) {
      return _json({
        'fields': {
          'search_settings': _fields({
            'app_id_v3': _str('AWFIXTURE'),
            'api_key': _str('fixture-search'),
            'browse_api_key': _str('fixture-browse'),
            'is_search_active': {'booleanValue': true},
          }),
        },
      });
    }
    if (uri.path.endsWith('/indexes/series/query')) {
      queries.add(options);
      return _json({'message': 'simulated unavailable'}, status: 503);
    }
    if (uri.path.endsWith(':runQuery')) {
      final request = _FireRequest(options);
      requests.add(request);
      final payload = request.payload.future;
      final data = await (cancelFuture == null
          ? payload
          : Future.any<Uint8List>([
              payload,
              cancelFuture.then<Uint8List>((_) {
                request.cancelled++;
                throw options.cancelToken!.cancelError!;
              }),
            ]));
      request.delivered++;
      return ResponseBody(
        Stream.value(data).map((chunk) {
          request.wireBytes += chunk.length;
          return chunk;
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (uri.path.endsWith('/indexes/Settings/constants')) return _json({});
    unexpected.add(uri);
    return _json({}, status: 503);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _frames(WidgetTester tester) async {
  for (var frame = 0; frame < 8; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder get _scheduleLink => find.text('جدول البث').hitTestable();

void main() {
  testWidgets(
    'actual Arabic More route cancels only retired Firestore schedule fallback',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final storage = MemoryStorageService();
      final transport = _Transport();
      final dio = Dio()..httpClientAdapter = transport;
      addTearDown(() => dio.close(force: true));
      final provider = AnimeWitcherNativeProvider(
        dio,
        SettingsRepository(storage),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeProviderProvider.overrideWithValue(provider),
            storageServiceProvider.overrideWithValue(storage),
            animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MoreScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_scheduleLink);
      await _frames(tester);

      final route = find.byType(BroadcastScheduleScreen);
      final container = ProviderScope.containerOf(tester.element(route));
      expect(Directionality.of(tester.element(route)), TextDirection.rtl);
      expect(transport.requests, hasLength(1));
      // A transient 503 exhausts the four SDK hosts before fallback.
      expect(transport.queries, hasLength(4));

      final retired = transport.requests.single;
      final day = retired.day;
      if (!_stock) {
        expect(
          retired.options.cancelToken,
          same(transport.queries.first.cancelToken),
        );
      } else {
        expect(retired.options.cancelToken, isNull);
      }

      // A revision replaces an in-flight page, but settled pages still use
      // the route's normal cache on a neutral revision.
      final revision = container.read(accountDataRevisionProvider.notifier);
      revision.bump();
      await _frames(tester);
      expect(transport.queries, hasLength(8));
      expect(transport.requests, hasLength(2));
      expect(transport.queries.first.cancelToken!.isCancelled, isTrue);
      expect(retired.cancelled, _stock ? 0 : 1);
      final fresh = transport.requests.last;
      expect(fresh.day, day);
      expect(fresh.cancelled, 0);
      fresh.release('نتيجة');
      await tester.pumpAndSettle();
      expect(find.text('نتيجة 0').hitTestable(), findsWidgets);
      expect(find.text('تعذر تحميل جدول البث'), findsNothing);
      expect(fresh.wireBytes, fresh.offeredBytes);
      final before = tester.element(find.text('نتيجة 0').hitTestable().first);

      retired.release('قديم');
      await tester.pumpAndSettle();
      expect(find.text('قديم 0'), findsNothing);
      expect(retired.delivered, _stock ? 1 : 0);
      expect(retired.wireBytes, _stock ? retired.offeredBytes : 0);
      revision.bump();
      await tester.pumpAndSettle();
      expect(transport.queries, hasLength(8));
      expect(transport.requests, hasLength(2));
      expect(
        tester.element(find.text('نتيجة 0').hitTestable().first),
        same(before),
      );

      // Leave during an actual pull-to-refresh of the visible day. There
      // must not be an error/retry surfaced or an extra Firestore call.
      await tester.dragFrom(const Offset(195, 225), const Offset(0, 365));
      await _frames(tester);
      expect(transport.requests, hasLength(3));
      final closed = transport.requests.last;
      expect(closed.day, day);
      expect(closed.cancelled, 0);

      await tester.tap(find.byType(AppBackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(route, findsNothing);
      expect(find.byType(MoreScreen), findsOneWidget);
      expect(transport.queries.last.cancelToken!.isCancelled, isTrue);
      expect(closed.cancelled, _stock ? 0 : 1);
      closed.release('مغلق');
      await tester.pumpAndSettle();
      expect(closed.delivered, _stock ? 1 : 0);
      expect(closed.wireBytes, _stock ? closed.offeredBytes : 0);
      expect(find.text('تعذر تحميل جدول البث'), findsNothing);
      expect(transport.queries, hasLength(12));
      expect(transport.requests, hasLength(3));
      expect(transport.unexpected, isEmpty);
      expect(tester.takeException(), isNull);

      debugPrint(
        'BROADCAST_FALLBACK_CANCEL requests=${transport.requests.length} '
        'cancelled=${retired.cancelled + closed.cancelled} '
        'retired_delivered=${retired.delivered + closed.delivered} '
        'retired_bytes=${retired.wireBytes + closed.wireBytes} '
        'retired_offered=${retired.offeredBytes + closed.offeredBytes} '
        'fresh_bytes=${fresh.wireBytes}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
