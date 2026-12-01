import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_image_crop_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Future<void> _drain(WidgetTester tester, {int limit = 100}) async {
  for (var i = 0; i < limit; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Uint8List _image() {
  const width = 300, height = 240;
  final storage = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      storage[i] = (x * 37 + y * 17) & 255;
      storage[i + 1] = (x * 19 + y * 23) & 255;
      storage[i + 2] = (x * 11 + y * 7) & 255;
      storage[i + 3] = 160 + ((x + y) & 63);
    }
  }
  return img.encodePng(
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: storage.buffer,
      order: img.ChannelOrder.rgba,
    ),
  );
}

void main() {
  testWidgets('closing during source buffer creation leaves no crop', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final encoded = _image();
    var done = false;
    Uint8List? result;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showAnimeWitcherAccountImageCropper(
                  context,
                  bytes: encoded,
                  kind: AnimeWitcherProfileImageKind.avatar,
                );
                done = true;
              },
              child: const Text('Open crop'),
            ),
          ),
        ),
      ),
    );
    debugPrint('ARTWORK_0084_OPEN_BEGIN');
    await tester.tap(find.text('Open crop'));
    await tester.pump();
    // The full-screen route can still be offstage in its opening frame.
    final cropBar = find.byType(AppBar, skipOffstage: false);
    expect(cropBar, findsOneWidget);
    final cropForm = tester.element(cropBar);
    final route = ModalRoute.of(cropForm)!;
    expect(route.isActive, isTrue);
    navigator.currentState!.removeRoute(route);
    // Dispose the route before advancing the measured continuation window.
    await tester.pump();
    await tester.pump();
    expect(cropForm.mounted, isFalse);
    debugPrint('ARTWORK_0084_ROUTE_UNMOUNTED');
    await _drain(tester);
    debugPrint('ARTWORK_0084_OPEN_END');
    expect(done, isTrue);
    expect(result, isNull);
    expect(find.text('Open crop'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final kind in AnimeWitcherProfileImageKind.values) {
    testWidgets('crop app bar keeps themed size and viewport on ${kind.name}', (
      tester,
    ) async {
      final boundary = GlobalKey();
      final encoded = _image();
      var closed = false;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: ThemeData(
              appBarTheme: const AppBarThemeData(toolbarHeight: 73),
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    await showAnimeWitcherAccountImageCropper(
                      context,
                      bytes: encoded,
                      kind: kind,
                    );
                    closed = true;
                  },
                  child: const Text('Open crop'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open crop'));
      await tester.pump();
      final slider = find.byType(Slider);
      for (var i = 0; i < 250 && slider.evaluate().isEmpty; i++) {
        await _drain(tester, limit: 1);
      }
      expect(slider, findsOneWidget);
      await tester.pumpAndSettle();
      final toolbar = find.byType(NavigationToolbar);
      expect(toolbar, findsOneWidget);
      expect(tester.getSize(toolbar).height, 73);
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      Future<String> hash() async => (await tester.runAsync(() async {
        final screenshot = await render.toImage();
        try {
          return sha256
              .convert(Uint8List.sublistView((await screenshot.toByteData())!))
              .toString();
        } finally {
          screenshot.dispose();
        }
      }))!;
      final snapshots = <String>[await hash()];
      debugPrint('ARTWORK_0085_BAR_BEGIN ${kind.name}');
      for (final scale in [0.61, 0.39, 0.55, 0.23, 0.81, 0.73]) {
        tester.widget<Slider>(slider).onChanged!(scale);
        await tester.pump(const Duration(milliseconds: 16));
        snapshots.add(await hash());
      }
      debugPrint('ARTWORK_0085_BAR_END ${kind.name}');
      expect(snapshots.toSet(), hasLength(7));
      debugPrint('ARTWORK_0085_RGBA ${kind.name} ${snapshots.join(' ')}');
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
