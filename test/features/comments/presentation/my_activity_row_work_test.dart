import 'dart:async';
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
import 'package:animewitcher/core/utils/relative_time.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_my_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_account_activity_card.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_own_comment_menu.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/animewitcher_profile_link.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('MY_ACTIVITY_ROW_BASELINE');
const _frame = ValueKey('my-activity-row-work-frame');
const _first = AnimeWitcherProfile(
  documentId: 'first-reader',
  uid: 'first-reader-uid',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ',
);
const _second = AnimeWitcherProfile(
  documentId: 'second-reader',
  uid: 'second-reader-uid',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ آخر',
);

typedef _PageRequest = ({
  String? owner,
  bool review,
  String? cursor,
  int limit,
  AnimeWitcherCommentSort sort,
  Completer<AnimeWitcherCommentPage> gate,
});
typedef _EditRequest = ({
  AnimeWitcherComment row,
  String text,
  bool spoiler,
  Completer<AnimeWitcherComment> gate,
});

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _first);

  void publish(AnimeWitcherProfile? profile, {int revision = 0}) =>
      state = AsyncData(AnimeWitcherAccountSnapshot(
        profile: profile,
        lastSyncAt: DateTime.utc(2020, 1, 1).add(Duration(seconds: revision)),
      ));
}

class _Pages extends AnimeWitcherAccountService {
  _Pages(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  AnimeWitcherProfile? owner = _first;
  final requests = <_PageRequest>[];
  final edits = <_EditRequest>[];

  @override
  bool get isSignedIn => owner != null;

  @override
  AnimeWitcherAccountSnapshot get snapshot =>
      AnimeWitcherAccountSnapshot(profile: owner);

  Future<AnimeWitcherCommentPage> _load(
    bool review,
    AnimeWitcherCommentSort sort,
    FirestoreDocument? cursor,
    int limit,
  ) {
    final gate = Completer<AnimeWitcherCommentPage>();
    requests.add((
      owner: owner?.documentId,
      review: review,
      cursor: cursor?.id,
      limit: limit,
      sort: sort,
      gate: gate,
    ));
    return gate.future;
  }

  @override
  Future<AnimeWitcherCommentPage> loadMyComments({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) => _load(false, sort, cursor, limit);

  @override
  Future<AnimeWitcherCommentPage> loadMyReviews({
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = kAnimeWitcherReviewsPageSize,
  }) => _load(true, sort, cursor, limit);

  @override
  Future<AnimeWitcherComment> updateOwnComment(
    AnimeWitcherComment comment,
    String rawText, {
    required bool spoiler,
  }) {
    final gate = Completer<AnimeWitcherComment>();
    edits.add((row: comment, text: rawText, spoiler: spoiler, gate: gate));
    return gate.future;
  }
}

AnimeWitcherComment _row(int n, bool review, {AnimeWitcherProfile owner = _first}) =>
    AnimeWitcherComment(
      id: '$n',
      path: 'anime_list/offline/${review ? 'reviews' : 'comments'}/$n',
      text: '${owner.documentId == _first.documentId ? 'تعليق' : 'خاص بالحساب الجديد'} $n',
      userId: owner.documentId,
      userName: owner.userName!,
      likes: n + 1,
      replies: n % 3,
      spoiler: !review && n % 4 == 0,
      published: !review || n % 3 != 0,
      animeId: 'عمل أنمي',
      episodeName: review ? null : 'الحلقة ${n + 1}',
      date: DateTime(2020, 1, 2, 12),
    );

AnimeWitcherCommentPage _page(
  int page,
  bool review, {
  required bool more,
  AnimeWitcherProfile owner = _first,
}) => AnimeWitcherCommentPage(
  items: [for (var i = 0; i < 10; i++) _row(page * 10 + i, review, owner: owner)],
  cursor: FirestoreDocument(id: '$page', path: 'offline/$page', fields: {}),
  hasMore: more,
);

/// A custom source is allowed to expose virtual fields. The optimization must
/// not infer field equality from such a row's identity.
class _MutableAge extends AnimeWitcherComment {
  _MutableAge() : super(
    id: 'age',
    path: 'anime_list/offline/comments/age',
    text: 'وقت قابل للتغيير',
    userId: _first.documentId,
    userName: 'قارئ',
    likes: 0,
    replies: 0,
    spoiler: false,
  );

  DateTime currentDate = DateTime.now().subtract(
    const Duration(hours: 2, minutes: 20),
  );

  @override
  DateTime get date => currentDate;
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

typedef _Harness = ({
  _Pages service,
  _Account account,
  ProviderContainer container,
  ValueNotifier<Locale> locale,
});

Future<_Harness> _mount(WidgetTester t, {required bool review}) async {
  t.view.physicalSize = const Size(900, 1200);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final storage = MemoryStorageService();
  final service = _Pages(storage);
  final account = _Account();
  final container = ProviderContainer(overrides: [
    storageServiceProvider.overrideWithValue(storage),
    animeWitcherAccountServiceProvider.overrideWithValue(service),
    animeWitcherAccountControllerProvider.overrideWith(() => account),
  ]);
  addTearDown(container.dispose);
  // Finish account bootstrap before mounting, so no pending initial identity
  // change can accidentally replace the first page in either run.
  await t.runAsync(() => container.read(animeWitcherAccountControllerProvider.future));
  final locale = ValueNotifier(const Locale('ar'));
  addTearDown(locale.dispose);
  final theme = AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android);
  await t.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: ValueListenableBuilder<Locale>(
      valueListenable: locale,
      builder: (_, language, __) => MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: language,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: theme,
        home: RepaintBoundary(
          key: _frame,
          child: AnimeWitcherMyCommentsScreen(isReviews: review),
        ),
      ),
    ),
  ));
  await t.pump();
  expect(service.requests, hasLength(1));
  expect(service.requests.single.owner, _first.documentId);
  expect(service.requests.single.review, review);
  expect(service.requests.single.limit, review ? kAnimeWitcherReviewsPageSize : 20);
  return (service: service, account: account, container: container, locale: locale);
}

