import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/settings/presentation/account_management_screens.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';

const _cover = 'https://covers.test/o/banner%2Fcover.jpg?alt=media&token=a%2Bb';
const _differentSignature =
    'https://covers.test/o/banner%2Fcover.jpg?alt=media&token=c%2Bd';
const _profile = AnimeWitcherProfile(
  documentId: 'profile-1',
  uid: 'user-1',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'Cover Reader',
  email: 'cover-reader@fixture.test',
  coverUrl: _cover,
);
const _frame = ValueKey<String>('cover-overlap-frame');
const _menuCover = ValueKey<String>('app-side-menu-account-cover');
const _stock = bool.fromEnvironment('STOCK_ACCOUNT_COVER');

class _SignedIn extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _profile);
}

class _HeldHttp extends Fake implements HttpClient {
  final requests = <_Request>[];
  int bodyBytesRead = 0;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final request = _Request(url);
    requests.add(request);
    return request;
  }

  void release(Uint8List bytes, {int status = HttpStatus.ok}) {
    for (final request in requests) {
      if (!request.result.isCompleted) {
        request.result.complete(_Response(bytes, status, this));
      }
    }
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.uri);

  final Uri uri;
  final result = Completer<HttpClientResponse>();

  @override
  Future<HttpClientResponse> close() => result.future;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.bytes, this.statusCode, this.owner);

  final Uint8List bytes;
  final _HeldHttp owner;

  @override
  final int statusCode;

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
  }) {
    owner.bodyBytesRead += bytes.length;
    return Stream<List<int>>.value(bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Uint8List> _coverFixture() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(const Color(0xff273b73), BlendMode.src);
  for (var y = 0; y < 640; y += 14) {
    for (var x = 0; x < 1280; x += 25) {
      canvas.drawRect(
        Rect.fromLTWH(x.toDouble(), y.toDouble(), 25, 14),
        Paint()
          ..color = Color.fromARGB(
            255,
            (3 * x + 7 * y) % 256,
            (19 * x + 11 * y) % 256,
            (17 * x + 29 * y) % 256,
          ),
      );
    }
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(1280, 640);
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<void> _pumpShell(
  WidgetTester tester,
  GlobalKey<NavigatorState> nav,
  _HeldHttp http,
) async {
  tester.view.physicalSize = const Size(856, 1852);
  tester.view.devicePixelRatio = 2;
  final oldHttp = debugNetworkImageHttpClientProvider;
  final oldQuality = highQualityArtwork.value;
  imageCache
    ..clear()
    ..clearLiveImages();
  highQualityArtwork.value = false;
  debugNetworkImageHttpClientProvider = () => http;
  addTearDown(() {
    debugNetworkImageHttpClientProvider = oldHttp;
    highQualityArtwork.value = oldQuality;
    imageCache
      ..clear()
      ..clearLiveImages();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.runAsync(
    () => TestFonts.loadFamily('Readex Pro', [
      'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
      'assets/fonts/readex_pro/ReadexPro-Bold.ttf',
    ]),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(_SignedIn.new),
        accountNotificationCountProvider.overrideWith((ref) async => 0),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
      child: MaterialApp(
        navigatorKey: nav,
        theme: ThemeData(fontFamily: 'Readex Pro'),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => RepaintBoundary(key: _frame, child: child),
        home: AppSideMenuShell(
          destinations: const [TaskbarDestination.home],
          currentBranchIndex: TaskbarDestination.home.branchIndex,
          onDestination: (_) {},
          onAccount: () {
            unawaited(
              nav.currentState!.push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => const AnimeWitcherAccountScreen(),
                ),
              ),
            );
          },
          canOpen: () => true,
          canPopWhenClosed: true,
          onBackWhenClosed: () {},
          child: const Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: AppSideMenuButton(),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(http.requests.map((request) => request.uri), [Uri.parse(_cover)]);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byType(AppSideMenuButton));
  await tester.pumpAndSettle();
  expect(find.byKey(_menuCover), findsOneWidget);
}

Future<void> _tapAccount(WidgetTester tester) async {
  await _openMenu(tester);
  final banner = find.byKey(const ValueKey<String>('app-side-menu-account'));
  await tester.tap(banner);
  await tester.pumpAndSettle();
  expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
}

Future<void> _pushEditor(
  WidgetTester tester,
  GlobalKey<NavigatorState> nav,
  AnimeWitcherProfile profile,
) async {
  unawaited(
    nav.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AnimeWitcherProfileEditScreen(profile: profile),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(AnimeWitcherProfileEditScreen), findsOneWidget);
}

Finder _loaded() => find.byWidgetPredicate(
  (widget) =>
      widget is RawImage && widget.fit == BoxFit.cover && widget.image != null,
);

Future<void> _waitForFrame(WidgetTester tester) async {
  for (var i = 0; i < 80 && _loaded().evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(_loaded(), findsOneWidget);
  await tester.pumpAndSettle();
}

Future<String> _viewportDigest(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final rgba = (await image.toByteData())!;
      return sha256.convert(rgba.buffer.asUint8List()).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets(
    'routed drawer, account and editor load one signed cover during overlap',
    (tester) async {
      final nav = GlobalKey<NavigatorState>();
      final http = _HeldHttp();
      final bytes = (await tester.runAsync(_coverFixture))!;
      await _pumpShell(tester, nav, http);
      await _tapAccount(tester);
      await _pushEditor(tester, nav, _profile);

      final before = http.requests.length;
      expect(http.requests.map((request) => request.uri).toSet(), {
        Uri.parse(_cover),
      });
      expect(before, _stock ? 2 : 1);
      expect(_loaded(), findsNothing);
      http.release(bytes);
      await _waitForFrame(tester);
      final editor = tester.widget<RawImage>(_loaded()).image!;
      expect((editor.width, editor.height), (856, 428));
      final editorFrame = await _viewportDigest(tester);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await _waitForFrame(tester);
      final accountFrame = await _viewportDigest(tester);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await _openMenu(tester);
      await _waitForFrame(tester);
      final drawer = tester.widget<RawImage>(_loaded()).image!;
      expect((drawer.width, drawer.height), (780, 390));
      final drawerFrame = await _viewportDigest(tester);
      expect(http.requests.length, before);
      expect(http.bodyBytesRead, before * bytes.length);
      debugPrint(
        'art0095 requests=$before bytes=${http.bodyBytesRead} '
        'fixture=${bytes.length} frames=$editorFrame,$accountFrame,$drawerFrame',
      );
      expect(tester.takeException(), isNull);

      // A third decode size after the first transfer finished must still
      // request the cover normally; the encoded bytes are not retained.
      tester.view.physicalSize = const Size(920, 1852);
      await tester.pumpAndSettle();
      await _pushEditor(tester, nav, _profile);
      expect(http.requests, hasLength(before + 1));
      expect(http.requests.last.uri, Uri.parse(_cover));
      http.release(bytes);
      await _waitForFrame(tester);
      expect(tester.widget<RawImage>(_loaded()).image!.width, 920);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'signed URL, account boundary and failed transfer retry stay separate',
    (tester) async {
      final nav = GlobalKey<NavigatorState>();
      final http = _HeldHttp();
      final bytes = (await tester.runAsync(_coverFixture))!;
      await _pumpShell(tester, nav, http);
      await _pushEditor(tester, nav, _profile.copyWith(uid: 'second-user'));
      expect(
        http.requests.map((request) => request.uri),
        List.filled(2, Uri.parse(_cover)),
      );
      http.release(bytes);
      await _waitForFrame(tester);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await _pushEditor(
        tester,
        nav,
        _profile.copyWith(coverUrl: _differentSignature),
      );
      expect(
        http.requests.map((request) => request.uri).toList().last,
        Uri.parse(_differentSignature),
      );
      expect(http.requests, hasLength(3));

      http.release(Uint8List(0), status: HttpStatus.notFound);
      await tester.pumpAndSettle();
      expect(_loaded(), findsNothing);
      expect(find.text('تغيير الغلاف'), findsOneWidget);
      expect(tester.takeException(), isNull);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await _pushEditor(
        tester,
        nav,
        _profile.copyWith(coverUrl: _differentSignature),
      );
      expect(http.requests, hasLength(4));
      expect(http.requests.last.uri, Uri.parse(_differentSignature));
      http.release(bytes);
      await _waitForFrame(tester);
      expect(find.text('تغيير الغلاف'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
