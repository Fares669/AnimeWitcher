import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firebase_functions_rest_client.dart';
import 'package:animewitcher/core/account/firebase_storage_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/notifications/presentation/animewitcher_notifications_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _first = 'أول إشعار';
const _second = 'ثاني إشعار';
const _third = 'ثالث إشعار';
const _fresh = 'إشعار المالك الجديد';

String _path(String id, {String owner = 'inert-a'}) =>
    'users/$owner/notifications/$id';

AnimeWitcherNotification _item(
  String id,
  String name, {
  String owner = 'inert-a',
  bool viewed = false,
}) => AnimeWitcherNotification(
  path: _path(id, owner: owner),
  type: 'anime_comment_reply',
  clicked: viewed,
  actorName: name,
);

final class _AccountFixture extends AnimeWitcherAccountService {
  _AccountFixture(MemoryStorageService store)
    : this._(store, Dio()..httpClientAdapter = _BlockedTransport());

  _AccountFixture._(MemoryStorageService store, Dio transport)
    : super(
        storage: store,
        secureStorage: SecureTokenStorage(store),
        auth: FirebaseAuthRestClient(dio: transport, apiKey: 'inert'),
        firestore: FirestoreRestClient(dio: transport),
        cloudStorage: FirebaseStorageRestClient(dio: transport),
        functions: FirebaseFunctionsRestClient(dio: transport),
      );

  String owner = 'inert-a';
  final inbox = <String, List<AnimeWitcherNotification>>{
    'inert-a': [
      _item('one', _first),
      _item('two', _second),
      _item('three', _third, viewed: true),
    ],
    'inert-b': [_item('new', _fresh, owner: 'inert-b')],
  };
  final writes = <({String action, String path})>[];
  Future<void> Function(String)? holdDelete;
  String? failedDelete;
  int openAttempts = 0;

  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: owner,
      uid: owner,
      signInMethod: AnimeWitcherSignInMethod.email,
    ),
  );

  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) async => AnimeWitcherNotificationPage(
    items: List.of(inbox[owner]!),
    cursor: null,
    hasMore: false,
  );

  @override
  Future<void> markNotificationsSeen(String profileId) async {}

  @override
  Future<int> loadNotificationCount() async => 0;

  @override
  Future<AnimeWitcherComment?> loadNotificationTarget(
    AnimeWitcherNotification notification,
  ) async {
    openAttempts++;
    return null;
  }

  @override
  Future<void> markNotificationClicked(String path) async {
    writes.add((action: 'read', path: path));
  }

  @override
  Future<void> deleteNotification(String path) async {
    writes.add((action: 'delete', path: path));
    await holdDelete?.call(path);
    if (path == failedDelete) throw StateError('inert delete rejection');
  }
}

final class _BlockedTransport implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => throw StateError('Unexpected transport in inert inbox fixture');

  @override
  void close({bool force = false}) {}
}

final class _ControllerFixture extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;

  void replace(AnimeWitcherAccountSnapshot snapshot) {
    state = AsyncData(snapshot);
  }
}