Finder _card(String text) => find.ancestor(
  of: find.text(text), matching: find.byType(AnimeWitcherAccountActivityCard),
);

Finder _menu(Finder card) => find.descendant(
  of: card, matching: find.byType(PopupMenuButton<AnimeWitcherOwnCommentMenuAction>),
);

/// Count actual rebuilt previously mounted cards and their live author/menu
/// descendants. New rows are not part of the retained-row measurement.
class _Work {
  _Work(Iterable<Element> visible) : cards = visible.toSet() {
    for (final card in cards) {
      void visit(Element element) {
        if (element.widget is AnimeWitcherProfileLink) authors.add(element);
        if (element.widget is PopupMenuButton<AnimeWitcherOwnCommentMenuAction>) {
          menus.add(element);
        }
        element.visitChildren(visit);
      }
      card.visitChildren(visit);
    }
  }

  final Set<Element> cards;
  final authors = <Element>{};
  final menus = <Element>{};
  int cardBuilds = 0, authorBuilds = 0, menuBuilds = 0, slotBuilds = 0;

  Map<Element, Rect> geometry() => {
    for (final card in cards)
      card: _rect(card.findRenderObject()! as RenderBox),
  };

  static Rect _rect(RenderBox box) => box.localToGlobal(Offset.zero) & box.size;

  Future<void> during(Future<void> Function() action) async {
    expect(cards.length, greaterThanOrEqualTo(2));
    expect(authors, hasLength(cards.length));
    expect(menus, hasLength(cards.length));
    final slots = <Element>{};
    for (final card in cards) {
      card.visitAncestorElements((ancestor) {
        if (ancestor.widget.runtimeType.toString() == '_OwnActivityRow') {
          slots.add(ancestor);
          return false;
        }
        return true;
      });
    }
    final allBefore = _mountedCards();
    final pathsBefore = {
      for (final card in allBefore)
        card: (card.widget as AnimeWitcherAccountActivityCard).comment.path,
    };
    final allPreviousBuilds = <Element, int>{};
    var newCardBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (cards.contains(element)) cardBuilds++;
      if (authors.contains(element)) authorBuilds++;
      if (menus.contains(element)) menuBuilds++;
      if (slots.contains(element)) slotBuilds++;
      if (element.widget is AnimeWitcherAccountActivityCard) {
        if (allBefore.contains(element)) {
          allPreviousBuilds.update(element, (count) => count + 1, ifAbsent: () => 1);
        } else {
          newCardBuilds++;
        }
      }
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    final currentlyMounted = _mountedCards();
    final retained = allBefore.intersection(currentlyMounted);
    final retired = allBefore.difference(currentlyMounted);
    final entered = currentlyMounted.difference(allBefore);
    int recordedBuilds(Set<Element> elements) => elements.fold(
      0, (count, element) => count + (allPreviousBuilds[element] ?? 0),
    );
    debugPrint('MY_ACTIVITY_ROW_COHORT anchors=${cards.map((card) => pathsBefore[card]).join(",")} '
        'retained=${retained.length} retainedBuilds=${recordedBuilds(retained)} '
        'retired=${retired.map((card) => pathsBefore[card]).join(",")} retiredBuilds=${recordedBuilds(retired)} '
        'entered=${entered.map((card) => (card.widget as AnimeWitcherAccountActivityCard).comment.path).join(",")} '
        'newCardBuilds=$newCardBuilds');
    expect(currentlyMounted, containsAll(cards));
  }

