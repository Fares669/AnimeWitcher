import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_my_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shimmer/shimmer.dart';

import '../../../support/comment_skeleton_actions.dart';
import '../../home/presentation/discovery/phone_render.dart';

class _SignedIn extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(
        profile: AnimeWitcherProfile(
          documentId: 'reader',
          uid: 'reader',
          signInMethod: AnimeWitcherSignInMethod.email,
          userName: 'قارئ',
        ),
      );
}

class _Pending extends Fake implements AnimeWitcherAccountService {
  final initial = Completer<AnimeWitcherCommentPage>();
  final more = Completer<AnimeWitcherCommentPage>();

  @override
  bool get isSignedIn => true;

  @override
  bool ownsComment(AnimeWitcherComment comment) => false;

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) => (cursor == null ? initial : more).future;

  @override
  Future<AnimeWitcherCommentPage> loadMyComments({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) => (cursor == null ? initial : more).future;

  @override
  Future<AnimeWitcherCommentPage> loadMyReviews({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = kAnimeWitcherReviewsPageSize,
  }) => (cursor == null ? initial : more).future;
}

Future<_Pending> _mount(
  WidgetTester t, {
  required bool mine,
  required bool reviews,
}) async {
  t.view.physicalSize = const Size(428, 926);
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
  t.view.viewPadding = t.view.padding;
  addTearDown(t.view.reset);
  debugWindowControlsInsetOverride = 0;
  addTearDown(() => debugWindowControlsInsetOverride = null);
  await useDiscoveryFonts(t);
  final service = _Pending();
  await t.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(service),
          animeWitcherAccountControllerProvider.overrideWith(_SignedIn.new),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          home: mine
              ? AnimeWitcherMyCommentsScreen(isReviews: reviews)
              : AnimeWitcherCommentsScreen(
                  target: AnimeWitcherCommentTarget(
                    collectionPath: reviews
                        ? 'offline/reviews'
                        : 'offline/comments',
                    sourceDocumentPath: 'offline',
                    title: 'عنوان',
                    kind: reviews
                        ? AnimeWitcherSocialKind.reviews
                        : AnimeWitcherSocialKind.comments,
                  ),
                ),
        ),
      ),
    ),
  );
  await t.pump();
  await t.pump(const Duration(milliseconds: 540));
  return service;
}

