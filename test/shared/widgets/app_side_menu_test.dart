import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MenuAccountService extends AnimeWitcherAccountService {
  _MenuAccountService()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );
  @override
  AnimeWitcherAccountSnapshot get snapshot => const AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: 'profile-1',
      uid: 'user-1',
      signInMethod: AnimeWitcherSignInMethod.email,
    ),
  );
  @override
  Future<int> loadNotificationCount() async => 0;
  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) async => const AnimeWitcherNotificationPage(
    items: [],
    cursor: null,
    hasMore: false,
  );
  @override
  Future<void> markNotificationsSeen(String id) async {}
}

final class _SignedOutAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    return const AnimeWitcherAccountSnapshot();
  }
}

final class _SignedInAccount extends AnimeWitcherAccountController {
  _SignedInAccount({
    this.coverUrl = 'https://example.test/banner.jpg',
    this.photoUrl = 'https://example.test/avatar.jpg',
  });

  final String? coverUrl;
  final String? photoUrl;

  void syncOnly(int tick) {
    state = AsyncData(
      state.requireValue.copyWith(
        lastSyncAt: DateTime.utc(2025, 1, 1, 0, tick),
      ),
    );
  }

  void publishName(String name) {
    final snapshot = state.requireValue;
    state = AsyncData(
      snapshot.copyWith(profile: snapshot.profile!.copyWith(userName: name)),
    );
  }

  void publishSignedOut() =>
      state = const AsyncData(AnimeWitcherAccountSnapshot());

  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    return AnimeWitcherAccountSnapshot(
      profile: AnimeWitcherProfile(
        documentId: 'profile-1',
        uid: 'user-1',
        signInMethod: AnimeWitcherSignInMethod.email,
        email: 'viewer@example.test',
        userName: 'Viewer',
        photoUrl: photoUrl,
        coverUrl: coverUrl,
      ),
    );
  }
}

const _destinations = <TaskbarDestination>[
  TaskbarDestination.home,
  TaskbarDestination.search,
  TaskbarDestination.library,
  TaskbarDestination.settings,
];

final class _Harness {
  final picked = <TaskbarDestination>[];
  int accountOpened = 0;
  int backWhenClosed = 0;
  int settingsOpened = 0;
  bool canOpen = true;
}

