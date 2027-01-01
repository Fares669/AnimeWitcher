import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_discussion_report.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_replies_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_discussion_report_action.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/inert_account_sections.dart';
import '../../home/presentation/discovery/phone_render.dart';

const _canvas = ValueKey('discussion-report-capture');
const _commentFlag = 'الإبلاغ عن تعليق';
const _reviewFlag = 'الإبلاغ عن مراجعة';
const _replyFlag = 'الإبلاغ عن رد';
const _submit = 'إرسال البلاغ';
const _cancel = 'إلغاء';
const _offense = 'إساءة';
const _more = 'المزيد من الخيارات';

const _comment = AnimeWitcherComment(
  id: 'first',
  path: 'anime_list/fixture/comments/first',
  text: 'الحلقة الأخيرة كانت ممتازة، خصوصًا مشهد النهاية.',
  userId: 'reader-one',
  userName: 'نور',
  likes: 19,
  replies: 3,
  spoiler: false,
);

const _review = AnimeWitcherComment(
  id: 'review-one',
  path: 'anime_list/fixture/reviews/review-one',
  text: 'الحبكة متماسكة والشخصيات تتغير بشكل مقنع مع كل حلقة.',
  userId: 'reader-two',
  userName: 'ليان',
  likes: 24,
  replies: 2,
  spoiler: false,
);

const _ownReview = AnimeWitcherComment(
  id: 'my-review',
  path: 'anime_list/fixture/reviews/my-review',
  text: 'بداية هادئة لكن أحداث النصف الثاني كانت تستحق الانتظار.',
  userId: 'viewer',
  userName: 'سامي',
  likes: 8,
  replies: 1,
  spoiler: false,
);

const _reply = AnimeWitcherComment(
  id: 'response',
  path: 'anime_list/fixture/comments/first/replies/response',
  text: 'أتفق، الموسم الجديد فاجأني بعد الحلقة الثالثة.',
  userId: 'reader-two',
  userName: 'ليان',
  likes: 2,
  replies: 0,
  spoiler: false,
);

class _Reports extends AnimeWitcherAccountService {
  _Reports({required this.signedIn})
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final bool signedIn;
  final notifications = NotificationService();
  final opened = <String>[];
  final sent = <AnimeWitcherDiscussionReportReason>[];
  Future<void> Function()? response;

  @override
  bool get isSignedIn => signedIn;

  @override
  bool ownsComment(AnimeWitcherComment comment) =>
      signedIn && comment.userId == 'viewer';

  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: signedIn
        ? const AnimeWitcherProfile(
            documentId: 'viewer',
            uid: 'viewer-uid',
            signInMethod: AnimeWitcherSignInMethod.email,
            userName: 'سامي',
          )
        : null,
  );

  @override
  Future<void> Function(AnimeWitcherDiscussionReportReason) beginDiscussionReport(
    AnimeWitcherComment comment,
  ) {
    opened.add(comment.path);
    return (reason) async {
      sent.add(reason);
      await response?.call();
    };
  }

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async => AnimeWitcherCommentPage(
    items: target.isReviews ? const [_review, _ownReview] : const [_comment],
    cursor: null,
    hasMore: false,
  );

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async => const AnimeWitcherCommentPage(
    items: [_reply],
    cursor: null,
    hasMore: false,
  );
}

class _FixedAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

Future<_Reports> _page(
  WidgetTester t, {
  bool reviews = false,
  bool replies = false,
  bool signedIn = true,
  bool oceanCapture = false,
  ValueNotifier<AnimeWitcherComment>? overflowPost,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  t.view.padding = const FakeViewPadding(top: 44, bottom: 34);
  t.view.viewPadding = t.view.padding;
  addTearDown(t.view.reset);
  final service = _Reports(signedIn: signedIn);
  addTearDown(service.notifications.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        ...inertAccountSections(includeNative: false),
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        animeWitcherAccountControllerProvider.overrideWith(_FixedAccount.new),
        notificationServiceProvider.overrideWithValue(service.notifications),
      ],
      child: MaterialApp(
        theme: (oceanCapture
                ? AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                : AppTheme.createDarkTheme(null))
            .copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        builder: (context, child) =>
            RepaintBoundary(key: _canvas, child: child!),
        home: overflowPost != null
            ? Scaffold(
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ValueListenableBuilder<AnimeWitcherComment>(
                        valueListenable: overflowPost,
                        builder: (_, comment, _) =>
                            AnimeWitcherDiscussionReportAction(
                              comment: comment,
                              useOverflowMenu: true,
                            ),
                      ),
                      const AnimeWitcherDiscussionReportAction(
                        comment: _ownReview,
                        useOverflowMenu: true,
                      ),
                    ],
                  ),
                ),
              )
            : replies
            ? const AnimeWitcherRepliesScreen(parentComment: _comment)
            : AnimeWitcherCommentsScreen(
                target: AnimeWitcherCommentTarget(
                  collectionPath: reviews
                      ? 'anime_list/fixture/reviews'
                      : 'anime_list/fixture/comments',
                  sourceDocumentPath: 'anime_list/fixture',
                  title: 'مدينة الضباب',
                  kind: reviews
                      ? AnimeWitcherSocialKind.reviews
                      : AnimeWitcherSocialKind.comments,
                ),
              ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return service;
}

