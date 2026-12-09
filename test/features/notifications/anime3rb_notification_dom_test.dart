import 'dart:convert';

import 'package:animewitcher/core/account/anime3rb_account_models.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/anime3rb_livewire.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/settings/presentation/widgets/anime3rb_account_section.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

final _origin = Uri.parse('https://local-notifications.invalid');
const _cookie = 'fixture=offline-session';
const _component = 'notification.index-notifications';
const _olderSnapshot = '{"memo":{"id":"notice-test"}}';
const _panel = '''
    <script type="application/json">{"text":"<a href='/inert-json'>نص برمجي</a>"}</script>
    <a href="/episode/one?quality=sd&amp;tab=all" class="hover unread">رفع الحلقة <b>الأولى</b></a>
    <div><a href="/episode/two"><span class="bg-blue-500"></span>   إشعار &amp; ثانٍ  </a></div>
    <a href="/episode/three">إشعار عادي</a>
    <a href="#">لا إشعارات</a>
    <a href="/toc-hidden-name">لا إشعارات</a>
    <!-- <a href="/inert-comment">نص داخل تعليق</a> -->
''';
const _fetched = '''
    <section><a href="/from-lazy">إشعار جديد من الاستجابة</a></section>
''';

String _page({
  String content = _panel,
  bool lazy = false,
  bool missingSnapshot = false,
  String root = 'div',
  String extraAttribute = '',
}) =>
    '''<!doctype html>
<html dir="rtl">
  <head>
    <meta name="csrf-token" content="csrf-local-test">
    <script data-update-uri="/test-livewire"></script>
  </head>
  <body>
    <nav><a href="/unrelated">تنقل الملف الشخصي</a></nav>
    <form action="/logout"></form>
    <main>
      <$root wire:name="$_component"
          ${missingSnapshot ? '' : "wire:snapshot='$_olderSnapshot'"}
          ${lazy ? "x-intersect=\"\$wire.__lazyLoad('offline-lazy-payload')\"" : ''}
          $extraAttribute>
        $content
      </$root>
      <footer><a href="/after">ذيل الصفحة خارج المكون</a></footer>
    </main>
  </body>
</html>''';

class _SessionStorage extends SecureTokenStorage {
  _SessionStorage() : super(MemoryStorageService());

  String raw = const Anime3rbAccountSession(
    sessionCookie: _cookie,
    profile: Anime3rbProfile(
      accountId: 'local-id',
      userSlug: 'local-slug',
      displayName: 'المستخدم التجريبي',
      unreadNotifications: 3,
    ),
    updatedAtMillis: 1700000000000,
  ).encode();

  @override
  Future<String?> read(String key) async =>
      key == kAnime3rbSessionStorageKey ? raw : null;

  @override
  Future<void> write(String key, String value) async {
    expect(key, kAnime3rbSessionStorageKey);
    raw = value;
  }
}

class _OfflineTransport implements Anime3rbTransport {
  _OfflineTransport({
    required this.page,
    this.lazyHtml,
    this.getStatus = 200,
    this.getFinalUri,
    this.postStatus = 200,
  });

  String page;
  final String? lazyHtml;
  final int getStatus;
  final Uri? getFinalUri;
  final int postStatus;
  final calls = <(String, String)>[];

