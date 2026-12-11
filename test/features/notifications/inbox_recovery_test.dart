import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/notifications/presentation/animewitcher_notifications_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/debug_shots.dart';
import '../../support/test_fonts.dart';

const _boundary = ValueKey('inbox-recovery-fixture');
const _account = AnimeWitcherAccountSnapshot(
  profile: AnimeWitcherProfile(
    documentId: 'owner',
    uid: 'owner',
    signInMethod: AnimeWitcherSignInMethod.email,
  ),
);
const _cursor = FirestoreDocument(
  id: 'last',
  path: 'users/owner/notifications/last',
  fields: {},
);
const _target = AnimeWitcherComment(
  id: 'comment',
  path: 'anime_list/a/comments/comment',
  text: 'نص التعليق',
  userId: 'test',
  userName: 'سارة',
  likes: 0,
  replies: 0,
  spoiler: false,
);

AnimeWitcherNotification _item(int i, {bool read = false}) =>
    AnimeWitcherNotification(
      path: 'users/owner/notifications/$i',
      type: 'anime_comment_reply',
      clicked: read,
      actorName: i == 0 ? 'مريم' : 'سليم $i',
      contextName: 'رحلة إلى مدينة الغيوم',
    );

class _Controller extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async => _account;
}

class _Inbox extends AnimeWitcherAccountService {
  _Inbox()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );
  final toasts = NotificationService();
  final cursors = <FirestoreDocument?>[];
  List<AnimeWitcherNotification> first = [_item(0)];
  bool more = false;
  bool fail = false;
  int deleted = 0, clicked = 0, seen = 0, opened = 0;
  Completer<AnimeWitcherNotificationPage>? read;
  Completer<void>? mutation;
  Completer<AnimeWitcherComment?>? lookup;

  @override
  AnimeWitcherAccountSnapshot get snapshot => _account;
  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) async {
    cursors.add(cursor);
    if (fail) throw StateError('offline');
    if (read != null) return read!.future;
    return AnimeWitcherNotificationPage(
      items: cursor == null ? first : [_item(42)],
      cursor: _cursor,
      hasMore: cursor == null && more,
    );
  }

  @override
  Future<void> markNotificationsSeen(String profileId) async {
    seen++;
  }

  @override
  Future<void> markNotificationClicked(String path) async {
    clicked++;
    await mutation?.future;
  }

  @override
  Future<void> deleteNotification(String path) async {
    deleted++;
    await mutation?.future;
  }

  @override
  Future<AnimeWitcherComment?> loadNotificationTarget(
    AnimeWitcherNotification notification,
  ) async {
    opened++;
    if (lookup != null) return lookup!.future;
    return _target;
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async =>
      const AnimeWitcherCommentPage(items: [], cursor: null, hasMore: false);
}

final _refresh = find.byTooltip('تحديث');
final _first = find.textContaining('مريم');
final _menu = find.byTooltip('خيارات الإشعار');
final _more = find.text('تحميل المزيد');
final _retry = find.text('إعادة المحاولة');
final _inbox = find.byType(AnimeWitcherNotificationsScreen);

Future<void> _open(
  WidgetTester t,
  _Inbox data, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool cold = false,
  FakeViewPadding padding = const FakeViewPadding(top: 24),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = padding;
  addTearDown(t.view.reset);
  addTearDown(data.toasts.clearToasts);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(_Controller.new),
        animeWitcherAccountServiceProvider.overrideWithValue(data),
        notificationServiceProvider.overrideWithValue(data.toasts),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createLightTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: _boundary,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Consumer(
          builder: (context, ref, _) {
            if (!cold) ref.watch(animeWitcherAccountControllerProvider);
            return Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const AnimeWitcherNotificationsScreen(),
                  ),
                ),
                child: const Text('فتح'),
              ),
            );
          },
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح'));
  await t.pumpAndSettle();
  expect(data.cursors, [null]);
}