Future<_Harness> _pump(
  WidgetTester tester, {
  bool signedIn = false,
  bool withDock = false,
  Size size = const Size(400, 860),
  int fillerEntries = 0,
  double devicePixelRatio = 1,
  String? fixtureCover,
  AppSideMenuEntriesBuilder? entriesBuilder,
}) async {
  final harness = _Harness();
  tester.view.physicalSize = size * devicePixelRatio;
  tester.view.devicePixelRatio = devicePixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final app = ProviderScope(
    overrides: [
      animeWitcherAccountServiceProvider.overrideWithValue(
        _MenuAccountService(),
      ),
      animeWitcherAccountControllerProvider.overrideWith(
        signedIn
            ? () => fixtureCover == null
                  ? _SignedInAccount()
                  : _SignedInAccount(coverUrl: fixtureCover, photoUrl: null)
            : _SignedOutAccount.new,
      ),
    ],
    child: MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AppSideMenuShell(
        destinations: _destinations,
        currentBranchIndex: TaskbarDestination.home.branchIndex,
        onDestination: harness.picked.add,
        onAccount: () => harness.accountOpened++,
        canOpen: () => harness.canOpen,
        canPopWhenClosed: false,
        onBackWhenClosed: () => harness.backWhenClosed++,
        entriesBuilder: entriesBuilder,
        entries: [
          AppSideMenuEntry(
            id: 'settings',
            icon: Icons.settings_rounded,
            label: 'الإعدادات',
            onTap: () => harness.settingsOpened++,
          ),
          for (var index = 0; index < fillerEntries; index++)
            AppSideMenuEntry(
              id: 'filler-$index',
              icon: Icons.circle_outlined,
              label: 'عنصر $index',
              onTap: () {},
            ),
        ],
        child: Scaffold(
          bottomNavigationBar: withDock
              ? CustomBottomNavBar(
                  destinations: _destinations,
                  currentBranchIndex: TaskbarDestination.home.branchIndex,
                  onTap: harness.picked.add,
                )
              : null,
          body: const Stack(
            children: [
              Positioned.fill(
                child: ColoredBox(
                  key: ValueKey<String>('page'),
                  color: Colors.black,
                ),
              ),
              Positioned(top: 20, left: 12, child: AppSideMenuButton()),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpWidget(
    fixtureCover == null
        ? app
        : RepaintBoundary(
            key: const ValueKey<String>('side-menu-test-frame'),
            child: app,
          ),
  );
  await tester.pump();
  return harness;
}

Finder get _menu =>
    find.byKey(const ValueKey<String>('app-side-menu'), skipOffstage: false);
Finder get _page => find.byKey(const ValueKey<String>('page'));

bool _menuShowing(WidgetTester tester) => !tester
    .widgetList<Offstage>(
      find.ancestor(
        of: _menu,
        matching: find.byType(Offstage, skipOffstage: false),
      ),
    )
    .first
    .offstage;

class _FixtureImages extends Fake implements HttpClient {
  _FixtureImages(this.bytes);

  final Uint8List bytes;
  final requests = <Uri>[];

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requests.add(url);
    return _FixtureRequest(bytes);
  }
}

class _FixtureRequest extends Fake implements HttpClientRequest {
  _FixtureRequest(this.bytes);
  final Uint8List bytes;

  @override
  Future<HttpClientResponse> close() async => _FixtureResponse(bytes);
}

class _FixtureResponse extends Stream<List<int>> implements HttpClientResponse {
  _FixtureResponse(this.bytes);
  final Uint8List bytes;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => bytes.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Uint8List> _coverBytes(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(const Color(0xff3060b0), ui.BlendMode.src)
    ..drawRect(
      Rect.fromLTRB(width / 2, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xffe8ab30),
    );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

const _coverKey = ValueKey<String>('app-side-menu-account-cover');

Finder _decodedCover({bool skipOffstage = true}) => find.descendant(
  of: find.byKey(_coverKey, skipOffstage: skipOffstage),
  matching: find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.image != null,
    skipOffstage: skipOffstage,
  ),
  skipOffstage: skipOffstage,
);

Future<void> _waitForDecode(WidgetTester tester) async {
  for (var frame = 0; frame < 100; frame++) {
    if (_decodedCover(skipOffstage: false).evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail('Account banner never decoded');
}

Future<List<int>> _paintedCoverSamples(WidgetTester tester, Rect art) async {
  final frame = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey<String>('side-menu-test-frame')),
  );
  return (await tester.runAsync(() async {
    final image = await frame.toImage();
    try {
      final bytes = (await image.toByteData())!;
      return [
        for (final x in [art.left + art.width * .28, art.left + art.width * .7])
          bytes.getUint32(
            ((art.top + 23).floor() * image.width + x.floor()) * 4,
          ),
      ];
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  for (final (layout, size, dpr, width, height, decoded) in [
    ('phone', const Size(390, 844), 1.0, 1400, 800, (375, 214)),
    ('desktop', const Size(1280, 900), 2.0, 1400, 800, (750, 429)),
    ('wide cover', const Size(400, 860), 1.0, 2000, 500, (780, 195)),
    ('small cover', const Size(400, 860), 1.0, 175, 100, (175, 100)),
  ]) {
    testWidgets('account cover keeps its crop and activity on $layout', (
      tester,
    ) async {
      final url = Uri.https('cover.fixture.invalid', '/$layout.png');
      final bytes = (await tester.runAsync(() => _coverBytes(width, height)))!;
      final client = _FixtureImages(bytes);
      final savedHttp = debugNetworkImageHttpClientProvider;
      final cache = PaintingBinding.instance.imageCache;
      cache
        ..clear()
        ..clearLiveImages();
      debugNetworkImageHttpClientProvider = () => client;
      try {
        final harness = await _pump(
          tester,
          signedIn: true,
          size: size,
          devicePixelRatio: dpr,
          fixtureCover: url.toString(),
        );
        expect(_menuShowing(tester), isFalse);
        await _waitForDecode(tester);
        final closed = _decodedCover(skipOffstage: false);
        expect(closed, findsOneWidget);
        final original = tester.widget<RawImage>(closed).image!;
        expect(client.requests, [url]);
        expect(cache.currentSize, 1);
        final cacheBytes = cache.currentSizeBytes;

        Future<void> open() async {
          await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
          await tester.pumpAndSettle();
        }

        await open();
        final cover = _decodedCover();
        final box = tester.getRect(cover);
        expect(box.height, 156);
        expect(box.width, AppSideMenuShell.menuWidthFor(size.width) - 20);
        expect(tester.widget<RawImage>(cover).fit, BoxFit.cover);
        expect(
          tester.widget<RawImage>(cover).image!.isCloneOf(original),
          isTrue,
        );
        final samples = await _paintedCoverSamples(tester, box);

        // The physical box gets one limiting dimension. The codec rounds the
        // other by a pixel or less while preserving the original aspect ratio.
        expect(original.width, decoded.$1);
        expect(original.height, closeTo(decoded.$2, 1));
        expect(cacheBytes, original.width * original.height * 4);
        final expectedColors = [0x1e3c6dff, 0x906a1eff];
        for (var i = 0; i < expectedColors.length; i++) {
          for (final shift in [0, 8, 16, 24]) {
            expect(
              (samples[i] >> shift) & 255,
              closeTo((expectedColors[i] >> shift) & 255, 2),
            );
          }
        }

        await tester.tap(find.byKey(const ValueKey('app-side-menu-account')));
        await tester.pumpAndSettle();
        expect(harness.accountOpened, 1);
        expect(_menuShowing(tester), isFalse);
        await open();
        expect(_menuShowing(tester), isTrue);
        expect(
          await _paintedCoverSamples(tester, tester.getRect(cover)),
          samples,
        );
        expect(
          tester.widget<RawImage>(cover).image!.isCloneOf(original),
          isTrue,
        );
        expect(client.requests, [url]);
        if (layout == 'phone') {
          const stock = bool.fromEnvironment('STOCK_DRAWER_COVER_PROVIDER');
          final frame = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const ValueKey<String>('side-menu-test-frame')),
          );
          Future<String> viewportDigest() async => (await tester.runAsync(
            () async {
              final image = await frame.toImage();
              try {
                return sha256
                    .convert(Uint8List.sublistView((await image.toByteData())!))
                    .toString();
              } finally {
                image.dispose();
              }
            },
          ))!;
          final pixels = <String>[await viewportDigest()];
          var now = tester.widget<Image>(find.byKey(_coverKey)).image;
          var replacements = 0;
          for (var sample = 1; sample <= 15; sample++) {
            tester.view.physicalSize = Size(390 - 4.0 * sample, 844);
            await tester.pumpAndSettle();
            final next = tester.widget<Image>(find.byKey(_coverKey)).image;
            expect(next, now, reason: 'effective decode target did not change');
            if (!identical(next, now)) replacements++;
            now = next;
            if (sample % 5 == 0) pixels.add(await viewportDigest());
          }
          expect(replacements, stock ? 15 : 0);
          expect(pixels.toSet(), hasLength(4));
          debugPrint('ARTWORK07_COVER providers=$replacements');
          debugPrint('ARTWORK07_PIXELS ${pixels.join(' ')}');
          tester.view.physicalSize = const Size(320, 844);
          await tester.pumpAndSettle();
          expect(tester.getSize(cover), const Size(236, 156));
          expect(
            await _paintedCoverSamples(tester, tester.getRect(cover)),
            samples,
          );
          expect(
            tester.widget<RawImage>(cover).image!.isCloneOf(original),
            isTrue,
          );
          expect(client.requests, [url]);
          expect(cache.currentSizeBytes, cacheBytes);
        }

        // Check actual Flutter focus and navigation after the cover warms.
        final library = find.byKey(const ValueKey('app-side-menu-library'));
        final libraryLabel = find.descendant(
          of: library,
          matching: find.text('المكتبة'),
        );
        final focus = Focus.of(tester.element(libraryLabel));
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasFocus, isTrue);
        await tester.tap(library);
        await tester.pumpAndSettle();
        expect(harness.picked, [TaskbarDestination.library]);
        expect(_menuShowing(tester), isFalse);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        debugNetworkImageHttpClientProvider = savedHttp;
        cache
          ..clear()
          ..clearLiveImages();
      }
    });
  }

  testWidgets('the page drag detector stays stable during drawer animation', (
    tester,
  ) async {
    await _pump(tester);
    final open = find.byKey(const ValueKey('app-side-menu-button'));
    final previous = debugOnRebuildDirtyWidget;
    var pageDetectorBuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final widget = element.widget;
      if (widget is GestureDetector && widget.child is AppSideMenuScope) {
        pageDetectorBuilds++;
      }
      previous?.call(element, builtOnce);
    };
    try {
      await tester.tap(open);
      await tester.pump();
      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(_menuShowing(tester), isTrue);
    debugPrint('Drawer page drag detector builds: $pageDetectorBuilds');
    expect(pageDetectorBuilds, lessThanOrEqualTo(1));
  });

  testWidgets('account sync timestamps do not rebuild the drawer rows', (
    tester,
  ) async {
    await _pump(tester, signedIn: true, fixtureCover: '');
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    final finder = find.byType(AppSideMenuPanel);
    final container = ProviderScope.containerOf(tester.element(finder));
    final account = container.read(
      animeWitcherAccountControllerProvider.notifier,
    ) as _SignedInAccount;
    expect(find.text('Viewer'), findsOneWidget);
    final previous = debugOnRebuildDirtyWidget;
    var drawerBuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is AppSideMenuPanel) drawerBuilds++;
      previous?.call(element, builtOnce);
    };
    try {
      for (var tick = 0; tick < 12; tick++) {
        account.syncOnly(tick);
        await tester.pump();
      }
      expect(drawerBuilds, 0);
      account.publishSignedOut();
      await tester.pump();
      expect(drawerBuilds, 0);
      expect(find.text('تسجيل الدخول'), findsOneWidget);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
  });

  testWidgets(
    'drawer profile updates preserve navigation rows, scroll, and actions',
    (tester) async {
      final harness = await _pump(
        tester,
        signedIn: true,
        fixtureCover: '',
        size: const Size(400, 620),
        fillerEntries: 18,
      );
      final open = find.byKey(const ValueKey('app-side-menu-button'));
      final close = find.byKey(const ValueKey('app-side-menu-close'));
      final panel = find.byType(AppSideMenuPanel, skipOffstage: false);
      final list = find.descendant(
        of: panel,
        matching: find.byType(ListView, skipOffstage: false),
        skipOffstage: false,
      );
      final scroll = find.descendant(
        of: list,
        matching: find.byType(Scrollable, skipOffstage: false),
        skipOffstage: false,
      );
      final container = ProviderScope.containerOf(tester.element(panel));
      final account = container.read(
        animeWitcherAccountControllerProvider.notifier,
      ) as _SignedInAccount;
      final nav = find.byKey(
        const ValueKey('app-side-menu-library'),
        skipOffstage: false,
      );
      final navPage = tester.element(_page);
      final position = tester.state<ScrollableState>(scroll).position;

      final previous = debugOnRebuildDirtyWidget;
      var listBuilds = 0;
      var rowBuilds = 0;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final widget = element.widget;
        if (widget is ListView) listBuilds++;
        if (widget.key case ValueKey<String>(value: final key)) {
          if (key == 'app-side-menu-library') rowBuilds++;
        }
        previous?.call(element, builtOnce);
      };

      Future<void> rename(String phase, {int count = 12}) async {
        final startList = listBuilds;
        final startRow = rowBuilds;
        for (var tick = 1; tick <= count; tick++) {
          account.publishName('  $phase $tick  ');
          await tester.pump();
        }
        final measured = (listBuilds - startList, rowBuilds - startRow);
        debugPrint('Drawer $phase $count profile updates: list/row $measured');
        expect(measured, (0, 0));
      }

      try {
        expect(_menuShowing(tester), isFalse);
        await rename('Closed');
        expect(_menuShowing(tester), isFalse);
        await tester.tap(open);
        await tester.pumpAndSettle();
        expect(find.text('Closed 12'), findsOneWidget);

        final visibleNav = tester.element(nav);
        await rename('Open');
        expect(find.text('Open 12'), findsOneWidget);
        expect(tester.element(nav), same(visibleNav));

        await tester.timedDrag(
          list,
          const Offset(0, -180),
          const Duration(seconds: 1),
        );
        await tester.pumpAndSettle();
        final offset = position.pixels;
        expect(offset, greaterThan(100));
        await tester.tap(close);
        await tester.pumpAndSettle();
        await rename('Scrolled', count: 4);
        await tester.tap(open);
        await tester.pumpAndSettle();
        expect(tester.state<ScrollableState>(scroll).position, same(position));
        expect(position.pixels, offset);
        expect(tester.element(_page), same(navPage));

        position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(find.text('Scrolled 4'), findsOneWidget);
        await tester.tap(nav);
        await tester.pumpAndSettle();
        expect(harness.picked, [TaskbarDestination.library]);
        expect(_menuShowing(tester), isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
    },
  );

  testWidgets('a short drawer lays out only the nearby menu entries', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 440), fillerEntries: 8);
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    final mountedRows = find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> &&
          key.value.startsWith('app-side-menu-page-filler-');
    }, skipOffstage: false);
    final mountedCount = mountedRows.evaluate().length;
    debugPrint('Initially mounted drawer filler rows: $mountedCount');
    expect(mountedCount, lessThan(8));
    final trailing = find.byKey(const ValueKey('app-side-menu-page-filler-7'));
    final list = find.descendant(of: _menu, matching: find.byType(ListView));
    await tester.dragUntilVisible(trailing, list, const Offset(0, -180));
    await tester.ensureVisible(trailing);
    await tester.pumpAndSettle();
    expect(trailing, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a broken cover keeps the account and menu usable', (
    tester,
  ) async {
    final url = Uri.https('cover.fixture.invalid', '/broken.png');
    final client = _FixtureImages(Uint8List.fromList([0xff, 0x13, 0x45]));
    final savedHttp = debugNetworkImageHttpClientProvider;
    debugNetworkImageHttpClientProvider = () => client;
    try {
      final harness = await _pump(
        tester,
        signedIn: true,
        fixtureCover: url.toString(),
      );
      await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
      await tester.pumpAndSettle();
      final fallback = find.descendant(
        of: find.byKey(_coverKey),
        matching: find.byType(SizedBox),
      );
      for (var frame = 0; frame < 100 && fallback.evaluate().isEmpty; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(fallback, findsOneWidget);
      expect(_decodedCover(), findsNothing);
      expect(client.requests, [url]);
      expect(find.text('Viewer'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('app-side-menu-account')));
      await tester.pumpAndSettle();
      expect(harness.accountOpened, 1);
      expect(_menuShowing(tester), isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugNetworkImageHttpClientProvider = savedHttp;
    }
  });

  testWidgets('the menu button opens the menu: account on top, ✕ top left', (
    tester,
  ) async {
    await _pump(tester);
    expect(_menuShowing(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();

    expect(_menuShowing(tester), isTrue);
    // The page is pushed to the right, the menu on the left.
    expect(tester.getTopLeft(_page).dx, greaterThan(200));
    expect(tester.getTopLeft(_menu).dx, closeTo(0, 0.5));
    expect(find.text('تسجيل الدخول'), findsOneWidget);
    expect(find.text('الرئيسية'), findsOneWidget);
    expect(find.text('المزيد'), findsOneWidget);

    final close = tester.getCenter(
      find.byKey(const ValueKey('app-side-menu-close')),
    );
    final account = tester.getCenter(
      find.byKey(const ValueKey('app-side-menu-account')),
    );
    // ✕ in the top-left corner, above the pages.
    expect(close.dx, lessThan(account.dx));
    expect(close.dx, lessThan(80));
    expect(
      close.dy,
      lessThan(
        tester.getCenter(find.byKey(const ValueKey('app-side-menu-home'))).dy,
      ),
    );
  });

  testWidgets('notification entry closes the sidebar before opening inbox', (
    tester,
  ) async {
    await _pump(tester, signedIn: true);
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('account-notifications-button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('الإشعارات'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('signed-in menu uses banner, larger avatar, and no email', (
    tester,
  ) async {
    await _pump(tester, signedIn: true);
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    final bell = find.byKey(const ValueKey('account-notifications-button'));
    final accountAvatar = find.byKey(const ValueKey('account-avatar-button'));
    expect(bell, findsOneWidget);
    expect(
      tester.getBottomLeft(bell).dy,
      lessThanOrEqualTo(tester.getTopLeft(accountAvatar).dy),
    );

    expect(find.text('Viewer'), findsOneWidget);
    expect(find.text('viewer@example.test'), findsNothing);

    final banner = find.byKey(
      const ValueKey<String>('app-side-menu-account-banner'),
    );
    expect(banner, findsOneWidget);
    final bannerRect = tester.getRect(banner);
    expect(bannerRect.height, greaterThanOrEqualTo(152));
    expect(bannerRect.width, greaterThanOrEqualTo(292));

    final close = find.byKey(const ValueKey<String>('app-side-menu-close'));
    final closeRect = tester.getRect(close);
    expect(closeRect.left, lessThanOrEqualTo(bannerRect.left + 12));
    expect(closeRect.top, lessThan(bannerRect.top + 28));
    expect(closeRect.bottom, lessThan(bannerRect.bottom));

    final avatar = find.byKey(const ValueKey<String>('account-avatar-button'));
    expect(tester.getRect(avatar).width, greaterThanOrEqualTo(76));

    final name = tester.widget<Text>(
      find.descendant(of: banner, matching: find.text('Viewer')),
    );
    expect(name.style?.fontSize, 22);

    final cover = tester.widget<Image>(
      find.byKey(const ValueKey<String>('app-side-menu-account-cover')),
    );
    expect(cover.fit, BoxFit.cover);
  });

  testWidgets('account banner scrolls with pages while close stays pinned', (
    tester,
  ) async {
    await _pump(
      tester,
      signedIn: true,
      size: const Size(400, 500),
      fillerEntries: 8,
    );
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();

    final banner = find.byKey(
      const ValueKey<String>('app-side-menu-account-banner'),
    );
    final close = find.byKey(const ValueKey<String>('app-side-menu-close'));
    final list = find.descendant(of: _menu, matching: find.byType(ListView));

    final bannerBefore = tester.getTopLeft(banner).dy;
    final closeBefore = tester.getTopLeft(close).dy;

    await tester.drag(list, const Offset(0, -80));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(banner).dy, lessThan(bannerBefore - 20));
    expect(tester.getTopLeft(close).dy, closeTo(closeBefore, 0.5));
  });

  testWidgets('✕, a tap on the page and the back button all close it', (
    tester,
  ) async {
    final harness = await _pump(tester);
    Future<void> open() async {
      await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
      await tester.pumpAndSettle();
      expect(_menuShowing(tester), isTrue);
    }

    await open();
    await tester.tap(find.byKey(const ValueKey('app-side-menu-close')));
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);

    await open();
    await tester.tapAt(const Offset(380, 500));
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);

    await open();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);
    // Closing the menu is all the back button did.
    expect(harness.backWhenClosed, 0);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(harness.backWhenClosed, 1);
  });

  testWidgets('pulling the page right opens it, pulling left shuts it', (
    tester,
  ) async {
    await _pump(tester);

    await tester.timedDragFrom(
      const Offset(150, 500),
      const Offset(220, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isTrue);

    await tester.timedDragFrom(
      const Offset(380, 500),
      const Offset(-250, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('a short pull springs back shut', (tester) async {
    await _pump(tester);

    await tester.timedDragFrom(
      const Offset(150, 500),
      const Offset(60, 0),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('no pull opens it over a page pushed inside a tab', (
    tester,
  ) async {
    final harness = await _pump(tester);
    // Opened and shut once first: shutting must leave it reading as shut.
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-side-menu-close')));
    await tester.pumpAndSettle();
    harness.canOpen = false;

    await tester.timedDragFrom(
      const Offset(150, 500),
      const Offset(220, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('a page and the account open from the menu, which then shuts', (
    tester,
  ) async {
    final harness = await _pump(tester);

    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-side-menu-library')));
    await tester.pumpAndSettle();
    expect(harness.picked, [TaskbarDestination.library]);
    expect(_menuShowing(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-side-menu-account')));
    await tester.pumpAndSettle();
    expect(harness.accountOpened, 1);
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('outside the side-menu layout the button draws nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AppSideMenuButton())),
    );
    expect(find.byKey(const ValueKey('app-side-menu-button')), findsNothing);
  });

  testWidgets('top bar hides page menu buttons and keeps its own control', (
    tester,
  ) async {
    var opened = 0;
    void open() => opened++;
    for (final showPageButtons in [true, false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: AppSideMenuScope(
            open: open,
            showPageButtons: showPageButtons,
            child: const Scaffold(
              body: Column(
                children: [
                  AppSideMenuButton(key: ValueKey('page-menu')),
                  AppSideMenuButton(
                    key: ValueKey('navigation-menu'),
                    inNavigationBar: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('app-side-menu-button')),
        findsNWidgets(showPageButtons ? 2 : 1),
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('navigation-menu')),
          matching: find.byType(InkWell),
        ),
      );
    }
    expect(opened, 3);
  });

  testWidgets('the More pages sit under the tabs and open from the menu', (
    tester,
  ) async {
    final harness = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pumpAndSettle();

    final settings = find.byKey(const ValueKey('app-side-menu-page-settings'));
    expect(
      tester.getTopLeft(settings).dy,
      greaterThan(
        tester.getTopLeft(find.byKey(const ValueKey('app-side-menu-home'))).dy,
      ),
    );
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(harness.settingsOpened, 1);
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('the dock retains only its contents while the drawer moves', (
    tester,
  ) async {
    await _pump(tester, withDock: true);
    final blur = find.descendant(
      of: find.byType(CustomBottomNavBar),
      matching: find.byType(BackdropFilter),
    );
    final backdrop = tester.renderObject<RenderBackdropFilter>(blur);
    final contents = backdrop.child!;
    expect(contents.isRepaintBoundary, isFalse);

    for (final button in ['app-side-menu-button', 'app-side-menu-close']) {
      await tester.tap(find.byKey(ValueKey(button)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 68));
      expect(backdrop.isRepaintBoundary, isFalse);
      expect(contents.isRepaintBoundary, isTrue);
      expect(
        contents.size.height,
        lessThanOrEqualTo(CustomBottomNavBar.height),
      );
      final layer = contents.debugLayer! as OffsetLayer;
      // The scene can be retained too, so use the dock's position in the
      // window instead of assuming its layer offset is in global coordinates.
      final offset = contents.localToGlobal(Offset.zero);
      await tester.pump(const Duration(milliseconds: 32));
      expect(contents.debugLayer, same(layer));
      expect(contents.localToGlobal(Offset.zero), isNot(offset));

      await tester.pumpAndSettle();
      expect(tester.renderObject<RenderBackdropFilter>(blur), same(backdrop));
      expect(backdrop.child, same(contents));
      expect(contents.isRepaintBoundary, isFalse);
      expect(contents.debugLayer, isNull);
      expect(layer.attached, isFalse);
    }
  });

  testWidgets(
    'the first visible tick retains rows and uses the latest actions',
    (tester) async {
      final activeFrom = <bool>[];
      await _pump(
        tester,
        entriesBuilder: (_, _, visible) => [
          AppSideMenuEntry(
            id: 'updates-while-open',
            icon: Icons.settings_rounded,
            label: 'إعدادات إضافية',
            onTap: () => activeFrom.add(visible),
          ),
          AppSideMenuEntry(
            id: 'selection-changes',
            icon: Icons.search_rounded,
            label: 'خيار البحث',
            selected: visible,
            onTap: () {},
          ),
        ],
      );
      final stableRow = find.byKey(
        const ValueKey<String>('app-side-menu-page-updates-while-open'),
        skipOffstage: false,
      );
      final panel = find.byType(AppSideMenuPanel, skipOffstage: false);
      bool isSelected() =>
          tester.widget<AppSideMenuPanel>(panel).entries.last.selected;
      expect(isSelected(), isFalse);
      final closedRow = tester.widget(stableRow);

      await tester.tap(
        find.byKey(const ValueKey<String>('app-side-menu-button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget(stableRow), same(closedRow));
      expect(isSelected(), isTrue);
      await tester.pumpAndSettle();
      await tester.tap(stableRow);
      await tester.pumpAndSettle();

      expect(activeFrom, [true]);
      expect(isSelected(), isFalse);
      expect(tester.widget(stableRow), same(closedRow));
      expect(_menuShowing(tester), isFalse);
    },
  );

  testWidgets('drawer paint layers are retained only during travel', (
    tester,
  ) async {
    await _pump(tester, withDock: true);
    final page = tester.renderObject(_page);
    final panel = tester.renderObject(_menu);
    Set<RenderObject> boundaries(RenderObject leaf) => {
      for (RenderObject? node = leaf; node != null; node = node.parent)
        if (node.isRepaintBoundary) node,
    };

    for (final button in [
      'app-side-menu-button',
      'app-side-menu-close',
      'app-side-menu-button',
      'app-side-menu-close',
    ]) {
      final restingPage = boundaries(page);
      final restingPanel = boundaries(panel);
      await tester.tap(find.byKey(ValueKey(button)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 68));

      final pagePaint = boundaries(page).difference(restingPage).single;
      final panelPaint = boundaries(panel).difference(restingPanel).single;
      final pageLayer = pagePaint.debugLayer;
      final panelLayer = panelPaint.debugLayer;
      expect(pageLayer, isA<OffsetLayer>());
      expect(panelLayer, isA<OffsetLayer>());
      final startPage = tester.getTopLeft(_page);
      final startPanel = tester.getTopLeft(_menu);

      await tester.pump(const Duration(milliseconds: 32));
      expect(pagePaint.debugLayer, same(pageLayer));
      expect(panelPaint.debugLayer, same(panelLayer));
      expect(tester.getTopLeft(_page), isNot(startPage));
      expect(tester.getTopLeft(_menu), isNot(startPanel));

      await tester.pumpAndSettle();
      expect(boundaries(page), restingPage);
      expect(boundaries(panel), restingPanel);
      expect(pageLayer?.attached, isFalse);
      expect(panelLayer?.attached, isFalse);
      expect(pageLayer?.debugDisposed, isTrue);
      expect(panelLayer?.debugDisposed, isTrue);
    }
  });

  testWidgets(
    'a fast RTL drawer drag can be interrupted without retaining a layer',
    (tester) async {
      await _pump(tester);
      final close = find.byKey(
        const ValueKey<String>('app-side-menu-close'),
        skipOffstage: false,
      );
      final leaves = [
        tester.renderObject(_page),
        tester.renderObject(_menu),
        tester.renderObject(close),
      ];
      Set<RenderObject> ancestors() => {
        for (final leaf in leaves)
          for (RenderObject? node = leaf; node != null; node = node.parent)
            node,
      };

      for (final reverse in [false, true]) {
        final cold = {
          for (final box in ancestors())
            box: (box.isRepaintBoundary, box.debugLayer),
        };
        final drag = await tester.startGesture(const Offset(150, 500));
        await drag.moveBy(
          const Offset(45, 0),
          timeStamp: const Duration(milliseconds: 14),
        );
        await drag.moveBy(
          const Offset(90, 0),
          timeStamp: const Duration(milliseconds: 28),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(_menuShowing(tester), isTrue);
        final active = ancestors().where(
          (box) => box.isRepaintBoundary && cold[box]?.$1 == false,
        );
        expect(active.length, greaterThanOrEqualTo(3));
        final layers = active.map((box) => box.debugLayer!).toList();
        expect(
          layers.every((layer) => layer.attached && !layer.debugDisposed),
          isTrue,
        );
        if (!reverse) {
          expect(active.every((box) => cold[box]?.$2 == null), isTrue);
          await drag.cancel(timeStamp: const Duration(milliseconds: 32));
          // A recognizer can finish an already accepted pointer cancel with
          // its last positive velocity. Interrupt that fast opening with Back.
          await tester.binding.handlePopRoute();
        } else {
          await drag.moveBy(
            const Offset(-160, 0),
            timeStamp: const Duration(milliseconds: 42),
          );
          await drag.moveBy(
            const Offset(-25, 0),
            timeStamp: const Duration(milliseconds: 46),
          );
          await drag.up(timeStamp: const Duration(milliseconds: 48));
        }
        await tester.pumpAndSettle();
        expect(
          _menuShowing(tester),
          isFalse,
          reason: reverse ? 'reverse' : 'Back',
        );
        expect(_page.hitTestable(), findsOneWidget);
        expect(
          layers.every((layer) => !layer.attached && layer.debugDisposed),
          isTrue,
        );
      }
    },
  );

  testWidgets(
    'the open and close ink stay in button-size layers only while moving',
    (tester) async {
      await _pump(tester);
      final open = find.byKey(const ValueKey<String>('app-side-menu-button'));
      final close = find.byKey(
        const ValueKey<String>('app-side-menu-close'),
        skipOffstage: false,
      );
      final openInk = tester.renderObject(open);
      final closeIcon = tester.renderObject(close);
      Set<RenderBox> boundaries(RenderObject leaf) => {
        for (RenderObject? node = leaf; node != null; node = node.parent)
          if (node is RenderBox && node.isRepaintBoundary) node,
      };
      final stationaryOpen = boundaries(openInk);
      final stationaryClose = boundaries(closeIcon);
      for (final tap in [open, close]) {
        await tester.tap(tap);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 68));
        final layers = [
          boundaries(openInk).difference(stationaryOpen).first,
          boundaries(closeIcon).difference(stationaryClose).first,
        ];
        for (final layer in layers) {
          expect(layer.size.width, lessThanOrEqualTo(48));
          expect(layer.size.height, lessThanOrEqualTo(48));
          expect(layer.debugLayer, isA<OffsetLayer>());
        }
        final handles = layers.map((box) => box.debugLayer!).toList();
        await tester.pump(const Duration(milliseconds: 32));
        expect(layers.map((box) => box.debugLayer), orderedEquals(handles));
        await tester.pumpAndSettle();
        expect(boundaries(openInk), stationaryOpen);
        expect(boundaries(closeIcon), stationaryClose);
        expect(handles.every((layer) => !layer.attached), isTrue);
        expect(handles.every((layer) => layer.debugDisposed), isTrue);
      }
    },
  );

  testWidgets('unchanged entries retain the list delegate and update actions', (
    tester,
  ) async {
    final activeFrom = <bool>[];
    await _pump(
      tester,
      entriesBuilder: (_, _, visible) => [
        AppSideMenuEntry(
          id: 'updates-while-open',
          icon: Icons.settings_rounded,
          label: 'إعدادات إضافية',
          onTap: () => activeFrom.add(visible),
        ),
      ],
    );
    final list = find.descendant(
      of: _menu,
      matching: find.byType(ListView, skipOffstage: false),
      skipOffstage: false,
    );
    final restingDelegate = tester.widget<ListView>(list).childrenDelegate;

    await tester.tap(
      find.byKey(const ValueKey<String>('app-side-menu-button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      tester.widget<ListView>(list).childrenDelegate,
      same(restingDelegate),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey<String>('app-side-menu-page-updates-while-open'),
      ),
    );
    await tester.pumpAndSettle();

    expect(activeFrom, [true]);
    expect(
      tester.widget<ListView>(list).childrenDelegate,
      same(restingDelegate),
    );
    expect(_menuShowing(tester), isFalse);
  });

  testWidgets('reordered destination rows dispatch to the latest owner', (
    tester,
  ) async {
    final reconfigured = ValueNotifier(false);
    addTearDown(reconfigured.dispose);
    final original = <TaskbarDestination>[];
    final replacement = <TaskbarDestination>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animeWitcherAccountControllerProvider.overrideWith(
            _SignedOutAccount.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: reconfigured,
              builder: (_, changed, _) => AppSideMenuPanel(
                destinations: changed
                    ? const [TaskbarDestination.search, TaskbarDestination.home]
                    : const [
                        TaskbarDestination.home,
                        TaskbarDestination.search,
                      ],
                currentBranchIndex: TaskbarDestination.home.branchIndex,
                onDestination: changed ? replacement.add : original.add,
                onAccount: () {},
                onClose: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey<String>('app-side-menu-search'));
    final home = find.byKey(const ValueKey<String>('app-side-menu-home'));
    final row = tester.widget(search);
    expect(
      tester.getTopLeft(search).dy,
      greaterThan(tester.getTopLeft(home).dy),
    );
    reconfigured.value = true;
    await tester.pumpAndSettle();
    expect(tester.widget(search), same(row));
    expect(tester.getTopLeft(search).dy, lessThan(tester.getTopLeft(home).dy));
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(original, isEmpty);
    expect(replacement, [TaskbarDestination.search]);
  });

  testWidgets('the menu retains its panel while the page slides', (
    tester,
  ) async {
    await _pump(tester);
    final panel = find.byType(AppSideMenuPanel, skipOffstage: false);
    await tester.tap(find.byKey(const ValueKey('app-side-menu-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    await tester.pump(const Duration(milliseconds: 16));
    final before = tester.widget<AppSideMenuPanel>(panel);
    final scrim = find.byKey(const ValueKey<String>('app-side-menu-scrim'));
    final dragTarget = tester.widget<GestureDetector>(scrim);
    final focusGates = find.descendant(
      of: find.byType(AppSideMenuShell),
      matching: find.byType(ExcludeFocus),
    );
    final gates = tester.widgetList<ExcludeFocus>(focusGates).toList();
    expect(gates.map((gate) => gate.excluding), containsAll([false, true]));
    final offset = tester.getTopLeft(_page).dx;

    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getTopLeft(_page).dx, greaterThan(offset));
    expect(tester.widget<AppSideMenuPanel>(panel), same(before));
    expect(tester.widget<GestureDetector>(scrim), same(dragTarget));
    expect(tester.widgetList<ExcludeFocus>(focusGates), orderedEquals(gates));

    await tester.pumpAndSettle();
    expect(_menuShowing(tester), isTrue);
  });
}
