import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/notifications/presentation/animewitcher_notifications_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _frame = ValueKey('inbox-scroll-demand-frame');
const _first = AnimeWitcherProfile(
  documentId: 'fixture-document',
  uid: 'fixture-first',
  signInMethod: AnimeWitcherSignInMethod.email,
);
const _replacement = AnimeWitcherProfile(
  documentId: 'fixture-document',
  uid: 'fixture-replacement',
  signInMethod: AnimeWitcherSignInMethod.email,
);

class _OwnerController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _first);

  void replace(AnimeWitcherProfile owner) {
    state = AsyncData(AnimeWitcherAccountSnapshot(profile: owner));
  }
}

class _OfflineSecrets extends SecureTokenStorage {
  _OfflineSecrets(super.storage);

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {
    throw StateError('The offline fixture never writes credentials');
  }
}

class _PageRead {
  _PageRead(this.owner, this.cursor, this.token);
  final AnimeWitcherProfile owner;
  final FirestoreDocument? cursor;
  final CancelToken? token;
  final reply = Completer<AnimeWitcherNotificationPage>();
}

class _OfflineInbox extends AnimeWitcherAccountService {
  _OfflineInbox(MemoryStorageService storage)
    : super(storage: storage, secureStorage: _OfflineSecrets(storage));

  AnimeWitcherProfile owner = _first;
  final requests = <_PageRead>[];
  final seen = <(String, String)>[];

  @override
  AnimeWitcherAccountSnapshot get snapshot =>
      AnimeWitcherAccountSnapshot(profile: owner);

  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) {
    final read = _PageRead(owner, cursor, cancelToken);
    requests.add(read);
    // Deliberately let retired fixtures resolve late even after cancellation.
    // The real screen's existing generation/owner fence must discard them.
    return read.reply.future;
  }

  @override
  Future<void> markNotificationsSeen(String profileId) async {
    seen.add((owner.uid, profileId));
  }

  @override
  Future<int> loadNotificationCount() async => 0;
}

String _name(String prefix, int index) =>
    '$prefix ${index.toString().padLeft(3, '0')}';

AnimeWitcherNotificationPage _page(
  String prefix,
  int start, {
  String? cursor,
}) => AnimeWitcherNotificationPage(
  items: [
    for (var i = start; i < start + 20; i++)
      AnimeWitcherNotification(
        path: 'users/${_first.documentId}/notifications/$prefix-$i',
        type: 'anime_comment_reply',
        clicked: false,
        actorName: _name(prefix, i),
        contextName: 'عنوان الحلقة',
      ),
  ],
  cursor: cursor == null
      ? null
      : FirestoreDocument(
          id: cursor,
          path: 'users/${_first.documentId}/notifications/$cursor',
          fields: const {},
        ),
  hasMore: cursor != null,
);