Future<void> _shot(WidgetTester t, String name) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  await t.runAsync(() async {
    final image = await t
        .renderObject<RenderRepaintBoundary>(find.byKey(_boundary))
        .toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${dir.path}/$name.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _cover(WidgetTester t) async {
  unawaited(
    Navigator.of(t.element(_inbox)).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
      ),
    ),
  );
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> _delete(WidgetTester t) async {
  await t.tap(_menu);
  await t.pumpAndSettle();
  await t.tap(find.text('حذف'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await TestFonts.loadFamily(AppTheme.appFontFamily, [
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
    ]);
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });

  testWidgets(
    'Inbox bootstrap waits for the selected owner before its only page read',
    (t) async {
      final d = _Inbox();
      await _open(t, d, cold: true);
      expect(d.seen, 1);
      expect(_first, findsOneWidget);
    },
  );

  testWidgets('L035 narrow Arabic inbox title fits beside its single action', (
    t,
  ) async {
    await _open(t, _Inbox(), size: const Size(360, 780), scale: 1.75);
    await _shot(t, 'inbox-title-rtl-175');
    final heading = find.text('الإشعارات');
    expect(t.renderObject<RenderParagraph>(heading).didExceedMaxLines, isFalse);
    expect(
      t.getRect(heading).right,
      lessThanOrEqualTo(t.getRect(_refresh).left),
    );
    expect(_refresh.hitTestable(), findsOneWidget);
  });

  testWidgets(
    'L036 a tall inbox heading does not overlap the safe edge or cards',
    (t) async {
      await _open(t, _Inbox(), size: const Size(740, 380), scale: 3);
      final heading = t.getRect(find.text('الإشعارات'));
      final bar = t.getRect(find.byType(AppPageAppBar));
      expect(heading.top, greaterThanOrEqualTo(24));
      expect(heading.bottom, lessThanOrEqualTo(bar.bottom));
      expect(
        t.getRect(find.byType(Card)).top,
        greaterThanOrEqualTo(bar.bottom + 16),
      );
    },
  );

  testWidgets(
    'L037 notification actions and avatar stay inside landscape cutouts',
    (t) async {
      await _open(
        t,
        _Inbox(),
        size: const Size(740, 350),
        padding: const FakeViewPadding(left: 55, right: 40),
      );
      expect(t.getRect(_menu).left, greaterThanOrEqualTo(55));
      expect(
        t.getRect(find.byType(CircleAvatar)).right,
        lessThanOrEqualTo(700),
      );
    },
  );

  testWidgets(
    'L038 toolbar refresh keeps useful rows behind a visible busy state',
    (t) async {
      final d = _Inbox();
      await _open(t, d);
      d.read = Completer();
      await t.tap(_refresh);
      await t.pump();
      await _shot(t, 'inbox-refresh-pending');
      final retained = _first.evaluate().length;
      final busy = find
          .descendant(
            of: find.byType(AppPageAppBar),
            matching: find.byType(CircularProgressIndicator),
          )
          .evaluate()
          .length;
      d.read!.complete(
        AnimeWitcherNotificationPage(
          items: [_item(1)],
          cursor: null,
          hasMore: false,
        ),
      );
      await t.pumpAndSettle();
      expect((retained, busy), (1, 1));
      expect(_first, findsNothing);
      expect(find.textContaining('سليم 1'), findsOneWidget);
    },
  );

  testWidgets(
    'L039 failed refresh explains stale data beside a working cached item',
    (t) async {
      final d = _Inbox()..first = [_item(0), _item(1), _item(2)];
      await _open(t, d);
      d.fail = true;
      await t.tap(_refresh);
      await t.pumpAndSettle();
      await _shot(t, 'inbox-failed-refresh');
      expect(_first.hitTestable(), findsOneWidget);
      expect(find.text('تعذّر تحديث الإشعارات'), findsOneWidget);
      expect(_retry.hitTestable(), findsOneWidget);
      await t.tap(_first);
      await t.pumpAndSettle();
      expect(find.text('نص التعليق'), findsOneWidget);
      expect(d.seen, 1);
    },
  );

  testWidgets('L040 refresh failure preserves the current reading position', (
    t,
  ) async {
    final d = _Inbox()..first = List.generate(32, _item);
    await _open(t, d);
    final scroll = t.state<ScrollableState>(find.byType(Scrollable)).position;
    scroll.jumpTo(690);
    await t.pumpAndSettle();
    final prior = scroll.pixels;
    d.fail = true;
    await t.tap(_refresh);
    await t.pumpAndSettle();
    expect(prior, greaterThan(600));
    expect(scroll.pixels, prior);
    expect(_retry.hitTestable(), findsOneWidget);
  });

  testWidgets(
    'L041 pull during a toolbar refresh joins one read until it resolves',
    (t) async {
      final d = _Inbox();
      await _open(t, d);
      d.read = Completer();
      await t.tap(_refresh);
      await t.pump();
      var finished = false;
      final next = t
          .widget<MouseDragRefreshIndicator>(
            find.byType(MouseDragRefreshIndicator),
          )
          .onRefresh()
          .whenComplete(() => finished = true);
      await t.pump();
      final before = finished;
      d.read!.complete(
        AnimeWitcherNotificationPage(
          items: [_item(1)],
          cursor: null,
          hasMore: false,
        ),
      );
      await t.pumpAndSettle();
      await next;
      expect(before, isFalse);
      expect(d.cursors, [null, null]);
      expect(d.seen, 2);
    },
  );

  testWidgets(
    'L042 retry of cached refresh starts from the head, not its cursor',
    (t) async {
      final d = _Inbox()..more = true;
      await _open(t, d);
      d.fail = true;
      await t.tap(_refresh);
      await t.pumpAndSettle();
      d
        ..fail = false
        ..first = [_item(8)];
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(d.cursors, [null, null, null]);
      expect(find.textContaining('سليم 8'), findsOneWidget);
      expect(_first, findsNothing);
      expect(_more, findsOneWidget);
    },
  );

  testWidgets(
    'L043 authoritative empty refresh clears a formerly populated inbox',
    (t) async {
      final d = _Inbox();
      await _open(t, d);
      d.first = [];
      await t.tap(_refresh);
      await t.pumpAndSettle();
      expect(_first, findsNothing);
      expect(find.text('لا يوجد إشعارات'), findsOneWidget);
      expect(d.seen, 2);
    },
  );

  testWidgets(
    'L044 revisiting a read notification does not write clicked again',
    (t) async {
      final d = _Inbox()..first = [_item(0, read: true)];
      await _open(t, d);
      await t.tap(_first);
      await t.pumpAndSettle();
      expect(find.text('نص التعليق'), findsOneWidget);
      expect(d.opened, 1);
      expect(d.clicked, 0);
    },
  );

  testWidgets(
    'L045 a delayed target cannot redirect an unrelated foreground screen',
    (t) async {
      final d = _Inbox()..lookup = Completer();
      await _open(t, d);
      await t.tap(_first);
      await t.pump();
      await _cover(t);
      d.lookup!.complete(_target);
      await t.pumpAndSettle();
      expect(find.text('صفحة أخرى'), findsOneWidget);
      expect(d.clicked, 0);
      expect(d.opened, 1);
    },
  );

  testWidgets('L046 a late delete failure stays off a covering screen', (
    t,
  ) async {
    final d = _Inbox()..mutation = Completer();
    await _open(t, d);
    await _delete(t);
    await _cover(t);
    d.mutation!.completeError(StateError('fixture-only'));
    await t.pumpAndSettle();
    expect(d.deleted, 1);
    expect(d.toasts.toasts, isEmpty);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_first, findsOneWidget);
    expect(_menu.hitTestable(), findsOneWidget);
  });

  testWidgets(
    'L047 deleting the final loaded item leaves the older page reachable',
    (t) async {
      final d = _Inbox()..more = true;
      await _open(t, d);
      await _delete(t);
      await t.pumpAndSettle();
      expect(find.text('لا يوجد إشعارات'), findsNothing);
      expect(_more.hitTestable(), findsOneWidget);
      await t.tap(_more);
      await t.pumpAndSettle();
      expect(d.cursors, [null, _cursor]);
      expect(find.textContaining('سليم 42'), findsOneWidget);
    },
  );

  testWidgets(
    'L048 retry after deleting the last row still requests the failed append',
    (t) async {
      final d = _Inbox()..more = true;
      await _open(t, d);
      d.fail = true;
      await t.tap(_more);
      await t.pumpAndSettle();
      await _delete(t);
      await t.pumpAndSettle();
      d.fail = false;
      await t.tap(_retry);
      await t.pumpAndSettle();
      expect(d.cursors, [null, _cursor, _cursor]);
      expect(find.textContaining('سليم 42'), findsOneWidget);
      expect(_first, findsNothing);
    },
  );

  testWidgets(
    'L049 a retired popup cannot delete a replacement row with the same path',
    (t) async {
      final d = _Inbox();
      await _open(t, d);
      final menu = t.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      d.first = [_item(0, read: true)];
      await t.tap(_refresh);
      await t.pumpAndSettle();
      menu.onSelected!('delete');
      await t.pumpAndSettle();
      expect(d.deleted, 0);
      expect(_first, findsOneWidget);
    },
  );

  testWidgets(
    'L050 an already sent click is retained without late navigation',
    (t) async {
      final d = _Inbox()..mutation = Completer();
      await _open(t, d);
      await t.tap(_first);
      await t.pump();
      await _cover(t);
      d.mutation!.complete();
      await t.pumpAndSettle();
      expect(find.text('صفحة أخرى'), findsOneWidget);
      expect(d.clicked, 1);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('غير مقروء')), findsNothing);
      expect(_first, findsOneWidget);
    },
  );
}