Future<({ProviderContainer container, _AccountFixture account})> _open(
  WidgetTester tester, {
  double scale = 1,
  Locale locale = const Locale('ar'),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = scale == 1
      ? const Size(390, 720)
      : const Size(320, 550);
  addTearDown(tester.view.reset);
  final memory = MemoryStorageService();
  final service = _AccountFixture(memory);
  final container = ProviderContainer(
    overrides: [
      animeWitcherAccountServiceProvider.overrideWithValue(service),
      animeWitcherAccountControllerProvider.overrideWith(
        _ControllerFixture.new,
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.createDarkTheme(null),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: navigator!,
        ),
        home: const AnimeWitcherNotificationsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container: container, account: service);
}

Finder _row(String id, {String owner = 'inert-a'}) =>
    find.byKey(ValueKey(_path(id, owner: owner)));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await fonts.load();
  });

  testWidgets(
    'selection taps do not open notifications and marks unread rows once',
    (tester) async {
      final (:account, container: _) = await _open(tester);
      await tester.longPress(_row('one'));
      await tester.pumpAndSettle();
      expect(find.text('المحددة: 1'), findsOneWidget);
      final checked = find.byIcon(Icons.check_box_rounded);
      expect(checked, findsOneWidget);
      await _tap(tester, _row('two'));
      expect(find.text('المحددة: 2'), findsOneWidget);
      await _tap(tester, find.text('تحديد المعروض'));
      expect(find.text('المحددة: 3'), findsOneWidget);
      expect(checked, findsNWidgets(3));
      expect(account.openAttempts, 0);
      await _tap(tester, find.text('تعيين كمقروء'));
      expect(account.writes, [
        (action: 'read', path: _path('one')),
        (action: 'read', path: _path('two')),
      ]);
      expect(find.byTooltip('إلغاء التحديد'), findsNothing);
      expect(find.byIcon(Icons.circle), findsNothing);
      expect(_row('three'), findsOneWidget);
    },
  );

  testWidgets(
    'cancel is inert and partial deletion retries only the rejected row',
    (tester) async {
      final (:account, container: _) = await _open(tester);
      await _tap(tester, find.byTooltip('خيارات الإشعار').first);
      await _tap(tester, find.text('تحديد'));
      await _tap(tester, _row('two'));
      await _tap(tester, find.text('حذف'));
      expect(find.text('حذف الإشعارات المحددة؟'), findsOneWidget);
      await _tap(tester, find.text('إلغاء'));
      expect(account.writes, isEmpty);
      expect(find.text('المحددة: 2'), findsOneWidget);
      account.failedDelete = _path('two');
      await _tap(tester, find.text('حذف'));
      await _tap(tester, find.text('حذف المحدد'));
      expect(_row('one'), findsNothing);
      expect(_row('two'), findsOneWidget);
      expect(_row('three'), findsOneWidget);
      expect(find.text('المحددة: 1'), findsOneWidget);
      expect(
        find.text('تعذّر تنفيذ العملية على الإشعارات المتبقية.'),
        findsOneWidget,
      );
      account.failedDelete = null;
      await _tap(tester, find.text('إعادة المحاولة'));
      await _tap(tester, find.text('حذف المحدد'));
      expect(account.writes, [
        (action: 'delete', path: _path('one')),
        (action: 'delete', path: _path('two')),
        (action: 'delete', path: _path('two')),
      ]);
      expect(_row('two'), findsNothing);
      expect(_row('three'), findsOneWidget);
      expect(find.byTooltip('إلغاء التحديد'), findsNothing);
    },
  );

  testWidgets('a replacement owner retires the remaining bulk writes', (
    tester,
  ) async {
    final (:account, :container) = await _open(tester);
    final firstWrite = Completer<void>();
    account.holdDelete = (_) => firstWrite.future;
    await tester.longPress(_row('one'));
    await tester.pumpAndSettle();
    await _tap(tester, _row('two'));
    await _tap(tester, find.text('حذف'));
    await _tap(tester, find.text('حذف المحدد'));
    expect(find.text('جارٍ تطبيق التغيير…'), findsOneWidget);
    expect(account.writes.single.path, _path('one'));
    account.owner = 'inert-b';
    final controller = container.read(
      animeWitcherAccountControllerProvider.notifier,
    ) as _ControllerFixture;
    controller.replace(account.snapshot);
    await tester.pumpAndSettle();
    firstWrite.complete();
    await tester.pumpAndSettle();
    expect(account.writes, [(action: 'delete', path: _path('one'))]);
    expect(_row('one'), findsNothing);
    expect(_row('two'), findsNothing);
    expect(_row('new', owner: 'inert-b'), findsOneWidget);
    expect(find.text('جارٍ تطبيق التغيير…'), findsNothing);
    expect(find.byTooltip('إلغاء التحديد'), findsNothing);
  });

  testWidgets('selection keeps compact Arabic actions and the list reachable', (
    tester,
  ) async {
    final (:account, container: _) = await _open(tester, scale: 2.8);
    await tester.longPress(_row('one'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('تحديد المعروض'));
    expect(find.text('المحددة: 3'), findsOneWidget);
    final action = find.text('تعيين كمقروء');
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(ListView)).height, greaterThan(48));
    await _tap(tester, action);
    expect(account.writes.length, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'English inbox bulk controls localize selection, delete confirmation and retry',
    (tester) async {
      final (:account, container: _) = await _open(
        tester,
        locale: const Locale('en'),
      );
      // The old single-notification menu and its payload are outside this change.
      await _tap(tester, find.byTooltip('خيارات الإشعار').first);
      await _tap(tester, find.text('Select'));
      expect(find.byTooltip('Cancel selection'), findsOneWidget);
      expect(find.text('Selected: 1'), findsOneWidget);
      await _tap(tester, find.text('Select all loaded'));
      expect(find.text('Selected: 3'), findsOneWidget);
      await _tap(tester, find.text('Deselect all loaded'));
      await _tap(tester, _row('one'));
      expect(find.text('Mark as read'), findsOneWidget);
      await _tap(tester, find.text('Delete'));
      expect(find.text('Delete selected notifications?'), findsOneWidget);
      expect(find.text('This deletion cannot be undone.'), findsOneWidget);
      await _tap(tester, find.text('Cancel'));
      expect(account.writes, isEmpty);
      account.failedDelete = _path('one');
      await _tap(tester, find.text('Delete'));
      await _tap(tester, find.text('Delete selected'));
      expect(
        find.text('Could not update the remaining notifications.'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(_row('one'), findsOneWidget);
      expect(account.inbox['inert-a']!.first.actorName, _first);
    },
    skip: !AppLocalizations.supportedLocales.contains(const Locale('en')),
  );
}