Future<String> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('inbox paging demand and rows survive busy, failed and finished scrolling', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final storage = MemoryStorageService();
    final service = _OfflineInbox(storage);
    final controller = _OwnerController();
    final scope = ProviderContainer(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => controller),
        animeWitcherAccountServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(scope.dispose);
    await scope.read(animeWitcherAccountControllerProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark().copyWith(
            textTheme: ThemeData.dark().textTheme.apply(
              fontFamily: AppTheme.appFontFamily,
            ),
          ),
          builder: (_, child) => RepaintBoundary(key: _frame, child: child),
          home: const AnimeWitcherNotificationsScreen(),
        ),
      ),
    );

    Future<void> frames([int count = 4]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    final inbox = find.byType(AnimeWitcherNotificationsScreen);
    Finder inside(Finder finder) => find.descendant(of: inbox, matching: finder);
    Finder row(String prefix, int index) =>
        inside(find.textContaining(_name(prefix, index)));
    ScrollPosition position() => tester.state<ScrollableState>(
      inside(find.byType(Scrollable)),
    ).position;
    int? rowCount() => tester
        .widget<ListView>(inside(find.byType(ListView)))
        .childrenDelegate
        .estimatedChildCount;
    List<List<String?>> requests() => [
      for (final read in service.requests) [read.owner.uid, read.cursor?.id],
    ];
    final trace = <Map<String, Object?>>[];

    Future<void> capture(String phase) async {
      final scroll = position();
      trace.add({
        'phase': phase,
        'requests': requests(),
        'seen': [for (final (uid, document) in service.seen) [uid, document]],
        'rows': rowCount(),
        'pixels': scroll.pixels,
        'max': scroll.maxScrollExtent,
        'visible': [
          for (final text in tester.widgetList<Text>(
            inside(find.byType(Text)).hitTestable(),
          ))
            // Notification messages are Text.rich, not Text.data.
            if (text.data != null || text.textSpan != null)
              text.data ?? text.textSpan!.toPlainText(),
        ],
        'frame': await _pixels(tester),
      });
    }

    Future<void> answer(int index, AnimeWitcherNotificationPage page) async {
      service.requests[index].reply.complete(page);
      await frames();
    }

    // Use bounded frames, never pumpAndSettle while an intentional held
    // append keeps the footer's progress indicator animating.
    Future<void> requestAtTail(int count, String cursor) async {
      for (var i = 0; i < 8 && service.requests.length < count; i++) {
        final scroll = position();
        final tail = scroll.maxScrollExtent;
        scroll.jumpTo(scroll.pixels == tail ? tail - 24 : tail);
        await frames(2);
      }
      expect(service.requests.length, count);
      expect(service.requests.last.cursor?.id, cursor);
    }

    Future<void> showTail(Finder target) async {
      for (var i = 0; i < 8 && target.hitTestable().evaluate().isEmpty; i++) {
        final scroll = position();
        scroll.jumpTo(scroll.maxScrollExtent);
        await frames(2);
      }
      expect(target.hitTestable(), findsOneWidget);
    }

    Future<void> sweep(String phase) async {
      final count = service.requests.length;
      final scroll = position();
      var dispatches = 0;
      void observed() {
        dispatches++;
      }
      scroll.addListener(observed);
      try {
        for (var i = 0; i < 64; i++) {
          final target = i.isEven ? 80.0 : 160.0;
          expect(scroll.pixels, isNot(target));
          scroll.jumpTo(target);
          await frames(1);
        }
      } finally {
        scroll.removeListener(observed);
      }
      expect(position(), same(scroll));
      expect(dispatches, greaterThanOrEqualTo(64));
      expect(service.requests, hasLength(count));
      debugPrintSynchronously('C48_INBOX_OFFSETS $phase $dispatches');
      await capture(phase);
    }

    await frames();
    expect(requests(), [[_first.uid, null]]);
    await answer(0, _page('الأول', 0, cursor: 'page-0'));
    expect(row('الأول', 0), findsOneWidget);

    // Exactly the original automatic paging admission: a changed real offset
    // near the end requests one append. Keep it held during normal scrolling.
    await requestAtTail(2, 'page-0');
    await sweep('held-append');
    service.requests[1].reply.completeError(StateError('offline fixture'));
    await frames();
    await sweep('append-error');

    final retry = inside(find.text('إعادة المحاولة'));
    await showTail(retry);
    await tester.tap(retry.hitTestable());
    await frames();
    expect(service.requests, hasLength(3));
    expect(service.requests.last.cursor?.id, 'page-0');
    await answer(2, _page('الأول', 20, cursor: 'page-1'));

    // A successful retry re-arms automatic paging. Fill the real 20-item
    // pages to a long, completed 100-row archive.
    for (var index = 2; index <= 4; index++) {
      await requestAtTail(index + 2, 'page-${index - 1}');
      await answer(
        index + 1,
        _page('الأول', index * 20, cursor: index == 4 ? null : 'page-$index'),
      );
    }
    expect(rowCount(), 100);
    await sweep('exhausted');
    await showTail(row('الأول', 99));
    await capture('exhausted-tail');
    position().jumpTo(0);
    await frames();
    expect(row('الأول', 0), findsOneWidget);

    // Refresh is independent of the parked callback. A held refresh keeps
    // the existing rows; completion resets the offset and re-arms paging.
    await tester.tap(inside(find.byTooltip('تحديث')));
    await frames();
    expect(service.requests, hasLength(7));
    expect(service.requests.last.cursor, isNull);
    await sweep('held-refresh');
    await answer(6, _page('محدث', 0, cursor: 'fresh-page'));
    expect(position().pixels, 0);
    expect(row('محدث', 0), findsOneWidget);
    expect(row('الأول', 0), findsNothing);
    await requestAtTail(8, 'fresh-page');

    // The same profile document has a different authenticated owner now.
    // No retired append may publish rows or restore its scroll admission.
    final retired = service.requests.last;
    service.owner = _replacement;
    controller.replace(_replacement);
    await frames();
    expect(retired.token?.isCancelled, isTrue);
    expect(service.requests, hasLength(9));
    expect(service.requests.last.owner.uid, _replacement.uid);
    expect(service.requests.last.cursor, isNull);
    await answer(8, _page('البديل', 0, cursor: 'replacement-page'));
    retired.reply.complete(_page('متأخر', 0, cursor: 'old-late-page'));
    await frames();
    expect(row('البديل', 0), findsOneWidget);
    expect(row('متأخر', 0), findsNothing);
    expect(row('محدث', 0), findsNothing);
    await capture('replacement');

    await requestAtTail(10, 'replacement-page');
    await answer(9, _page('البديل', 20, cursor: 'replacement-next'));
    expect(service.seen, [
      (_first.uid, _first.documentId),
      (_first.uid, _first.documentId),
      (_replacement.uid, _replacement.documentId),
    ]);
    expect(requests(), [
      [_first.uid, null],
      [_first.uid, 'page-0'],
      [_first.uid, 'page-0'],
      [_first.uid, 'page-1'],
      [_first.uid, 'page-2'],
      [_first.uid, 'page-3'],
      [_first.uid, null],
      [_first.uid, 'fresh-page'],
      [_replacement.uid, null],
      [_replacement.uid, 'replacement-page'],
    ]);
    await capture('replacement-rearmed');

    // Dispose while a next cursor is eligible and the listener is attached.
    await tester.pumpWidget(const SizedBox.shrink());
    await frames();
    expect(service.requests, hasLength(10));
    expect(tester.takeException(), isNull);
    debugPrintSynchronously('C48_INBOX_TRACE ${jsonEncode(trace)}');
  });
}
