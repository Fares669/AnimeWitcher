import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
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
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:crypto/crypto.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/debug_shots.dart';
import '../../support/haptic_probe.dart';
import '../../support/memory_storage_service.dart';

const _first = 'أول إشعار';
const _second = 'ثاني إشعار';
const _third = 'ثالث إشعار';
const _fresh = 'إشعار المالك الجديد';
const _qaCanvas = ValueKey('inbox-render-canvas');
const _openRoute = ValueKey('open-qa-inbox');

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
  String? documentIdOverride;
  Future<AnimeWitcherComment?> Function(AnimeWitcherNotification)? holdOpen;
  int loads = 0;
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
      documentId: documentIdOverride ?? owner,
      uid: owner,
      signInMethod: AnimeWitcherSignInMethod.email,
    ),
  );

  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) async {
    loads++;
    return AnimeWitcherNotificationPage(
      items: List.of(inbox[owner]!),
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<void> markNotificationsSeen(String profileId) async {}

  @override
  Future<int> loadNotificationCount() async => 0;

  @override
  Future<AnimeWitcherComment?> loadNotificationTarget(
    AnimeWitcherNotification notification,
  ) async {
    openAttempts++;
    final hold = holdOpen;
    return hold == null ? null : await hold(notification);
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
  bool push = false,
  bool light = false,
  Size? viewport,
  List<AnimeWitcherNotification>? initialRows,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize =
      viewport ?? (scale == 1 ? const Size(390, 720) : const Size(320, 550));
  addTearDown(tester.view.reset);
  final memory = MemoryStorageService();
  final service = _AccountFixture(memory);
  if (initialRows != null) service.inbox['inert-a'] = initialRows;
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
        theme: light
            ? AppTheme.createLightTheme(null)
            : AppTheme.createDarkTheme(null),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: _qaCanvas, child: navigator!),
        ),
        home: push
            ? Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: IconButton(
                      key: _openRoute,
                      tooltip: 'Open inbox fixture',
                      icon: const Icon(Icons.notifications_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              const AnimeWitcherNotificationsScreen(),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            : const AnimeWitcherNotificationsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (push) {
    await tester.tap(find.byKey(_openRoute));
    await tester.pumpAndSettle();
  }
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

Future<void> _capture(WidgetTester tester, String filename) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  final canvas = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_qaCanvas),
  );
  await tester.runAsync(() async {
    final image = await canvas.toImage(pixelRatio: 2);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${dir.path}/$filename.png')
          .writeAsBytes(png.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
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
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets('pending row opens rebuild only affected inbox rows', (tester) async {
    const count = 6;
    String id(int i) => 'open-trace-$i';
    final (:account, :container) = await _open(
      tester,
      viewport: const Size(800, 1150),
      initialRows: [
        for (var i = 0; i < count; i++)
          AnimeWitcherNotification(
            path: _path(id(i)),
            type: 'anime_comment_reply',
            clicked: false,
            actorName: 'إشعار الاختبار $i',
            date: DateTime(2023, 11, i + 1, 12),
          ),
      ],
    );
    final rows = [for (var i = 0; i < count; i++) _row(id(i))];
    final elements = {for (final row in rows) tester.element(row)};
    final bounds = [for (final row in rows) tester.getRect(row)];
    final refresh = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == 'تحديث');
    final refreshBounds = tester.getRect(refresh);
    final position = tester.widget<ListView>(find.byType(ListView)).controller!.position;
    final offset = position.pixels;
    final toasts = container.read(notificationServiceProvider);
    final gates = <String, Completer<AnimeWitcherComment?>>{};
    account.holdOpen = (item) => gates[item.path]!.future;
    Completer<AnimeWitcherComment?> gateFor(int index) =>
        gates[_path(id(index))] = Completer<AnimeWitcherComment?>();
    Finder spinner(int i) => find.descendant(of: rows[i], matching: find.byType(CircularProgressIndicator));
    void expectFrame(Set<int> busy) {
      expect(tester.widget<IconButton>(refresh).onPressed == null, busy.isNotEmpty);
      expect(tester.getRect(refresh), refreshBounds);
      expect(position.pixels, offset);
      expect(find.byTooltip('إلغاء التحديد'), findsNothing);
      for (var i = 0; i < count; i++) {
        expect(rows[i].hitTestable(), findsOneWidget);
        expect(spinner(i), busy.contains(i) ? findsOneWidget : findsNothing);
        expect(tester.getRect(rows[i]), bounds[i]);
        expect(Directionality.of(tester.element(rows[i])), TextDirection.rtl);
      }
    }
    Future<String> pixels() async => (await tester.runAsync(() async {
      final canvas = tester.renderObject<RenderRepaintBoundary>(find.byKey(_qaCanvas));
      final frame = await canvas.toImage();
      try {
        final bytes = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(Uint8List.sublistView(bytes)).toString();
      } finally {
        frame.dispose();
      }
    }))!;
    Future<void> tick() => tester.pump(const Duration(milliseconds: 16));
    final idlePixels = await pixels();
    expectFrame({});
    var screenBuilds = 0;
    var rowBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (element.widget is AnimeWitcherNotificationsScreen) screenBuilds++;
      if (elements.contains(element)) rowBuilds++;
    };
    const rounds = 3;
    const baseline = bool.fromEnvironment('INBOX_OPEN_PENDING_BASELINE');
    try {
      for (var round = 0; round < rounds; round++) {
        final first = gateFor(0);
        final second = gateFor(1);
        final starts = account.openAttempts;
        await tester.tap(rows[0]);
        await tick();
        expect(account.openAttempts, starts + 1);
        expectFrame({0});
        await tester.tap(rows[0]);
        await tester.tap(refresh);
        await tester.longPress(rows[2]);
        await tick();
        expect(account.openAttempts, starts + 1);
        expect(account.loads, 1);
        expectFrame({0});
        await tester.tap(rows[1]);
        await tick();
        expect(account.openAttempts, starts + 2);
        expectFrame({0, 1});
        if (round == 0) {
          debugPrint('INBOX_OPEN_PENDING_PIXELS both=${await pixels()}');
        }
        first.complete(null);
        await tick();
        expectFrame({1});
        expect(toasts.toasts.last.message, 'المحتوى غير متاح أو تم حذفه');
        second.completeError(StateError('fixture target read failed'));
        await tester.pumpAndSettle();
        expectFrame({});
        expect(toasts.toasts.last.type, ToastType.error);
        expect(toasts.toasts.last.message, 'تعذر تنفيذ العملية، حاول مرة أخرى');
        expect(await pixels(), idlePixels);
      }
      const edges = rounds * 4;
      debugPrint('INBOX_OPEN_PENDING edges=$edges mounted=$count '
          'screen_builds=$screenBuilds row_builds=$rowBuilds idle=$idlePixels');
      expect(screenBuilds, baseline ? edges : 0);
      expect(rowBuilds, baseline ? edges * count : edges);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(account.writes, isEmpty);
    expect(account.loads, 1);
    await tester.pump(NotificationService.errorDuration);
    await tester.pumpAndSettle();
    final oldReply = gateFor(0);
    await tester.tap(rows[0]);
    await tick();
    expectFrame({0});
    account.documentIdOverride = 'inert-a';
    account.owner = 'inert-b';
    account.inbox['inert-b'] = [_item(id(0), _fresh)];
    final controller = container.read(animeWitcherAccountControllerProvider.notifier) as _ControllerFixture;
    controller.replace(account.snapshot);
    await tester.pumpAndSettle();
    expect(find.textContaining(_fresh), findsOneWidget);
    expect(find.textContaining('إشعار الاختبار'), findsNothing);
    expect(spinner(0), findsNothing);
    expect(tester.widget<IconButton>(refresh).onPressed, isNotNull);
    const lateTarget = AnimeWitcherComment(
      id: 'late', path: 'anime_list/a/comments/late', text: 'نتيجة قديمة',
      userId: 'former-owner', userName: 'كاتب', likes: 0, replies: 0, spoiler: false,
    );
    oldReply.complete(lateTarget);
    await tester.pumpAndSettle();
    expect(find.text('نتيجة قديمة'), findsNothing);
    expect(find.textContaining(_fresh), findsOneWidget);
    expect(account.writes, isEmpty);
    final disposedReply = gateFor(0);
    await tester.tap(rows[0]);
    await tick();
    expect(spinner(0), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    disposedReply.complete(lateTarget);
    await tester.pumpAndSettle();
    expect(account.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'inbox selection changes rebuild only affected rows and the summary',
    (tester) async {
      const count = 6;
      String id(int i) => 'trace-$i';
      final (:account, :container) = await _open(
        tester,
        viewport: const Size(800, 1150),
        initialRows: [
          for (var i = 0; i < count; i++)
            _item(id(i), 'إشعار الاختبار $i'),
        ],
      );
      final rows = [for (var i = 0; i < count; i++) _row(id(i))];
      for (final row in rows) {
        expect(row.hitTestable(), findsOneWidget);
      }
      await tester.longPress(rows[0].hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('المحددة: 1'), findsOneWidget);
      final checked = find.byIcon(Icons.check_box_rounded);
      expect(checked, findsOneWidget);
      final viewport = find.byType(ListView);
      final position = tester.widget<ListView>(viewport).controller!.position;
      final offset = position.pixels;
      final bounds = [for (final row in rows) tester.getRect(row)];
      final elements = {for (final row in rows) tester.element(row)};
      var screenBuilds = 0;
      var rowBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (element.widget is AnimeWitcherNotificationsScreen) screenBuilds++;
        if (elements.contains(element)) rowBuilds++;
      };
      const baseline = bool.fromEnvironment('INBOX_SELECTION_BASELINE');
      try {
        const toggles = 12;
        for (var i = 0; i < toggles; i++) {
          await tester.tap(rows[1].hitTestable());
          await tester.pumpAndSettle();
          final selectedCount = i.isEven ? 2 : 1;
          expect(find.text('المحددة: $selectedCount'), findsOneWidget);
          expect(checked, findsNWidgets(selectedCount));
          expect(
            find.descendant(of: rows[1], matching: checked),
            i.isEven ? findsOneWidget : findsNothing,
          );
          expect(position.pixels, offset);
          for (var r = 0; r < rows.length; r++) {
            expect(tester.getRect(rows[r]), bounds[r]);
          }
        }
        debugPrint(
          'INBOX_SELECTION_REBUILDS toggles=$toggles rows=$count '
          'screen_builds=$screenBuilds row_builds=$rowBuilds',
        );
        expect(screenBuilds, baseline ? toggles : 0);
        expect(rowBuilds, baseline ? toggles * count : toggles);
        expect(account.openAttempts, 0);
        expect(account.writes, isEmpty);

        // The first row is already selected. Select-all only changes the
        // other five rows; deselect-all changes all six.
        screenBuilds = 0;
        rowBuilds = 0;
        await tester.tap(find.text('تحديد المعروض'));
        await tester.pumpAndSettle();
        expect(find.text('المحددة: $count'), findsOneWidget);
        expect(checked, findsNWidgets(count));
        expect(screenBuilds, baseline ? 1 : 0);
        expect(rowBuilds, baseline ? count : count - 1);
        screenBuilds = 0;
        rowBuilds = 0;
        await tester.tap(find.text('إلغاء تحديد المعروض'));
        await tester.pumpAndSettle();
        expect(find.text('المحددة: 0'), findsOneWidget);
        expect(checked, findsNothing);
        expect(screenBuilds, baseline ? 1 : 0);
        expect(rowBuilds, count);

        await tester.tap(rows[2].hitTestable());
        await tester.pumpAndSettle();
        expect(find.text('المحددة: 1'), findsOneWidget);
        // Retire a real selection when the account changes; none of the
        // previous owner's selected rows/actions can leak into its inbox.
        account.owner = 'inert-b';
        final controller = container.read(
          animeWitcherAccountControllerProvider.notifier,
        ) as _ControllerFixture;
        controller.replace(account.snapshot);
        await tester.pumpAndSettle();
        for (final row in rows) {
          expect(row, findsNothing);
        }
        expect(_row('new', owner: 'inert-b'), findsOneWidget);
        expect(find.byTooltip('إلغاء التحديد'), findsNothing);
        expect(checked, findsNothing);
        expect(account.writes, isEmpty);
        expect(account.openAttempts, 0);
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'selection taps do not open notifications and marks unread rows once',
    (tester) async {
      final (:account, container: _) = await _open(tester);
      final haptics = recordHapticVibrations();
      await tester.longPress(_row('one'));
      await tester.pumpAndSettle();
      expect(find.text('المحددة: 1'), findsOneWidget);
      expect(haptics, [nativeLongPressImpact]);
      final checked = find.byIcon(Icons.check_box_rounded);
      expect(checked, findsOneWidget);
      await _tap(tester, _row('two'));
      expect(find.text('المحددة: 2'), findsOneWidget);
      expect(haptics, [nativeLongPressImpact]);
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
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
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

  testWidgets('editing a failed selection retires its old retry notice', (
    tester,
  ) async {
    final (:account, container: _) = await _open(tester);
    await tester.longPress(_row('one'));
    await tester.pumpAndSettle();
    await _tap(tester, _row('two'));
    account.failedDelete = _path('two');
    await _tap(tester, find.text('حذف'));
    await _tap(tester, find.text('حذف المحدد'));
    final notice = find.text('تعذّر تنفيذ العملية على الإشعارات المتبقية.');
    expect(notice, findsOneWidget);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.text('المحددة: 1'), findsOneWidget);

    // A new selection is a new command, not a retry of the old subset.
    await _tap(tester, _row('three'));
    expect(notice, findsNothing);
    expect(find.text('إعادة المحاولة'), findsNothing);
    expect(find.text('المحددة: 2'), findsOneWidget);
    account.failedDelete = null;
    await _tap(tester, find.text('حذف'));
    await _tap(tester, find.text('حذف المحدد'));
    expect(account.writes, [
      (action: 'delete', path: _path('one')),
      (action: 'delete', path: _path('two')),
      (action: 'delete', path: _path('two')),
      (action: 'delete', path: _path('three')),
    ]);
    expect(find.byTooltip('إلغاء التحديد'), findsNothing);
    expect(tester.takeException(), isNull);
  });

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
      await _tap(tester, find.byTooltip('Notification options').first);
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

  for (final light in [false, true]) {
    testWidgets(
      'Design QA: selected notification text is legible in ${light ? 'light' : 'dark'} theme',
      (tester) async {
        final (:account, container: _) = await _open(tester, light: light);
        final title = find.descendant(
          of: _row('one'),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is RichText &&
                widget.text.toPlainText().contains(_first),
          ),
        );
        final card = find.descendant(
          of: _row('one'),
          matching: find.byType(Card),
        );
        final originalInk = tester.widget<RichText>(title).text.style!.color;
        await tester.longPress(_row('one'));
        await tester.pumpAndSettle();
        final selectedInk = tester.widget<RichText>(title).text.style!.color!;
        final fill = tester.widget<Card>(card).color!;
        final levels = [
          fill.computeLuminance() + 0.05,
          selectedInk.computeLuminance() + 0.05,
        ]..sort();
        final contrast = levels.last / levels.first;
        debugPrint(
          'Selected inbox row ${light ? 'light' : 'dark'} contrast '
          '${contrast.toStringAsFixed(3)}:1',
        );
        await _capture(
          tester,
          'inbox-selection-normal-${light ? 'light' : 'dark'}-ar',
        );
        expect(contrast, greaterThanOrEqualTo(4.5));
        await _tap(tester, find.byTooltip('إلغاء التحديد'));
        expect(tester.widget<RichText>(title).text.style!.color, originalInk);
        expect(account.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'Design QA: RTL hardware Back clears multi-select before leaving the inbox',
    (tester) async {
      final (:account, container: _) = await _open(
        tester,
        push: true,
        scale: 2.8,
        viewport: const Size(320, 520),
      );
      final back = find.byType(AppBackButton);
      final chevron = find.descendant(
        of: back,
        matching: find.byIcon(Icons.arrow_back_ios_new_rounded),
      );
      expect(tester.getCenter(back).dx, lessThan(160));
      expect(Directionality.of(tester.element(chevron)), TextDirection.ltr);
      await tester.longPress(_row('one'));
      await tester.pumpAndSettle();
      expect(find.semantics.byLabel('المحددة: 1'), findsOne);
      await _capture(tester, 'inbox-selection-dark-ar');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AnimeWitcherNotificationsScreen), findsOneWidget);
      expect(find.byTooltip('إلغاء التحديد'), findsNothing);
      expect(account.writes, isEmpty);
      await _tap(tester, back);
      expect(find.byKey(_openRoute), findsOneWidget);
      expect(find.byType(AnimeWitcherNotificationsScreen), findsNothing);
    },
  );

  testWidgets(
    'Design QA: LTR Escape exits multi-select and keeps physical-left Back',
    (tester) async {
      final (:account, container: _) = await _open(
        tester,
        push: true,
        locale: const Locale('en'),
        light: true,
        scale: 2.2,
        viewport: const Size(320, 520),
      );
      final back = find.byType(AppBackButton);
      final chevron = find.descendant(
        of: back,
        matching: find.byIcon(Icons.arrow_back_ios_new_rounded),
      );
      expect(tester.getCenter(back).dx, lessThan(160));
      expect(Directionality.of(tester.element(chevron)), TextDirection.ltr);
      await tester.longPress(_row('one'));
      await tester.pumpAndSettle();
      final cancel = find.byTooltip('Cancel selection');
      expect(find.semantics.byLabel('Selected: 1'), findsOne);
      final cancelGlyph = find.descendant(
        of: cancel,
        matching: find.byIcon(Icons.close_rounded),
      );
      final node = Focus.of(tester.element(cancelGlyph));
      node.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      await tester.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      await _capture(tester, 'inbox-selection-light-en');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AnimeWitcherNotificationsScreen), findsOneWidget);
      expect(cancel, findsNothing);
      expect(account.writes, isEmpty);
      await _tap(tester, back);
      expect(find.byKey(_openRoute), findsOneWidget);
    },
    skip: !AppLocalizations.supportedLocales.contains(const Locale('en')),
  );

  testWidgets(
    'Design QA: compact failed deletion makes recovery visibly reachable',
    (tester) async {
      final (:account, container: _) = await _open(
        tester,
        push: true,
        scale: 3.2,
        viewport: const Size(320, 490),
      );
      await tester.longPress(_row('one'));
      await tester.pumpAndSettle();
      account.failedDelete = _path('one');
      await _tap(tester, find.text('حذف'));
      await _tap(tester, find.text('حذف المحدد'));
      final feedback = find.text('تعذّر تنفيذ العملية على الإشعارات المتبقية.');
      expect(feedback, findsOneWidget);
      final viewport = find.byType(SingleChildScrollView);
      final view = tester.getRect(viewport);
      final error = tester.getRect(feedback);
      debugPrint('Compact inbox error $error viewport=$view');
      await _capture(tester, 'inbox-failed-compact-ar');
      // At 320% the message can exceed the action viewport. It must start
      // on screen with the rest reachable, not have its opening clipped.
      expect(error.top, inInclusiveRange(view.top - 0.1, view.bottom));
      final availableHeight = error.height < view.height
          ? error.height
          : view.height;
      expect(error.intersect(view).height, closeTo(availableHeight, 0.1));
      await _tap(tester, find.text('إعادة المحاولة'));
      expect(find.text('حذف الإشعارات المحددة؟'), findsOneWidget);
      expect(account.writes.single.path, _path('one'));
      await _tap(tester, find.text('إلغاء'));
      expect(tester.takeException(), isNull);
    },
  );
}
