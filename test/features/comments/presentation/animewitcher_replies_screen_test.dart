import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_replies_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/comment_skeleton_actions.dart';
import '../../../support/debug_shots.dart';
import '../../../support/test_fonts.dart';
import '../../home/presentation/discovery/phone_render.dart';

class _FakeAccountService extends AnimeWitcherAccountService {
  _FakeAccountService({
    required this.comments,
    required this.replies,
    this.signedIn = true,
  }) : super(
         storage: StorageService(),
         secureStorage: SecureTokenStorage(StorageService()),
       );

  final List<AnimeWitcherComment> comments;
  final List<AnimeWitcherComment> replies;
  final bool signedIn;
  final String myUserId = 'me';

  int loadCommentsCalls = 0;
  int loadRepliesCalls = 0;
  AnimeWitcherCommentSort? lastRepliesSort;
  Completer<AnimeWitcherCommentPage>? firstReplyPage;
  Completer<AnimeWitcherCommentPage>? nextReplyPage;
  Completer<void>? publishing;
  String? lastPublishedText;
  String? lastPublishedUserTagId;

  @override
  bool get isSignedIn => signedIn;

  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: signedIn
        ? AnimeWitcherProfile(
            documentId: myUserId,
            uid: myUserId,
            signInMethod: AnimeWitcherSignInMethod.email,
            userName: 'Me',
          )
        : null,
  );

  @override
  bool ownsComment(AnimeWitcherComment comment) {
    return signedIn && comment.userId == myUserId;
  }

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    loadCommentsCalls += 1;
    return AnimeWitcherCommentPage(
      items: comments,
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    loadRepliesCalls += 1;
    lastRepliesSort = sort;
    final pending = cursor == null ? firstReplyPage : nextReplyPage;
    if (pending != null) return pending.future;
    return AnimeWitcherCommentPage(
      items: replies,
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<void> publishReply(
    AnimeWitcherComment parent,
    String rawReply, {
    String? userTagId,
  }) async {
    lastPublishedText = rawReply.trim();
    lastPublishedUserTagId = userTagId;
    await publishing?.future;
  }

  @override
  Future<AnimeWitcherComment> toggleCommentLike(
    AnimeWitcherComment comment,
  ) async {
    return comment;
  }
}

class _FixedAccountController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    return ref.read(animeWitcherAccountServiceProvider).snapshot;
  }
}

AnimeWitcherComment _comment({
  required String id,
  required String userId,
  required String userName,
  String text = 'تعليق',
  int replies = 1,
  String collection = 'anime_list/a/comments',
}) {
  return AnimeWitcherComment(
    id: id,
    path: '$collection/$id',
    text: text,
    userId: userId,
    userName: userName,
    likes: 0,
    replies: replies,
    spoiler: false,
    date: DateTime.now().subtract(const Duration(hours: 6)),
  );
}

const _target = AnimeWitcherCommentTarget(
  collectionPath: 'anime_list/a/comments',
  sourceDocumentPath: 'anime_list/a',
  title: 'Hunter x Hunter',
);

Widget _app({
  required _FakeAccountService service,
  required Widget home,
  Key? shotKey,
  ThemeData? theme,
}) {
  Widget child = home;
  if (shotKey != null) {
    child = RepaintBoundary(key: shotKey, child: home);
  }
  return ProviderScope(
    overrides: [
      animeWitcherAccountServiceProvider.overrideWithValue(service),
      animeWitcherAccountControllerProvider.overrideWith(
        _FixedAccountController.new,
      ),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme:
          theme ??
          ThemeData(
            brightness: Brightness.dark,
            fontFamily: 'NotoSansArabic',
            scaffoldBackgroundColor: Colors.black,
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFEEC60A),
              surface: Color(0xFF000000),
              onSurface: Color(0xFFE5E7EB),
            ),
          ),
      home: child,
    ),
  );
}