  void verify(int passes) {
    final expected = _stock ? cards.length * passes : 0;
    expect(cardBuilds, expected);
    expect(authorBuilds, expected);
    expect(menuBuilds, expected);
    expect(slotBuilds, _stock ? 0 : cards.length * passes);
  }

  @override
  String toString() => '${cards.length}:$cardBuilds/$authorBuilds/$menuBuilds/$slotBuilds';
}

Set<Element> _mountedCards() =>
    find.byType(AnimeWitcherAccountActivityCard, skipOffstage: false).evaluate().toSet();

Map<Element, Rect> _laidOutGeometry(Set<Element> mounted) {
  final result = <Element, Rect>{};
  for (final card in mounted) {
    final object = card.findRenderObject();
    // A retained but offstage element is not necessarily attached/laid out.
    // Report the complete mounted cohort separately; only compare genuine
    // render-box geometry for elements with a finite layout in this frame.
    if (object is! RenderBox || !object.attached || !object.hasSize) continue;
    final rect = _Work._rect(object);
    if (rect.left.isFinite && rect.top.isFinite && rect.width.isFinite && rect.height.isFinite) {
      result[card] = rect;
    }
  }
  return result;
}

Map<Element, String> _mountedPaths() => {
  for (final card in _mountedCards())
    card: (card.widget as AnimeWitcherAccountActivityCard).comment.path,
};

void _logScrollCohort(
  int page,
  String movement,
  Map<Element, String> before,
  Map<Element, String> after,
) {
  // The variable-height sliver is free to retire and create rows during a
  // long scroll. Report the true element identities, not an estimated savings
  // for the list traversal or initial mounts.
  debugPrint('MY_ACTIVITY_ROW_SCROLL page=$page movement=$movement '
      'retained=${before.keys.where(after.containsKey).map((e) => before[e]).join(",")} '
      'retired=${before.keys.where((e) => !after.containsKey(e)).map((e) => before[e]).join(",")} '
      'entered=${after.keys.where((e) => !before.containsKey(e)).map((e) => after[e]).join(",")}');
}