  @override
  Future<Anime3rbHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
    bool inspectMedia = false,
    CancelToken? cancelToken,
    String operation = 'get',
  }) async {
    expect(uri, _origin.resolve('/user/profile'));
    expect(headers['Cookie'], _cookie);
    calls.add(('GET', operation));
    return Anime3rbHttpResponse(
      statusCode: getStatus,
      body: page,
      finalUri: getFinalUri ?? uri,
    );
  }

  @override
  Future<Anime3rbHttpResponse> post(
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool followRedirects = true,
    CancelToken? cancelToken,
    String operation = 'post',
  }) async {
    expect(uri, _origin.resolve('/test-livewire'));
    expect(headers['Cookie'], _cookie);
    expect(headers['X-CSRF-TOKEN'], 'csrf-local-test');
    expect(headers['Referer'], _origin.resolve('/user/profile').toString());
    final decoded = jsonDecode(body as String) as Map;
    final component = (decoded['components'] as List).single as Map;
    expect(decoded['_token'], 'csrf-local-test');
    expect(component['snapshot'], _olderSnapshot);
    expect(component['updates'], isEmpty);
    final operationCall = (component['calls'] as List).single as Map;
    final method = operationCall['method'] as String;
    expect(operationCall['path'], '');
    if (method == '__lazyLoad') {
      expect(operation, 'account_notifications_lazy');
      expect(operationCall['params'], ['offline-lazy-payload']);
    } else {
      expect(method, 'read');
      expect(operation, 'account_notifications_read');
      expect(operationCall['params'], isEmpty);
    }
    calls.add(('POST', method));
    return Anime3rbHttpResponse(
      statusCode: postStatus,
      body: jsonEncode({
        'components': [
          {
            'snapshot': _olderSnapshot,
            'effects': {if (lazyHtml != null) 'html': lazyHtml},
          },
        ],
      }),
      finalUri: uri,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected fixture request: ${invocation.memberName}');
}

List<(String, String, String?, bool)> _rows(
  List<Anime3rbNotificationItem> rows,
) => [for (final row in rows) (row.id, row.title, row.url, row.unread)];

Future<List<Anime3rbNotificationItem>> _load(_OfflineTransport transport) =>
    HttpAnime3rbAccountBackend(
      transport,
      origin: _origin,
    ).fetchNotifications('  $_cookie  ');

List<(String, String, String?, bool)> get _knownRows => [
  (
    '0_/episode/one?quality=sd&tab=all',
    'رفع الحلقة الأولى',
    _origin.resolve('/episode/one?quality=sd&tab=all').toString(),
    true,
  ),
  (
    '1_/episode/two',
    'إشعار & ثانٍ',
    _origin.resolve('/episode/two').toString(),
    true,
  ),
  (
    '2_/episode/three',
    'إشعار عادي',
    _origin.resolve('/episode/three').toString(),
    false,
  ),
];

void main() {
  test(
    'profile component excludes siblings, inert scripts, and empty entries',
    () async {
      final transport = _OfflineTransport(page: _page());
      expect(_rows(await _load(transport)), _knownRows);
      expect(transport.calls, [('GET', 'account_notifications_page')]);
    },
  );

  for (final html in <String?>[null, '', _fetched]) {
    test(
      'lazy response preserves null/empty/content contract: ${html?.length}',
      () async {
        final transport = _OfflineTransport(
          page: _page(lazy: true),
          lazyHtml: html,
        );
        final actual = _rows(await _load(transport));
        if (html == null) {
          expect(actual, _knownRows);
        } else if (html.isEmpty) {
          expect(actual, isEmpty);
        } else {
          expect(actual, [
            (
              '0_/from-lazy',
              'إشعار جديد من الاستجابة',
              _origin.resolve('/from-lazy').toString(),
              false,
            ),
          ]);
        }
        expect(transport.calls, [
          ('GET', 'account_notifications_page'),
          ('POST', '__lazyLoad'),
        ]);
      },
    );
  }

  test(
    'unusual component root keeps its own anchor; missing snapshot stays empty',
    () async {
      final unusual = _OfflineTransport(
        page: _page(
          content: 'إشعار في الجذر',
          root: 'a',
          extraAttribute: 'href="/root-link" class="unread"',
        ),
      );
      expect(_rows(await _load(unusual)), [
        (
          '0_/root-link',
          'إشعار في الجذر',
          _origin.resolve('/root-link').toString(),
          true,
        ),
      ]);
      final missing = _OfflineTransport(page: _page(missingSnapshot: true));
      expect(await _load(missing), isEmpty);
      expect(missing.calls, [('GET', 'account_notifications_page')]);
    },
  );

  test(
    'auth and rate-limit failures are not converted to fallback rows',
    () async {
      for (final transport in [
        _OfflineTransport(page: _page(), getStatus: 401),
        _OfflineTransport(
          page: _page(),
          getFinalUri: _origin.resolve('/login'),
        ),
      ]) {
        await expectLater(
          _load(transport),
          throwsA(isA<Anime3rbAuthRequiredException>()),
        );
        expect(transport.calls, [('GET', 'account_notifications_page')]);
      }
      final failed = _OfflineTransport(
        page: _page(lazy: true),
        postStatus: 429,
      );
      await expectLater(
        _load(failed),
        throwsA(isA<Anime3rbRateLimitException>()),
      );
      expect(failed.calls, [
        ('GET', 'account_notifications_page'),
        ('POST', '__lazyLoad'),
      ]);
    },
  );

  testWidgets(
    'real Arabic Anime3rb settings dialog preserves badges and explicit read',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 850);
      addTearDown(tester.view.reset);
      final transport = _OfflineTransport(page: _page());
      final storage = _SessionStorage();
      final service = Anime3rbAccountService(
        tokenStorage: storage,
        backend: HttpAnime3rbAccountBackend(transport, origin: _origin),
      );
      addTearDown(service.dispose);
      await service.restoreSession();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            anime3rbAccountServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Directionality(
                textDirection: TextDirection.rtl,
                child: SingleChildScrollView(child: Anime3rbAccountSection()),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('3 إشعار غير مقروء'), findsOneWidget);
      expect(transport.calls, isEmpty);
      await tester.tap(find.text('إشعارات Anime3rb'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      Finder inside(Finder child) =>
          find.descendant(of: dialog, matching: child);
      expect(dialog, findsOneWidget);
      expect(inside(find.text('رفع الحلقة الأولى')), findsOneWidget);
      expect(inside(find.text('إشعار & ثانٍ')), findsOneWidget);
      expect(inside(find.text('إشعار عادي')), findsOneWidget);
      expect(
        inside(find.byIcon(Icons.notifications_active_rounded)),
        findsNWidgets(2),
      );
      expect(
        inside(find.byIcon(Icons.notifications_none_rounded)),
        findsOneWidget,
      );
      expect(inside(find.text('تنقل الملف الشخصي')), findsNothing);
      expect(transport.calls, [('GET', 'account_notifications_page')]);
      expect(service.profile?.unreadNotifications, 3);
      await tester.tap(find.text('تحديد الكل كمقروء'));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(transport.calls, [
        ('GET', 'account_notifications_page'),
        ('GET', 'account_notifications_read_page'),
        ('POST', 'read'),
      ]);
      expect(service.profile?.unreadNotifications, 0);
      expect(find.text('عرض إشعارات الحساب'), findsOneWidget);
      expect(
        Anime3rbAccountSession.tryDecode(storage.raw)
            ?.profile
            .unreadNotifications,
        0,
      );
      expect(tester.takeException(), isNull);
      debugPrint('ANIME3RB_NOTIFS_DIALOG rows=3 unread=2 reads=2 writes=1');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