Future<void> _writeShot(WidgetTester tester, String filename, Key key) async {
  final artifacts = debugShotDirectory();
  if (artifacts == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${artifacts.path}/$filename')
        .writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final parent = _comment(
    id: 'c1',
    userId: 'author',
    userName: 'Author',
    text: 'من هذا؟',
  );
  final otherReply = _comment(
    id: 'r1',
    userId: 'user-2',
    userName: 'حمزة سان 7amza san يوتيوب',
    text: 'انا فكرتها كيلوا',
    replies: 0,
    collection: parent.repliesCollectionPath,
  );
  final ownReply = _comment(
    id: 'r2',
    userId: 'me',
    userName: 'Me',
    text: 'ردي',
    replies: 0,
    collection: parent.repliesCollectionPath,
  );
  final secondReply = _comment(
    id: 'r3',
    userId: 'user-3',
    userName: 'Killua',
    text: 'ثاني',
    replies: 0,
    collection: parent.repliesCollectionPath,
  );

  for (final fromNotification in [false, true]) {
    final entry = fromNotification ? 'notification thread' : 'comments page';
    testWidgets('Arabic replies from the $entry share loading placeholders', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(428, 926);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      tester.view.viewPadding = tester.view.padding;
      addTearDown(tester.view.reset);
      await useDiscoveryFonts(tester);
      final service = _FakeAccountService(comments: [parent], replies: [])
        ..firstReplyPage = Completer<AnimeWitcherCommentPage>()
        ..nextReplyPage = Completer<AnimeWitcherCommentPage>();
      await tester.pumpWidget(
        RepaintBoundary(
          key: phoneRegion,
          child: _app(
            service: service,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            home: fromNotification
                ? AnimeWitcherRepliesScreen(
                    parentComment: parent,
                    showParent: true,
                  )
                : const AnimeWitcherCommentsScreen(target: _target),
          ),
        ),
      );
      await tester.pump();
      if (!fromNotification) {
        await tester.tap(find.byTooltip('الردود').hitTestable());
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 540));
      await tester.pump();
      expect(service.loadRepliesCalls, 1);
      expect(find.byType(AnimeWitcherRepliesScreen), findsOneWidget);
      expect(find.text('الردود'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('جارٍ التحميل...'), findsOneWidget);
      expect(
        tester
            .widget<CommentListSkeleton>(find.byType(CommentListSkeleton))
            .footer,
        fromNotification,
      );
      final skeletons = find.byType(ShimmerPlaceholder);
      expect(skeletons.evaluate().length, greaterThanOrEqualTo(2));
      final actions = expectCircularSkeletonActionPairs(
        tester,
        skeletons.first,
      );
      final mask = tester.getRect(skeletons.first);
      expect(actions.first.left, closeTo(mask.left, .1));
      expect(actions.last.center.dy, greaterThan(mask.center.dy));
      expect(
        tester.getTopLeft(skeletons.first).dy,
        greaterThan(tester.getBottomLeft(find.text('الردود')).dy),
      );
      expect(
        find.text(parent.text).hitTestable(),
        fromNotification ? findsOneWidget : findsNothing,
      );
      if (fromNotification) {
        expect(
          tester.getTopLeft(skeletons.first).dy,
          greaterThan(tester.getBottomLeft(find.text(parent.text)).dy),
        );
      }
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      expect(find.byTooltip('رد').hitTestable(), findsNothing);
      expect(find.byTooltip('إعجاب').hitTestable(), findsNothing);
      await captureDiscovery(
        tester,
        fromNotification ? 'replies-notification-skeleton' : 'replies-skeleton',
      );

      await tester.enterText(
        find.byType(TextField).hitTestable(),
        'رد قيد الكتابة',
      );
      service.firstReplyPage!.complete(
        AnimeWitcherCommentPage(
          items: [
            for (var i = 0; i < 10; i++)
              _comment(
                id: 'list-$i',
                userId: 'other',
                userName: 'قارئ',
                text: 'رد محفوظ $i',
                replies: 0,
                collection: parent.repliesCollectionPath,
              ),
          ],
          cursor: const FirestoreDocument(
            id: 'page-1',
            path: 'offline/page-1',
            fields: {},
          ),
          hasMore: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CommentListSkeleton), findsNothing);
      expect(find.text('رد محفوظ 0').hitTestable(), findsOneWidget);
      expect(find.byTooltip('إعجاب').hitTestable(), findsWidgets);
      expect(
        tester
            .widget<TextField>(find.byType(TextField).hitTestable())
            .controller!
            .text,
        'رد قيد الكتابة',
      );

      final list = tester.widget<ListView>(find.byType(ListView));
      final scroll = list.controller!;
      for (var i = 0; i < 4; i++) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pump();
        if (find.byType(CommentListSkeleton).evaluate().isNotEmpty) break;
      }
      expect(service.loadRepliesCalls, 2);
      expect(
        tester
            .widget<CommentListSkeleton>(find.byType(CommentListSkeleton))
            .footer,
        isTrue,
      );
      expect(find.text('رد محفوظ 9').hitTestable(), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expectCircularSkeletonActionPairs(tester, skeletons.first);

      service.nextReplyPage!.complete(
        AnimeWitcherCommentPage(
          items: [otherReply],
          cursor: null,
          hasMore: false,
        ),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.byType(CommentListSkeleton), findsNothing);
      expect(find.text(otherReply.text).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final showParent in [false, true]) {
    testWidgets(
      'reply tag metadata does not rebuild the thread (parent=$showParent)',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1300);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final replies = [otherReply, secondReply, ownReply];
        final service = _FakeAccountService(comments: [parent], replies: replies);
        await tester.pumpWidget(
          _app(
            service: service,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            home: AnimeWitcherRepliesScreen(
              parentComment: parent,
              showParent: showParent,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byType(TextField);
        Finder mention(AnimeWitcherComment reply) =>
            find.byKey(ValueKey<String>('reply-mention-${reply.path}'));
        await tester.enterText(field, 'رد مختصر');
        await tester.pumpAndSettle();
        final editor = tester.widget<TextField>(field);
        final controller = editor.controller!;
        final focus = editor.focusNode!;
        expect(focus.hasPrimaryFocus, isTrue);
        expect(editor.textDirection, TextDirection.rtl);
        // The signed-in author's own reply is not mentionable.
        await tester.tap(mention(ownReply));
        await tester.pumpAndSettle();
        expect(controller.text, 'رد مختصر');
        await tester.showKeyboard(field);
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        final screen = tester.element(find.byType(AnimeWitcherRepliesScreen));
        final bodies = [
          for (final reply in replies) find.text(reply.text),
          if (showParent) find.text(parent.text),
        ];
        final bodyElements = {for (final body in bodies) tester.element(body)};
        final bounds = [for (final body in bodies) tester.getRect(body)];
        final fieldBounds = tester.getRect(field);
        final list = tester.widget<ListView>(find.byType(ListView));
        final offset = list.controller!.offset;
        var screenBuilds = 0;
        var bodyBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (identical(element, screen)) screenBuilds++;
          if (bodyElements.contains(element)) bodyBuilds++;
        };
        const iterations = 4;
        const draft = 'رد مختصر';
        const baseline = bool.fromEnvironment('REPLY_TAG_METADATA_BASELINE');
        try {
          for (var i = 0; i < iterations; i++) {
            final reply = replies[i % 2];
            await tester.tap(mention(reply));
            await tester.pumpAndSettle();
            final taggedText = '$draft@${reply.userName} ';
            expect(controller.value, TextEditingValue(
              text: taggedText,
              selection: TextSelection.collapsed(offset: taggedText.length),
            ));
            expect(focus.hasPrimaryFocus, isTrue);
            // Actual native IME editing: removing @ clears the user tag but
            // must not reset the composing region, caret or thread children.
            const edited = TextEditingValue(
              text: draft,
              selection: TextSelection.collapsed(offset: 2),
              composing: TextRange(start: 0, end: 2),
            );
            tester.testTextInput.updateEditingValue(edited);
            await tester.pumpAndSettle();
            expect(controller.value, edited);
            expect(focus.hasPrimaryFocus, isTrue);
            expect(tester.widget<TextField>(field).controller, same(controller));
            expect(tester.widget<TextField>(field).focusNode, same(focus));
            expect(tester.getRect(field), fieldBounds);
            expect(list.controller!.offset, offset);
            for (var j = 0; j < bodies.length; j++) {
              expect(tester.getRect(bodies[j]), bounds[j]);
            }
          }
          debugPrint(
            'REPLY_TAG_METADATA parent=$showParent edits=${iterations * 2} '
            'screen_builds=$screenBuilds body_builds=$bodyBuilds '
            'mounted_bodies=${bodies.length}',
          );
          expect(screenBuilds, baseline ? iterations * 2 : 0);
          expect(bodyBuilds, baseline ? iterations * 2 * bodies.length : 0);
          expect(service.loadRepliesCalls, 1);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        await tester.tap(mention(secondReply));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('إرسال'));
        await tester.pumpAndSettle();
        expect(service.lastPublishedText, '$draft@${secondReply.userName}');
        expect(service.lastPublishedUserTagId, secondReply.userId);
        expect(controller.text, isEmpty);
        await tester.enterText(field, 'رد بدون تاج');
        await tester.tap(find.byTooltip('إرسال'));
        await tester.pumpAndSettle();
        expect(service.lastPublishedText, 'رد بدون تاج');
        expect(service.lastPublishedUserTagId, isNull);
        await tester.pump(const Duration(seconds: 3));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('C022 a new reply survives completion of its predecessor', (
    tester,
  ) async {
    final service = _FakeAccountService(
      comments: [parent],
      replies: [secondReply],
    )..publishing = Completer<void>();
    await tester.pumpWidget(
      _app(
        service: service,
        home: AnimeWitcherRepliesScreen(parentComment: parent),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.enterText(field, 'الرد الأول');
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pump();
    await tester.enterText(field, 'الرد التالي');
    await tester.tap(find.byKey(ValueKey('reply-mention-${secondReply.path}')));
    service.publishing!.complete();
    await tester.pumpAndSettle();
    expect(service.lastPublishedText, 'الرد الأول');
    expect(
      tester.widget<TextField>(field).controller!.text,
      'الرد التالي@Killua ',
    );
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pumpAndSettle();
    expect(service.lastPublishedText, 'الرد التالي@Killua');
    expect(service.lastPublishedUserTagId, secondReply.userId);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  for (final fromNotification in [true, false]) {
    final entry = fromNotification ? 'notification thread' : 'comments page';
    testWidgets('spoiler replies in the $entry are revealed individually', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final topic = _comment(
        id: 'shore',
        userId: 'sea-reader',
        userName: 'ريم',
        text: 'شو أكثر لقطة لفتت نظركم في الحلقة؟',
        replies: 3,
      );
      AnimeWitcherComment reply(String id, String who, String body) => _comment(
        id: id,
        userId: id,
        userName: who,
        text: body,
        replies: 0,
        collection: topic.repliesCollectionPath,
      );
      final first = reply(
        'r1',
        'ليان',
        'القط الأسود هو حارس البوابة.',
      ).copyWith(spoiler: true);
      final open = reply('r2', 'عمر', 'عجبني رسم الخلفيات بهالحلقة.');
      final last = reply(
        'r3',
        'نور',
        'المفتاح مخبأ في المنارة.',
      ).copyWith(spoiler: true);
      final service = _FakeAccountService(
        comments: [topic],
        replies: [first, open, last],
      );
      const shot = ValueKey<String>('marked-reply-screen');
      if (fromNotification && debugShotDirectory() != null) {
        await tester.runAsync(() async {
          await TestFonts.loadFamily(AppTheme.appFontFamily, [
            for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
              'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
          ]);
          await TestFonts.loadFamily('MaterialIcons', [
            TestFonts.materialFont('MaterialIcons-Regular.otf'),
          ]);
        });
      }
      await tester.pumpWidget(
        _app(
          service: service,
          shotKey: fromNotification ? shot : null,
          theme: AppTheme.createDarkTheme(null),
          home: fromNotification
              ? AnimeWitcherRepliesScreen(
                  parentComment: topic,
                  showParent: true,
                )
              : const AnimeWitcherCommentsScreen(target: _target),
        ),
      );
      await tester.pumpAndSettle();
      if (!fromNotification) {
        await tester.tap(find.byTooltip('الردود'));
        await tester.pumpAndSettle();
      } else {
        await _writeShot(tester, 'spoiler-replies.png', shot);
      }
      Finder spoken(String body) =>
          find.bySemanticsLabel(RegExp(RegExp.escape(body)));
      expect(find.text(open.text), findsOneWidget);
      for (final item in [first, last]) {
        expect(find.text(item.text), findsNothing);
        expect(spoken(item.text), findsNothing);
      }
      const reveal = 'رد يحتوي على حرق — إظهار';
      final controls = find.widgetWithText(TextButton, reveal);
      expect(controls, findsNWidgets(2));
      await tester.tap(controls.first);
      await tester.pumpAndSettle();
      expect(find.text(first.text), findsOneWidget);
      expect(spoken(first.text), findsOneWidget);
      expect(find.text(last.text), findsNothing);
      expect(spoken(last.text), findsNothing);
      expect(controls, findsOneWidget);
    });
  }

  testWidgets('comment and reply actions expose full mobile tap targets', (
    tester,
  ) async {
    final service = _FakeAccountService(
      comments: [parent],
      replies: [otherReply],
    );
    await tester.pumpWidget(
      _app(
        service: service,
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pumpAndSettle();
    void expectTarget(Finder finder) {
      expect(finder, findsOneWidget);
      final size = tester.getSize(finder);
      expect(size.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
    }

    expectTarget(find.byTooltip('إعجاب'));
    final replies = find.byTooltip('الردود');
    expectTarget(replies);
    await tester.tap(replies);
    await tester.pumpAndSettle();
    expectTarget(find.byTooltip('رد'));
    expectTarget(find.byTooltip('إعجاب'));
    final like = tester.getSemantics(find.byTooltip('إعجاب'));
    expect(like.getSemanticsData().value, '${otherReply.likes}');
    expect(like.getSemanticsData().label, 'إعجاب');
    expect(like.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
  });

  testWidgets(
    'replies load oldest first and place mention start-side of likes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(TestFonts.loadWalkthroughFonts);

      final service = _FakeAccountService(
        comments: <AnimeWitcherComment>[parent],
        replies: <AnimeWitcherComment>[otherReply],
      );
      const shotKey = ValueKey<String>('replies-shot');

      await tester.pumpWidget(
        _app(
          service: service,
          shotKey: shotKey,
          home: AnimeWitcherRepliesScreen(parentComment: parent),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('الردود'), findsOneWidget);
      expect(find.text('اكتب رداً...'), findsOneWidget);
      expect(find.byTooltip('ترتيب الردود'), findsOneWidget);
      expect(service.lastRepliesSort, AnimeWitcherCommentSort.oldest);

      await _writeShot(tester, 'replies_mention_and_sort.png', shotKey);

      final mention = tester.getRect(
        find.byKey(ValueKey<String>('reply-mention-${otherReply.path}')),
      );
      final heart = tester.getRect(find.byIcon(Icons.favorite_border_rounded));
      expect(
        mention.center.dx,
        greaterThan(heart.center.dx),
        reason: 'RTL: mention sits on the start-side (right) of the like row',
      );

      await tester.tap(find.byTooltip('ترتيب الردود'));
      await tester.pumpAndSettle();
      expect(find.text('الأحدث'), findsWidgets);
      expect(find.text('الأقدم'), findsWidgets);
      expect(find.text('الأكثر اعجابا'), findsWidgets);
      await _writeShot(tester, 'replies_sort_menu.png', shotKey);
    },
  );

  testWidgets('mention button inserts @name and blocks a second tag', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(TestFonts.loadWalkthroughFonts);

    final service = _FakeAccountService(
      comments: <AnimeWitcherComment>[parent],
      replies: <AnimeWitcherComment>[otherReply, secondReply, ownReply],
    );
    const shotKey = ValueKey<String>('replies-mention-shot');

    await tester.pumpWidget(
      _app(
        service: service,
        shotKey: shotKey,
        home: AnimeWitcherRepliesScreen(parentComment: parent),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(
      find.byKey(ValueKey<String>('reply-mention-${ownReply.path}')),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '',
    );

    await tester.tap(
      find.byKey(ValueKey<String>('reply-mention-${otherReply.path}')),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '@حمزة سان 7amza san يوتيوب ',
    );
    await _writeShot(tester, 'replies_mention_inserted.png', shotKey);

    await tester.tap(
      find.byKey(ValueKey<String>('reply-mention-${secondReply.path}')),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '@حمزة سان 7amza san يوتيوب ',
    );
    final notifications = ProviderScope.containerOf(
      tester.element(find.byType(AnimeWitcherRepliesScreen)),
    ).read(notificationServiceProvider);
    expect(
      notifications.toasts.map((toast) => toast.message),
      contains('لا يمكن اضافة اكثر من تاج'),
    );

    await tester.enterText(find.byType(TextField), 'no at sign');
    await tester.pump();
    await tester.tap(
      find.byKey(ValueKey<String>('reply-mention-${secondReply.path}')),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      'no at sign@Killua ',
    );

    await tester.tap(find.byTooltip('إرسال'));
    await tester.pump();
    expect(service.lastPublishedText, 'no at sign@Killua');
    expect(service.lastPublishedUserTagId, 'user-3');
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('returning from replies does not refetch comments', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final service = _FakeAccountService(
      comments: <AnimeWitcherComment>[parent],
      replies: <AnimeWitcherComment>[otherReply],
    );

    await tester.pumpWidget(
      _app(
        service: service,
        home: const AnimeWitcherCommentsScreen(target: _target),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('من هذا؟'), findsOneWidget);
    expect(service.loadCommentsCalls, 1);

    await tester.tap(find.byTooltip('الردود'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('الردود'), findsOneWidget);
    expect(find.text('انا فكرتها كيلوا'), findsOneWidget);

    Navigator.of(tester.element(find.text('انا فكرتها كيلوا'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('من هذا؟'), findsOneWidget);
    expect(find.text('التعليقات'), findsOneWidget);
    expect(service.loadCommentsCalls, 1);
    expect(service.loadRepliesCalls, 1);
  });

  testWidgets('signed out, the composer is replaced by a sign-in notice', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(TestFonts.loadWalkthroughFonts);

    final service = _FakeAccountService(
      comments: <AnimeWitcherComment>[parent],
      replies: <AnimeWitcherComment>[otherReply],
      signedIn: false,
    );

    await tester.pumpWidget(
      _app(
        service: service,
        home: AnimeWitcherRepliesScreen(parentComment: parent),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // The replies themselves stay readable — signing in is only required to
    // add one.
    expect(find.text('انا فكرتها كيلوا'), findsOneWidget);

    expect(
      find.text('سجّل الدخول إلى حساب AnimeWitcher لإضافة رد.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('إرسال'), findsNothing);
  });
}