Future<void> _beginEdit(WidgetTester t, Finder card, String text) async {
  await t.tap(_menu(card).hitTestable());
  await t.pumpAndSettle();
  await t.tap(find.text('تعديل'));
  await t.pumpAndSettle();
  expect(find.byType(TextField), findsOneWidget);
  await t.enterText(find.byType(TextField), text);
  await t.tap(find.text('حفظ'));
  await t.pump();
  // Finish the reverse dialog transition, but do not settle the deliberately
  // held write's indeterminate progress bar.
  await t.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final review in [false, true]) {
    testWidgets('own ${review ? 'reviews' : 'comments'} retain mounted cards across account and append updates', (t) async {
      final h = await _mount(t, review: review);
      final service = h.service;
      service.requests.single.gate.complete(_page(0, review, more: true));
      await t.pumpAndSettle();
      final route = find.byType(AnimeWitcherMyCommentsScreen);
      expect(Directionality.of(t.element(route)), TextDirection.rtl);
      final list = find.byType(ListView);
      final controller = t.widget<ListView>(list).controller!;
      final header = t.getRect(find.byKey(kMyCommentsTitleKey));
      final first = _card('تعليق 0');
      expect(first, findsOneWidget);
      expect(t.getRect(list).contains(t.getRect(first).center), isTrue);
      final icon = find.descendant(of: _menu(first), matching: find.byIcon(Icons.more_vert));
      final focus = Focus.of(t.element(icon));
      expect(focus.context!.findAncestorWidgetOfExactType<AnimeWitcherAccountActivityCard>(), isNotNull);
      focus.requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(focus));
      final originalOffset = controller.offset;
      final frames = <String>[await _pixels(t)];

      final snapshots = _Work(find.byType(AnimeWitcherAccountActivityCard).evaluate());
      await snapshots.during(() async {
        for (var i = 1; i <= 6; i++) {
          h.account.publish(_first.copyWith(bio: 'same owner $i'), revision: i);
          await t.pump();
          expect(controller.offset, originalOffset);
          expect(t.getRect(find.byKey(kMyCommentsTitleKey)), header);
          expect(FocusManager.instance.primaryFocus, same(focus));
          expect(service.requests, hasLength(1));
        }
      });
      snapshots.verify(6);
      frames.add(await _pixels(t));
      expect(frames.last, frames.first);

      focus.unfocus();
      await t.pumpAndSettle();
      final finishes = <_Work>[];
      for (var page = 1; page <= 3; page++) {
        final position = controller.position;
        expect(position.maxScrollExtent, greaterThan(560));
        expect(service.requests, hasLength(page));
        expect(controller.offset, 0);
        final beforeScroll = _mountedPaths();
        // Trigger the real append listener with the current scroll extent.
        // Its estimated max can change dramatically when new variable-height
        // rows lay out, so do not treat the initiating jump as retained work.
        controller.jumpTo(position.maxScrollExtent);
        expect(position.extentAfter, 0);
        expect(service.requests, hasLength(page + 1));
        final request = service.requests.last;
        expect(request.cursor, '${page - 1}');
        expect(request.review, review);
        expect(request.sort, AnimeWitcherCommentSort.newest);
        await t.pump(const Duration(milliseconds: 16));
        expect(controller.offset, greaterThan(0));
        expect(service.requests, hasLength(page + 1));
        expect(request.gate.isCompleted, isFalse);
        final atBottom = _mountedPaths();
        _logScrollCohort(page, 'toward-end', beforeScroll, atBottom);

        // A reader can return to previous comments while the continuation is
        // pending. Measure all genuinely retained mounted cards at this stable
        // viewport when the real response arrives. The randomized loading
        // footer is naturally offscreen, not masked or replaced in the frame.
        controller.jumpTo(0);
        await t.pump(const Duration(milliseconds: 16));
        await t.pump(const Duration(milliseconds: 16));
        expect(controller.offset, 0);
        expect(first, findsOneWidget);
        expect(t.getRect(list).contains(t.getRect(first).center), isTrue);
        final heldMounted = _mountedCards();
        final heldGeometry = _laidOutGeometry(heldMounted);
        // Keep the strict comparison on the same onstage widget cohort as
        // the snapshot trace. _Work also logs all mounted (including
        // offstage) build counts and identity changes independently.
        final finish = _Work(find.byType(AnimeWitcherAccountActivityCard).evaluate());
        expect(heldGeometry.keys, containsAll(finish.cards));
        final heldOnstageGeometry = finish.geometry();
        await t.pump(const Duration(milliseconds: 100));
        expect(controller.offset, 0);
        expect(_mountedCards(), unorderedEquals(heldMounted));
        expect(_laidOutGeometry(_mountedCards()), heldGeometry);
        expect(finish.geometry(), heldOnstageGeometry);
        expect(service.requests, hasLength(page + 1));
        expect(request.gate.isCompleted, isFalse);
        _logScrollCohort(page, 'return-to-top', atBottom, _mountedPaths());
        frames.add(await _pixels(t));
        finishes.add(finish);
        await finish.during(() async {
          request.gate.complete(_page(page, review, more: page < 3));
          await t.pumpAndSettle();
        });
        finish.verify(1);
        expect(controller.offset, 0);
        expect(_mountedCards(), unorderedEquals(heldMounted));
        expect(_laidOutGeometry(_mountedCards()), heldGeometry);
        expect(finish.geometry(), heldOnstageGeometry);
        frames.add(await _pixels(t));
        expect(frames.last, frames[frames.length - 2]);
        expect(t.widget<ListView>(list).controller, same(controller));
        expect(t.getRect(find.byKey(kMyCommentsTitleKey)), header);
      }
      await t.scrollUntilVisible(
        find.text('تعليق 39'),
        350,
        scrollable: find.descendant(of: list, matching: find.byType(Scrollable)).first,
        maxScrolls: 100,
      );
      await t.pumpAndSettle();
      final last = _card('تعليق 39');
      expect(last, findsOneWidget);
      expect(t.getRect(list).contains(t.getRect(last).center), isTrue);
      expect(service.requests, hasLength(4));
      controller.jumpTo(0);
      await t.pumpAndSettle();
      expect(first, findsOneWidget);
      expect(t.getRect(list).contains(t.getRect(first).center), isTrue);
      debugPrint('MY_ACTIVITY_ROW_WORK review=$review strict=onstage snapshots=$snapshots starts=unmeasured-scroll-recycling finishes=$finishes');
      debugPrint('MY_ACTIVITY_ROW_FRAMES review=$review ${frames.join(",")}');

      // Inherited language changes still rebuild the actual menu/card copy.
      h.locale.value = const Locale('en');
      await t.pumpAndSettle();
      expect(find.text(review ? 'My reviews' : 'My comments'), findsOneWidget);
      expect(find.descendant(of: first, matching: find.byTooltip('Manage comment')), findsOneWidget);
      expect(find.descendant(of: first, matching: find.text('Jan 2, 2020')), findsOneWidget);
    });
  }

  testWidgets('own activity keeps write state, virtual dates and owner replacement authoritative', (t) async {
    final h = await _mount(t, review: false);
    final service = h.service;
    final age = _MutableAge();
    service.requests.single.gate.complete(AnimeWitcherCommentPage(
      items: [age, for (var i = 0; i < 6; i++) _row(i, false)],
      cursor: null,
      hasMore: false,
    ));
    await t.pumpAndSettle();
    expect(find.text('منذ ساعتين'), findsOneWidget);
    age.currentDate = DateTime.now().subtract(const Duration(hours: 3, minutes: 20));
    h.account.publish(_first, revision: 1);
    await t.pump();
    expect(find.text('منذ 3 ساعات'), findsOneWidget);

    final before = _card('تعليق 0');
    final other = _card('تعليق 1');
    final otherElement = t.element(other);
    await _beginEdit(t, before, 'نص جديد');
    expect(service.edits, hasLength(1));
    expect(service.edits.single.row.id, '0');
    expect(service.edits.single.text, 'نص جديد');
    expect(t.widget<AnimeWitcherAccountActivityCard>(before).busy, isTrue);
    expect(t.widget<AnimeWitcherAccountActivityCard>(other).busy, isFalse);
    final edit = service.edits.single;
    edit.gate.complete(edit.row.copyWith(text: edit.text, spoiler: edit.spoiler));
    await t.pumpAndSettle();
    final updated = _card('نص جديد');
    expect(updated, findsOneWidget);
    expect(t.widget<AnimeWitcherAccountActivityCard>(updated).busy, isFalse);
    expect(t.element(other), same(otherElement));

    await _beginEdit(t, updated, 'كتابة فاشلة');
    expect(service.edits, hasLength(2));
    service.edits.last.gate.completeError(StateError('fixture-edit-failure'));
    await t.pumpAndSettle();
    expect(updated, findsOneWidget);
    expect(find.text('كتابة فاشلة'), findsNothing);
    expect(t.widget<AnimeWitcherAccountActivityCard>(updated).busy, isFalse);
    expect(h.container.read(notificationServiceProvider).toasts.last.type, ToastType.error);

    await _beginEdit(t, updated, 'لا يظهر للحساب الآخر');
    expect(service.edits, hasLength(3));
    final old = service.edits.last;
    service.owner = _second;
    h.account.publish(_second, revision: 2);
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    expect(service.requests, hasLength(2));
    expect(service.requests.last.owner, _second.documentId);
    expect(updated, findsNothing);
    old.gate.complete(old.row.copyWith(text: old.text));
    await t.pump();
    expect(find.text('لا يظهر للحساب الآخر'), findsNothing);
    service.requests.last.gate.complete(_page(0, false, more: false, owner: _second));
    await t.pumpAndSettle();
    expect(_card('خاص بالحساب الجديد 0'), findsOneWidget);
    expect(updated, findsNothing);
    expect(t.widget<AnimeWitcherAccountActivityCard>(_card('خاص بالحساب الجديد 0')).busy, isFalse);
    await t.pump(const Duration(seconds: 5));
  });

  test('shared relative time token changes exactly at visible boundaries', () {
    final date = DateTime(2020, 1, 1, 12);
    for (final boundary in [
      const Duration(minutes: 1), const Duration(minutes: 2),
      const Duration(hours: 1), const Duration(hours: 2),
      const Duration(days: 1), const Duration(days: 2), const Duration(days: 30),
    ]) {
      final after = date.add(boundary);
      final before = after.subtract(const Duration(microseconds: 1));
      expect(relativeTimeBucket(date, now: before), isNot(relativeTimeBucket(date, now: after)));
      for (final english in [false, true]) {
        expect(formatRelativeTime(date, english: english, now: before), isNot(formatRelativeTime(date, english: english, now: after)));
      }
    }
  });
}