Future<void> _open(WidgetTester t, String title) async {
  await t.tap(find.byTooltip(title));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('a report requires a confirmed reason and waits for the write', (
    t,
  ) async {
    final service = await _page(t);
    await _open(t, _commentFlag);
    expect(service.opened, [_comment.path]);
    expect(find.text('حرق الأحداث'), findsOneWidget);
    expect(find.text('خارج الموضوع'), findsOneWidget);
    expect(
      t.widget<FilledButton>(find.widgetWithText(FilledButton, _submit)).onPressed,
      isNull,
    );
    await t.tap(find.text(_offense));
    await t.pumpAndSettle();
    expect(service.sent, isEmpty);

    final response = Completer<void>();
    service.response = () => response.future;
    final send = find.text(_submit);
    await t.tap(send);
    await t.tap(send);
    await t.pump();
    expect(service.sent, [AnimeWitcherDiscussionReportReason.offense]);
    expect(service.notifications.toasts, isEmpty);
    expect(find.text('جارٍ إرسال البلاغ…'), findsOneWidget);
    response.complete();
    await t.pumpAndSettle();
    expect(find.text(_commentFlag), findsNothing);
    expect(service.notifications.toasts.single.type, ToastType.success);
    service.notifications.clearToasts();
  });

  testWidgets('review permission denial is visible and never claims success', (
    t,
  ) async {
    final service = await _page(t, reviews: true);
    // There are two reviews, but only somebody else's review can be flagged.
    expect(find.byTooltip(_reviewFlag), findsOneWidget);
    service.response = () async => throw const AnimeWitcherAccountException(
      'permission-denied',
      'Access refused.',
    );
    await _open(t, _reviewFlag);
    await t.tap(find.text('خارج الموضوع'));
    await t.pumpAndSettle();
    await t.tap(find.text(_submit));
    await t.pumpAndSettle();
    expect(service.opened, [_review.path]);
    expect(service.sent, [AnimeWitcherDiscussionReportReason.spam]);
    expect(find.text('لم يسمح AnimeWitcher بإرسال هذا البلاغ.'), findsOneWidget);
    expect(service.notifications.toasts, isEmpty);
    await t.tap(find.text(_cancel));
    await t.pumpAndSettle();
    expect(find.text(_reviewFlag), findsNothing);
  });

  testWidgets('the reply screen uses the nested document and cancel is safe', (
    t,
  ) async {
    final service = await _page(t, replies: true);
    await _open(t, _replyFlag);
    await t.tap(find.text('حرق الأحداث'));
    await t.pumpAndSettle();
    await t.tap(find.text(_cancel));
    await t.pumpAndSettle();
    expect(service.opened, [_reply.path]);
    expect(service.sent, isEmpty);
  });

  testWidgets('guest reporting opens sign-in without starting a report', (
    t,
  ) async {
    final service = await _page(t, signedIn: false);
    await _open(t, _commentFlag);
    expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
    expect(service.opened, isEmpty);
    expect(service.sent, isEmpty);
    final login = t.element(find.byType(AnimeWitcherAccountScreen));
    Navigator.of(login).pop();
    await t.pumpAndSettle();
    expect(service.sent, isEmpty);
    service.notifications.clearToasts();
  });

  testWidgets('history overflow offers report only, then opens reason sheet', (
    t,
  ) async {
    final post = ValueNotifier(_review);
    addTearDown(post.dispose);
    final service = await _page(t, overflowPost: post);
    // Another user's history shares the owner-card icon but not its actions.
    expect(find.byTooltip(_more), findsOneWidget);
    await _open(t, _more);
    expect(find.text(_reviewFlag), findsOneWidget);
    expect(find.text('تعديل'), findsNothing);
    expect(find.text('حذف'), findsNothing);
    expect(find.text('منع الردود'), findsNothing);
    expect(service.opened, isEmpty);
    await t.tap(find.text(_reviewFlag));
    await t.pumpAndSettle();
    expect(service.opened, [_review.path]);
    expect(find.text('حرق الأحداث'), findsOneWidget);
    await t.tap(find.text(_cancel));
    await t.pumpAndSettle();
    expect(service.sent, isEmpty);
  });

  testWidgets('history overflow cannot act on a recycled row', (t) async {
    final post = ValueNotifier(_review);
    addTearDown(post.dispose);
    final service = await _page(t, overflowPost: post);
    await _open(t, _more);
    post.value = _comment;
    await t.pumpAndSettle();
    // The old item still appears in the popup, but cannot act on the new row.
    await t.tap(find.text(_reviewFlag));
    await t.pumpAndSettle();
    expect(service.opened, isEmpty);
    expect(service.sent, isEmpty);
    await _open(t, _more);
    await t.tap(find.text(_commentFlag));
    await t.pumpAndSettle();
    expect(service.opened, [_comment.path]);
    await t.tap(find.text(_cancel));
    await t.pumpAndSettle();
    expect(service.sent, isEmpty);
  });

  final captureDirectory = Platform.environment['AW_SOCIAL_CAPTURE_DIR'];
  testWidgets(
    'capture the live Arabic review-report sheet with fixture data',
    (t) async {
      await useDiscoveryFonts(t);
      final service = await _page(t, reviews: true, oceanCapture: true);
      await _open(t, _reviewFlag);
      await t.tap(find.text(_offense));
      await t.pumpAndSettle();
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_canvas));
      await t.runAsync(() async {
        final dir = Directory(captureDirectory!)..createSync(recursive: true);
        final image = await boundary.toImage(pixelRatio: 2);
        try {
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await File('${dir.path}/report-review.png').writeAsBytes(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          );
        } finally {
          image.dispose();
        }
      });
      expect(service.sent, isEmpty);
    },
    skip: captureDirectory == null,
  );
}