void main() {
  for (final mine in [false, true]) {
    for (final reviews in [false, true]) {
      final label = mine
          ? (reviews ? 'مراجعاتي' : 'تعليقاتي')
          : (reviews ? 'المراجعات' : 'التعليقات');
      final id = (mine ? 'my-' : '') + (reviews ? 'reviews' : 'comments');
      testWidgets('$label keeps its header and replaces placeholders', (
        t,
      ) async {
        final service = await _mount(t, mine: mine, reviews: reviews);
        expect(find.text(label), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(CommentListSkeleton), findsOneWidget);
        expect(find.bySemanticsLabel('جارٍ التحميل...'), findsOneWidget);
        final masks = find.byType(ShimmerPlaceholder);
        final bounds = masks
            .evaluate()
            .map((e) => t.getRect(find.byWidget(e.widget)))
            .toList();
        expect(bounds.length, greaterThanOrEqualTo(4));
        final actions = expectCircularSkeletonActionPairs(t, masks.first);
        expect(actions.first.left, closeTo(bounds.first.left, .1));
        expect(actions.last.center.dy, greaterThan(bounds.first.center.dy));
        expect(
          bounds.map((rect) => rect.height).toSet().length,
          greaterThan(1),
        );
        expect(
          bounds.first.top,
          greaterThan(t.getBottomLeft(find.text(label)).dy),
        );
        expect(find.byType(Shimmer), findsNWidgets(bounds.length));
        final shimmer = t.widget<Shimmer>(find.byType(Shimmer).first);
        expect(
          (shimmer.gradient as LinearGradient).colors.first,
          AppTheme.oceanPalette.surfaceHighest,
        );
        expect(find.byType(TextField), mine ? findsNothing : findsOneWidget);
        await captureDiscovery(t, 'after-$id');
        await t.pump(const Duration(seconds: 3));
        expect(find.byType(Shimmer), findsNothing);
        expect(
          masks.evaluate().map((e) => t.getRect(find.byWidget(e.widget))),
          bounds,
        );
        service.initial.complete(
          const AnimeWitcherCommentPage(
            items: [],
            cursor: null,
            hasMore: false,
          ),
        );
        await t.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(CommentListSkeleton), findsNothing);
        expect(t.takeException(), isNull);
      });

      testWidgets('$label keeps loaded cards while the next page is pending', (
        t,
      ) async {
        final service = await _mount(t, mine: mine, reviews: reviews);
        final firstPending = t
            .getRect(find.byType(ShimmerPlaceholder).first)
            .inflate(mine ? 14 : 12);
        AnimeWitcherComment entry(int i) => AnimeWitcherComment(
          id: '$i',
          path: 'offline/$i',
          text: 'محتوى $i',
          userId: 'reader',
          userName: 'قارئ',
          likes: 1,
          replies: 0,
          spoiler: false,
        );
        service.initial.complete(
          AnimeWitcherCommentPage(
            items: List.generate(10, entry),
            cursor: FirestoreDocument(id: '10', path: 'offline/10', fields: {}),
            hasMore: true,
          ),
        );
        await t.pumpAndSettle();
        expect(find.byType(CommentListSkeleton), findsNothing);
        final firstLoaded = t.getRect(
          find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(firstLoaded.topLeft, firstPending.topLeft);
        expect(firstLoaded.width, firstPending.width);
        expect(firstPending.top, 47 + kToolbarHeight + 12);
        await captureDiscovery(t, 'loaded-$id');
        final scroll = t.widget<ListView>(find.byType(ListView)).controller!;
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await t.pump();
        await t.pump(const Duration(milliseconds: 60));
        expect(find.text('محتوى 9'), findsOneWidget);
        expect(
          t
              .widget<CommentListSkeleton>(find.byType(CommentListSkeleton))
              .footer,
          isTrue,
        );
        final masks = find.byType(ShimmerPlaceholder);
        expect(masks, findsNWidgets(2));
        expectCircularSkeletonActionPairs(t, masks.first);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        service.more.complete(
          AnimeWitcherCommentPage(
            items: [entry(10)],
            cursor: null,
            hasMore: false,
          ),
        );
        await t.pumpAndSettle();
        expect(find.byType(CommentListSkeleton), findsNothing);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await t.pumpAndSettle();
        expect(find.text('محتوى 10').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('Anime3rb keeps its extra action even in a narrow skeleton', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: Align(
          child: SizedBox(
            width: 74,
            child: CommentListSkeleton.footer(showDownvote: true),
          ),
        ),
      ),
    );
    final masks = find.byType(ShimmerPlaceholder);
    expect(masks, findsNWidgets(2));
    final actions = expectCircularSkeletonActionPairs(t, masks.first, pairs: 3);
    expect(actions[1].width, lessThan(15));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'one through six half-lines remain stable as theme and motion change',
    (t) async {
      t.view.physicalSize = const Size(320, 1280);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> render(ThemeData theme, bool reduced) => t.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Theme(
            data: theme,
            child: MediaQuery(
              data: MediaQueryData(
                size: const Size(320, 1280),
                disableAnimations: reduced,
              ),
              child: const Scaffold(body: CommentListSkeleton(topInset: 0)),
            ),
          ),
        ),
      );
      final masks = find.byType(ShimmerPlaceholder);
      List<ShapeBorder> silhouettes() => t
          .widgetList<ShimmerPlaceholder>(masks)
          .map((w) => w.shapeBorder)
          .toList();
      await render(AppTheme.createLightTheme(null), true);
      expect(find.byType(Shimmer), findsNothing);
      expect(find.bySemanticsLabel('Loading…'), findsOneWidget);
      final original = silhouettes();
      expect(original.length, greaterThanOrEqualTo(6));
      final halfLines = <int>[];
      for (final (index, shape) in original.take(6).indexed) {
        final size = t.getSize(masks.at(index));
        final contours = shape
            .getOuterPath(Offset.zero & size)
            .computeMetrics()
            .map((metric) => metric.extractPath(0, metric.length).getBounds())
            .toList();
        // Exclude the avatar/name/time and the four count/icon circles.
        final lines = contours.sublist(3, contours.length - 4);
        for (final line in lines) {
          expect(line.right, closeTo(size.width, 0.1));
          expect(
            line.width,
            inInclusiveRange(size.width * .49, size.width + .1),
          );
        }
        halfLines.add(
          2 * lines.length - (lines.last.width < size.width * .7 ? 1 : 0),
        );
      }
      expect(halfLines..sort(), [1, 2, 3, 4, 5, 6]);
      await render(AppTheme.createAmberTheme(), false);
      await t.pump();
      expect(silhouettes(), original);
      final shimmer = t.widget<Shimmer>(find.byType(Shimmer).first);
      expect(
        (shimmer.gradient as LinearGradient).colors.first,
        AppTheme.amberPalette.surfaceHighest,
      );
      await t.pumpWidget(const SizedBox.shrink());
      expect(t.takeException(), isNull);
    },
  );
}
