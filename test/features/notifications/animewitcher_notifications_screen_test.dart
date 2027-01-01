import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/rendering.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/features/notifications/presentation/animewitcher_notifications_screen.dart';
import 'package:animewitcher/features/settings/presentation/animewitcher_profile_screen.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/debug_shots.dart';
import '../../support/test_fonts.dart';

class _Service extends AnimeWitcherAccountService {
  _Service()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );
  bool fail = false;
  bool failWrite = false;
  bool failSeen = false;
  bool more = false;
  final cursors = <FirestoreDocument?>[];
  List<AnimeWitcherNotification> nextItems = [];
  int seen = 0;
  int loads = 0;
  int deleted = 0;
  int clicked = 0;
  int targetLoads = 0;
  final profileLoads = <String>[];
  Completer<void>? deleting;
  Completer<void>? marking;
  int badge = 7;
  int badgeLoads = 0;
  AnimeWitcherComment? target;
  List<AnimeWitcherComment> replies = [];
  AnimeWitcherAccountException? targetError;
  String user = 'p';
  Completer<AnimeWitcherNotificationPage>? pending;
  List<AnimeWitcherNotification> items = [];
  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: user,
      uid: user,
      signInMethod: AnimeWitcherSignInMethod.email,
    ),
  );
  @override
  Future<int> loadNotificationCount() async {
    badgeLoads++;
    return badge;
  }

  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) async {
    loads++;
    cursors.add(cursor);
    if (fail) throw Exception('offline');
    if (pending != null) return pending!.future;
    return AnimeWitcherNotificationPage(
      items: cursor == null ? items : nextItems,
      cursor: const FirestoreDocument(
        id: 'n',
        path: 'users/p/notifications/n',
        fields: {},
      ),
      hasMore: cursor == null && more,
    );
  }

  @override
  Future<void> markNotificationsSeen(String profileId) async {
    seen++;
    if (failSeen) throw Exception('offline');
  }

  @override
  Future<void> markNotificationClicked(String path) async {
    if (failWrite) throw Exception('offline');
    await marking?.future;
    clicked++;
  }

  @override
  Future<void> deleteNotification(String path) async {
    if (failWrite) throw Exception('offline');
    await deleting?.future;
    deleted++;
  }

  @override
  Future<AnimeWitcherComment?> loadNotificationTarget(
    AnimeWitcherNotification notification,
  ) async {
    targetLoads++;
    if (targetError != null) throw targetError!;
    return target;
  }

  @override
  Future<AnimeWitcherPublicProfile?> loadPublicProfile(String documentId) async {
    profileLoads.add(documentId);
    return AnimeWitcherPublicProfile(
      documentId: documentId,
      userName: 'Notification sender',
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async =>
      AnimeWitcherCommentPage(items: replies, cursor: null, hasMore: false);
}

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

AnimeWitcherNotification _item() => AnimeWitcherNotification.fromDocument(
  const FirestoreDocument(
    id: 'n',
    path: 'users/p/notifications/n',
    fields: {
      'type': 'review_like',
      'user': {'name': 'سارة'},
    },
  ),
);
Widget _app(
  _Service service, {
  Widget home = const AnimeWitcherNotificationsScreen(),
  NotificationService? toasts,
  Key? screenBoundary,
  ThemeData? theme,
  Locale? locale,
}) => ProviderScope(
  overrides: [
    animeWitcherAccountServiceProvider.overrideWithValue(service),
    animeWitcherAccountControllerProvider.overrideWith(_Account.new),
    if (toasts != null) notificationServiceProvider.overrideWithValue(toasts),
  ],
  child: MaterialApp(
    theme: theme ?? ThemeData.dark(),
    locale: locale,
    localizationsDelegates: locale == null
        ? null
        : AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
    builder: screenBoundary == null
        ? null
        : (context, child) =>
              RepaintBoundary(key: screenBoundary, child: child),
  ),
);
typedef _RowParts = ({Text message, Text time, CircleAvatar avatar, Card card});

const _stockReplay = bool.fromEnvironment('AW_C19_NOTIFICATIONS_STOCK');

void main() {
  testWidgets('notification avatar opens the actor, not the content', (
    tester,
  ) async {
    final service = _Service()
      ..items = [
        AnimeWitcherNotification.fromDocument(
          const FirestoreDocument(
            id: 'sender-notification',
            path: 'users/p/notifications/sender-notification',
            fields: {
              'type': 'review_like',
              'user_id': 'verified-actor',
              'user': {'name': 'سارة'},
            },
          ),
        ),
      ]
      ..target = const AnimeWitcherComment(
        id: 'parent',
        path: 'anime_list/a/reviews/parent',
        text: 'Original review',
        userId: 'p',
        userName: 'Recipient',
        likes: 0,
        replies: 0,
        spoiler: false,
      );
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();

    final avatarLink = find.byKey(const ValueKey('animewitcher-profile-link'));
    expect(avatarLink, findsOneWidget);
    await tester.longPress(avatarLink);
    await tester.pumpAndSettle();
    expect(find.byTooltip('إلغاء التحديد'), findsOneWidget);
    expect(avatarLink, findsNothing);
    await tester.tap(find.byTooltip('إلغاء التحديد'));
    await tester.pumpAndSettle();
    expect(avatarLink, findsOneWidget);
    await tester.tap(avatarLink);
    await tester.pumpAndSettle();
    final profile = tester.widget<AnimeWitcherProfileScreen>(
      find.byType(AnimeWitcherProfileScreen),
    );
    expect(profile.profileId, 'verified-actor');
    expect(service.profileLoads, contains('verified-actor'));
    expect(service.targetLoads, 0);
    expect(service.clicked, 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('سارة'));
    await tester.pumpAndSettle();
    expect(find.text('Original review'), findsOneWidget);
    expect(service.targetLoads, 1);
    expect(service.clicked, 1);
  });

  testWidgets('notification bell announces unread count in the chosen locale', (
    tester,
  ) async {
    final service = _Service();
    const screen = Scaffold(body: AccountNotificationsButton());
    await tester.pumpWidget(
      _app(service, home: screen, locale: const Locale('en')),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Notifications, 7 unread'), findsOneWidget);
    expect(find.byTooltip('الإشعارات، 7 غير مشاهدة'), findsNothing);

    await tester.pumpWidget(
      _app(service, home: screen, locale: const Locale('ar')),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('الإشعارات، 7 غير مشاهدة'), findsOneWidget);
    expect(find.byTooltip('Notifications, 7 unread'), findsNothing);

    service.badge = 0;
    ProviderScope.containerOf(
      tester.element(find.byType(AccountNotificationsButton)),
    ).invalidate(accountNotificationCountProvider);
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _app(service, home: screen, locale: const Locale('en')),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Notifications'), findsOneWidget);
  });

  testWidgets(
    'notification status and actions switch languages without changing actor',
    (tester) async {
      final service = _Service()..items = [_item()];
      await tester.pumpWidget(_app(service, locale: const Locale('en')));
      await tester.pumpAndSettle();
      expect(find.text('Notifications'), findsOneWidget);
      expect(
        find.text('سارة liked your review', findRichText: true),
        findsOneWidget,
      );
      expect(find.byTooltip('Notification options'), findsOneWidget);
      await tester.pumpWidget(_app(service, locale: const Locale('ar')));
      await tester.pumpAndSettle();
      expect(find.text('الإشعارات'), findsOneWidget);
      expect(
        find.text('سارة أعجب بـمراجعتك', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.text('سارة liked your review', findRichText: true),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'C025 the inbox distinguishes unread without relying on surface color',
    (tester) async {
      final service = _Service()..items = [_item()];
      await tester.pumpWidget(_app(service));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('غير مقروء')), findsOneWidget);
      expect(find.byIcon(Icons.circle), findsOneWidget);
      await tester.tap(find.byTooltip('خيارات الإشعار'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تمت المشاهدة'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('غير مقروء')), findsNothing);
      expect(find.byIcon(Icons.circle), findsNothing);
      expect(service.clicked, 1);
    },
  );

  testWidgets('C026 undated inbox entry has no phantom timestamp line', (
    tester,
  ) async {
    final service = _Service()..items = [_item()];
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(Card), matching: find.text('')),
      findsNothing,
    );
  });

  testWidgets(
    'C027 pending menu operation does not move or rewrap notification content',
    (tester) async {
      final service = _Service()
        ..items = [_item()]
        ..marking = Completer<void>();
      await tester.pumpWidget(_app(service));
      await tester.pumpAndSettle();
      final column = find.descendant(
        of: find.byType(Card),
        matching: find.byType(Column),
      );
      final before = tester.getRect(column);
      await tester.tap(find.byTooltip('خيارات الإشعار'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تمت المشاهدة'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final after = tester.getRect(column);
      service.marking!.complete();
      await tester.pumpAndSettle();
      expect(after, before);
    },
  );

  testWidgets(
    'C028 long notification remains readable with large type on a narrow phone',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 780);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final service = _Service()
        ..items = [
          const AnimeWitcherNotification(
            path: 'users/p/notifications/long',
            type: 'manga_comment_reply',
            clicked: false,
            actorName: 'ليان',
            contextName: 'رحلة إلى مدينة الغيوم',
          ),
        ];
      const shot = ValueKey('inbox-large-type');
      final artifacts = debugShotDirectory();
      await tester.runAsync(() async {
        await TestFonts.loadFamily(AppTheme.appFontFamily, [
          for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
            'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
        ]);
        await TestFonts.loadFamily('MaterialIcons', [
          TestFonts.materialFont('MaterialIcons-Regular.otf'),
        ]);
      });
      await tester.pumpWidget(
        _app(
          service,
          theme: AppTheme.createLightTheme(null),
          screenBoundary: shot,
        ),
      );
      await tester.pumpAndSettle();
      if (artifacts != null)
        await tester.runAsync(() async {
          final image = await tester
              .renderObject<RenderRepaintBoundary>(find.byKey(shot))
              .toImage(pixelRatio: 2);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            File('${artifacts.path}/inbox-large-type.png')
                .writeAsBytesSync(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      final rich = find.descendant(
        of: find.byType(Card),
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains('ليان'),
        ),
      );
      expect(
        tester.renderObject<RenderParagraph>(rich).didExceedMaxLines,
        isFalse,
      );
    },
  );

  testWidgets('unavailable target uses the shared error pill, not a SnackBar', (
    tester,
  ) async {
    final service = _Service()..items = [_item()];
    final toasts = NotificationService();
    addTearDown(toasts.clearToasts);
    await tester.pumpWidget(_app(service, toasts: toasts));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('سارة'));
    await tester.pump();
    expect(toasts.toasts.single.message, 'المحتوى غير متاح أو تم حذفه');
    expect(toasts.toasts.single.type, ToastType.error);
    expect(find.byType(SnackBar), findsNothing);
    toasts.clearToasts();
  });
  for (final reason in {
    'notification-target-reference': 'رابط الإشعار غير صالح أو غير مدعوم',
    'notification-target-hidden': 'هذا المحتوى غير متاح للعرض حالياً',
    'notification-target-content': 'تعذر قراءة محتوى التعليق أو المراجعة',
  }.entries) {
    testWidgets('target failure ${reason.key} uses safe precise feedback', (
      tester,
    ) async {
      final service = _Service()
        ..items = [_item()]
        ..targetError = AnimeWitcherAccountException(
          reason.key,
          'private path/token must not be shown',
        );
      final toasts = NotificationService();
      addTearDown(toasts.clearToasts);
      await tester.pumpWidget(_app(service, toasts: toasts));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('سارة'));
      await tester.pump();
      expect(toasts.toasts.single.message, reason.value);
      expect(service.clicked, 0);
      toasts.clearToasts();
    });
  }
  testWidgets('seen-counter error uses shared pill and retains retry', (
    tester,
  ) async {
    final service = _Service()..failSeen = true;
    final toasts = NotificationService();
    addTearDown(toasts.clearToasts);
    await tester.pumpWidget(_app(service, toasts: toasts));
    await tester.pumpAndSettle();
    final toast = toasts.toasts.single;
    expect(toast.message, 'تعذر تحديث عداد الإشعارات');
    expect(toast.type, ToastType.error);
    expect(toast.actionLabel, 'إعادة المحاولة');
    expect(toast.onAction, isNotNull);
    expect(find.byType(SnackBar), findsNothing);
    service.failSeen = false;
    toast.onAction!();
    await tester.pump();
    expect(service.seen, 2);
    toasts.clearToasts();
  });
  testWidgets('initial error does not reset seen; retry displays empty inbox', (
    tester,
  ) async {
    final service = _Service()..fail = true;
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();
    expect(service.seen, 0);
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    service.fail = false;
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    expect(find.text('لا يوجد إشعارات'), findsOneWidget);
    expect(service.seen, 1);
  });
  testWidgets(
    'seen resets after displayed results without marking rows clicked',
    (tester) async {
      final service = _Service()..items = [_item()];
      await tester.pumpWidget(_app(service));
      await tester.pumpAndSettle();
      expect(find.textContaining('سارة'), findsOneWidget);
      expect(service.seen, 1);
      expect(service.clicked, 0);
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تمت المشاهدة'));
      await tester.pumpAndSettle();
      expect(service.clicked, 1);
      expect(find.textContaining('سارة'), findsOneWidget);
    },
  );
  testWidgets('marking one notification retains other loaded inbox rows', (
    tester,
  ) async {
    final service = _Service()
      ..items = [
        _item(),
        for (var index = 1; index < animeWitcherNotificationPageSize; index++)
          AnimeWitcherNotification(
            path: 'users/p/notifications/row-$index',
            type: 'review_like',
            clicked: false,
            actorName: 'قارئ $index',
          ),
      ];
    final write = Completer<void>();
    service.marking = write;
    addTearDown(() {
      if (!write.isCompleted) write.complete();
    });
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();
    final selected = find.byKey(const ValueKey('users/p/notifications/n'));
    final neighbor = find.byKey(const ValueKey('users/p/notifications/row-1'));
    final selectedCard = find.descendant(
      of: selected,
      matching: find.byType(Card),
    );
    final neighborCard = find.descendant(
      of: neighbor,
      matching: find.byType(Card),
    );
    final loadedBeforeAction = service.loads;
    final before = tester.widget<Card>(selectedCard).color;
    final neighborBefore = tester.widget<Card>(neighborCard).color;
    final menu = find.descendant(
      of: selected,
      matching: find.byIcon(Icons.more_vert_rounded),
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('تمت المشاهدة'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.clicked, 0);
    expect(tester.widget<Card>(selectedCard).color, before);
    expect(tester.widget<Card>(neighborCard).color, neighborBefore);
    write.complete();
    await tester.pumpAndSettle();
    expect(service.clicked, 1);
    expect(service.loads, loadedBeforeAction);
    expect(tester.widget<Card>(selectedCard).color, isNot(before));
    expect(tester.widget<Card>(neighborCard).color, neighborBefore);
    expect(find.textContaining('سارة'), findsOneWidget);
    expect(find.textContaining('قارئ 1'), findsWidgets);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('تمت المشاهدة'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed deletion leaves notification and shows retryable error', (
    tester,
  ) async {
    final service = _Service()
      ..items = [_item()]
      ..failWrite = true;
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await tester.pumpAndSettle();
    expect(find.textContaining('سارة'), findsOneWidget);
    expect(service.deleted, 0);
    service.failWrite = false;
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await tester.pumpAndSettle();
    expect(find.text('لا يوجد إشعارات'), findsOneWidget);
    expect(service.deleted, 1);
  });
  testWidgets('pagination appends and refresh restarts the cursor', (
    tester,
  ) async {
    final second = AnimeWitcherNotification.fromDocument(
      const FirestoreDocument(
        id: 'n2',
        path: 'users/p/notifications/n2',
        fields: {
          'type': 'review_reply',
          'user': {'name': 'ثان'},
        },
      ),
    );
    final service = _Service()
      ..items = [_item()]
      ..more = true
      ..nextItems = [second];
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تحميل المزيد'));
    await tester.pumpAndSettle();
    expect(find.textContaining('سارة'), findsOneWidget);
    expect(find.textContaining('ثان'), findsOneWidget);
    expect(service.cursors.last, isNotNull);
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pumpAndSettle();
    expect(service.cursors.last, isNull);
    expect(find.textContaining('ثان'), findsNothing);
  });
  for (final review in [false, true]) {
    testWidgets(
      'opening ${review ? 'review' : 'comment'} shows parent even without replies',
      (tester) async {
        final service = _Service()
          ..items = [_item()]
          ..target = AnimeWitcherComment(
            id: 'c',
            path: 'anime_list/a/${review ? 'reviews' : 'comments'}/c',
            text: 'النص الأصلي',
            userId: 'actor',
            userName: 'الكاتب',
            likes: 0,
            replies: 0,
            spoiler: false,
          );
        await tester.pumpWidget(_app(service));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('سارة'));
        await tester.pumpAndSettle();
        expect(find.text('النص الأصلي'), findsOneWidget);
        expect(find.text('لا توجد ردود بعد.'), findsOneWidget);
        expect(service.clicked, 1);
      },
    );
  }
  testWidgets(
    'notification parent and marked reply can be revealed independently',
    (tester) async {
      final service = _Service()
        ..items = [_item()]
        ..target = const AnimeWitcherComment(
          id: 'c',
          path: 'anime_list/a/comments/c',
          text: 'نص حرق مخفي',
          userId: 'actor',
          userName: 'الكاتب',
          likes: 0,
          replies: 1,
          spoiler: true,
        )
        ..replies = [
          const AnimeWitcherComment(
            id: 'r',
            path: 'anime_list/a/comments/c/replies/r',
            text: 'مفاجأة من الحلقة',
            userId: 'reader',
            userName: 'القارئ',
            likes: 0,
            replies: 0,
            spoiler: true,
          ),
        ];
      await tester.pumpWidget(_app(service));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('سارة'));
      await tester.pumpAndSettle();
      expect(find.text('نص حرق مخفي'), findsNothing);
      expect(find.text('مفاجأة من الحلقة'), findsNothing);
      await tester.tap(find.text('تعليق يحتوي على حرق — اضغط للعرض'));
      await tester.pumpAndSettle();
      expect(find.text('نص حرق مخفي'), findsOneWidget);
      expect(find.text('مفاجأة من الحلقة'), findsNothing);
      await tester.tap(find.text('رد يحتوي على حرق — إظهار'));
      await tester.pumpAndSettle();
      expect(find.text('مفاجأة من الحلقة'), findsOneWidget);
    },
  );
  testWidgets('refresh cannot race an unfinished deletion', (tester) async {
    final service = _Service()
      ..items = [_item()]
      ..deleting = Completer<void>();
    await tester.pumpWidget(_app(service));
    await tester.pumpAndSettle();
    final loads = service.loads;
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester
        .widget<MouseDragRefreshIndicator>(
          find.byType(MouseDragRefreshIndicator),
        )
        .onRefresh();
    expect(service.loads, loads);
    service.deleting!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('سارة'), findsNothing);
    expect(find.text('لا يوجد إشعارات'), findsOneWidget);
  });
  testWidgets(
    'badge opens the shared inbox and refreshes its count on return',
    (tester) async {
      final service = _Service();
      await tester.pumpWidget(
        _app(service, home: const Scaffold(body: AccountNotificationsButton())),
      );
      await tester.pumpAndSettle();
      expect(find.text('7'), findsOneWidget);
      await tester.tap(find.byType(AccountNotificationsButton));
      await tester.pumpAndSettle();
      expect(find.byType(AnimeWitcherNotificationsScreen), findsOneWidget);
    },
  );
  testWidgets(
    'account change cannot show old results or reset new account badge',
    (tester) async {
      final service = _Service()
        ..pending = Completer<AnimeWitcherNotificationPage>();
      await tester.pumpWidget(_app(service));
      await tester.pump();
      service.user = 'other';
      service.pending!.complete(
        AnimeWitcherNotificationPage(
          items: [_item()],
          cursor: null,
          hasMore: false,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('سارة'), findsNothing);
      expect(service.seen, 0);
    },
  );
  testWidgets(
    'badge to inbox preserves Arabic presentation while writes are pending',
    (tester) async {
      tester.view.physicalSize = const Size(460, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final notice = List.generate(
        6,
        (i) => AnimeWitcherNotification(
          path: 'users/p/notifications/n$i',
          type: 'review_like',
          clicked: false,
          actorName: 'المستخدم رقم ${i + 1}',
          contextName: 'الحلقة ${i + 1}',
          date: DateTime(2023, 11, i + 1, 12),
        ),
      );
      final service = _Service()
        ..items = notice
        ..marking = Completer<void>()
        ..deleting = Completer<void>();
      const screenBoundary = ValueKey('notification-inbox-pixel-boundary');
      await tester.pumpWidget(
        _app(
          service,
          home: const Scaffold(body: AccountNotificationsButton()),
          screenBoundary: screenBoundary,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('7'), findsOneWidget);
      await tester.tap(find.byType(AccountNotificationsButton));
      await tester.pumpAndSettle();

      Map<String, _RowParts> visibleRows(
        Iterable<AnimeWitcherNotification> rows,
      ) {
        final result = <String, _RowParts>{};
        for (final item in rows) {
          final row = find.byKey(ValueKey(item.path));
          expect(row.hitTestable(), findsOneWidget);
          final text = tester.widgetList<Text>(
            find.descendant(of: row, matching: find.byType(Text)),
          );
          final message = text.singleWhere((x) => x.textSpan != null);
          final time = text.singleWhere(
            (x) => x.data?.endsWith('/2023') ?? false,
          );
          final avatar = tester.widget<CircleAvatar>(
            find.descendant(of: row, matching: find.byType(CircleAvatar)),
          );
          final rowWidget = tester.widget(row);
          final card = rowWidget is Card
              ? rowWidget
              : tester.widget<Card>(
                  find.descendant(of: row, matching: find.byType(Card)),
                );
          expect(
            message.textSpan?.toPlainText(),
            '${item.actorName} أعجب بـمراجعتك • ${item.contextName}',
          );
          expect(time.data, endsWith('11/2023'));
          expect(Directionality.of(tester.element(row)), TextDirection.rtl);
          result[item.path] = (
            message: message,
            time: time,
            avatar: avatar,
            card: card,
          );
        }
        double? previous;
        for (final item in rows) {
          final top = tester.getTopLeft(find.byKey(ValueKey(item.path))).dy;
          if (previous != null) expect(top, greaterThan(previous));
          previous = top;
        }
        return result;
      }

      Future<void> act(AnimeWitcherNotification item, String label) async {
        final row = find.byKey(ValueKey(item.path));
        await tester.tap(
          find.descendant(
            of: row,
            matching: find.byType(PopupMenuButton<String>),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<String> pixels() async {
        final renderer = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(screenBoundary),
        );
        final digest = await tester.runAsync(() async {
          final image = await renderer.toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            return sha256.convert(data.buffer.asUint8List()).toString();
          } finally {
            image.dispose();
          }
        });
        return digest!;
      }

      final first = visibleRows(notice);
      final initialPixels = await pixels();
      expect(service.seen, 1);
      expect(service.loads, 1);
      final firstColor = first[notice.first.path]!.card.color;
      await act(notice.first, 'تمت المشاهدة');
      final duringRead = visibleRows(notice);
      expect(service.clicked, 0);
      expect(
        find.descendant(
          of: find.byKey(ValueKey(notice.first.path)),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      final refreshButton = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'تحديث',
      );
      expect(tester.widget<IconButton>(refreshButton).onPressed, isNull);
      service.marking!.complete();
      await tester.pumpAndSettle();
      final afterRead = visibleRows(notice);
      expect(service.clicked, 1);
      expect(afterRead[notice.first.path]!.card.color, isNot(firstColor));
      final readPixels = await pixels();

      await act(notice.last, 'حذف');
      final duringDelete = visibleRows(notice);
      expect(service.deleted, 0);
      service.deleting!.complete();
      await tester.pumpAndSettle();
      final afterDelete = visibleRows(notice.take(5));
      expect(service.deleted, 1);
      expect(find.byKey(ValueKey(notice.last.path)), findsNothing);
      final deletePixels = await pixels();
      expect(readPixels, isNot(initialPixels));
      expect(deletePixels, isNot(readPixels));

      var messages = 0;
      var avatars = 0;
      var timestamps = 0;
      var unchangedCards = 0;
      for (final (before, after) in [
        (first, duringRead),
        (duringRead, afterRead),
        (afterRead, duringDelete),
        (duringDelete, afterDelete),
      ]) {
        for (final e in after.entries) {
          final old = before[e.key]!;
          if (!identical(old.message, e.value.message)) messages++;
          if (!identical(old.avatar, e.value.avatar)) avatars++;
          if (!identical(old.time, e.value.time)) timestamps++;
          if (old.card.color == e.value.card.color) unchangedCards++;
        }
      }
      debugPrint(
        'C19_NOTIFICATIONS messages=$messages avatars=$avatars '
        'timestamps=$timestamps unchangedColors=$unchangedCards '
        'initial=$initialPixels read=$readPixels delete=$deletePixels',
      );
      expect(messages, _stockReplay ? 23 : 0);
      expect(avatars, _stockReplay ? 23 : 0);
      expect(timestamps, 23);
      expect(unchangedCards, 22);

      expect(service.loads, 1);
      expect(service.seen, 1);
      service.items = [
        AnimeWitcherNotification(
          path: notice.first.path,
          type: 'review_reply',
          clicked: false,
          actorName: 'اسم بعد التحديث',
        ),
        ...notice.skip(1).take(4),
      ];
      await tester.tap(refreshButton);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('اسم بعد التحديث رد على مراجعتك'),
        findsOneWidget,
      );
      expect(find.textContaining(notice.first.actorName), findsNothing);
      expect(service.loads, 2);
      expect(service.seen, 2);
      final beforeReturn = service.badgeLoads;
      service.badge = 8;
      Navigator.of(tester.element(find.byType(AnimeWitcherNotificationsScreen)))
          .pop();
      await tester.pumpAndSettle();
      expect(service.badgeLoads, greaterThan(beforeReturn));
      expect(find.text('8'), findsOneWidget);
      final badgeLoads = service.badgeLoads;
      service.badge = 9;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(service.badgeLoads, badgeLoads + 1);
      expect(find.text('9'), findsOneWidget);
    },
  );
}
