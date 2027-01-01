import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _base = Color(0xff303030);

Widget _screen(
  Widget child, {
  TextDirection direction = TextDirection.ltr,
  bool reduceMotion = false,
}) => Directionality(
  textDirection: direction,
  child: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Theme(
      data: ThemeData(
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          surfaceContainerHighest: _base,
        ),
      ),
      child: child,
    ),
  ),
);

void _size(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 280);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<List<int>> _sample(
  WidgetTester tester,
  GlobalKey boundaryKey,
  List<Offset> points,
) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(boundaryKey),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return [
        for (final point in points)
          rgba.getUint8(
            4 * (point.dy.floor() * image.width + point.dx.floor()),
          ),
      ];
    } finally {
      image.dispose();
    }
  }))!;
}

Future<String> _shaderFrameHash(WidgetTester t, GlobalKey key) async {
  final boundary=t.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await t.runAsync(() async {
    final image=await boundary.toImage();
    try {final bytes=(await image.toByteData(format:ui.ImageByteFormat.rawRgba))!; return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes,bytes.lengthInBytes)).toString();}
    finally {image.dispose();}
  }))!;
}

void main() {
  for(final direction in TextDirection.values) {
    testWidgets('shimmer gradient sharing preserves exact phase ${direction.name}', (t) async {
      _size(t);
      final key=GlobalKey();
      Widget group(double width,double height)=>ShimmerPlaceholder.group(child:ColoredBox(color:_base,child:SizedBox(width:width,height:height)));
      Widget screen({bool reduced=false})=>_screen(RepaintBoundary(key:key,child:Stack(children:[
        for(var i=0;i<8;i++) Positioned(left:50,top:8.0+26*i,child:group(52.0+3*i,18.0+2*(i%3))),
        Positioned(left:120,top:8,child:group(70,24)),
        Positioned(left:50,top:220,child:Theme(data:ThemeData(colorScheme:const ColorScheme.dark(primary:Colors.red,surfaceContainerHighest:_base)),child:group(90,20))),
        Positioned(left:50,top:246,child:ShimmerPlaceholder.rectangular(width:70,height:20,borderRadius:4)),
      ])),direction:direction,reduceMotion:reduced);
      await t.pumpWidget(screen());
      await t.pump();
      expect(t.binding.transientCallbackCount,1);
      const baseline=bool.fromEnvironment('SHIMMER_GRADIENT_SHARING_BASELINE');
      final elapsed=<int>[0,450,60,120,270,450,150,450];
      final counts=<int>[0,10,10,10,1,0,0,10];
      final uniqueCounts=<int>[];
      final hashes=<String>[];
      Set<ui.Shader>? firstWave;
      Set<ui.Shader> readShaders(int layerCount) {
        final layers=t.layers.whereType<ShaderMaskLayer>().toList();
        expect(layers,hasLength(layerCount));
        final shaders=layers.map((layer)=>layer.shader).whereType<ui.Shader>().toList();
        expect(shaders,hasLength(layerCount));
        final unique=Set<ui.Shader>.identity()..addAll(shaders);
        if(layerCount==10) {
          final frequencies=Map<ui.Shader,int>.identity();
          for(final shader in shaders) {frequencies[shader]=(frequencies[shader]??0)+1;}
          final repeats=frequencies.values.toList()..sort();
          expect(repeats,baseline?List<int>.filled(10,1):[1,1,8]);
          final rects=layers.map((layer)=>layer.maskRect).whereType<Rect>().toSet();
          expect(rects,hasLength(10));
          expect(rects.map((rect)=>rect.top).toSet().length,greaterThan(1));
        }
        return unique;
      }
      for(var i=0;i<elapsed.length;i++) {
        if(i>0) await t.pump(Duration(milliseconds:elapsed[i]));
        final unique=readShaders(counts[i]);
        uniqueCounts.add(unique.length);
        hashes.add(await _shaderFrameHash(t,key));
        if(i==1) firstWave=unique;
        if(i==7) expect(unique.intersection(firstWave!),isEmpty);
      }
      expect(uniqueCounts,baseline?counts:[0,3,3,3,1,0,0,3]);
      expect(hashes[0],hashes[5]);
      expect(hashes[0],hashes[6]);
      expect(hashes[1],hashes[7]);
      expect(hashes.toSet(),hasLength(5));
      await t.pumpWidget(screen(reduced:true));
      await t.pump();
      expect(t.binding.transientCallbackCount,0);
      expect(readShaders(0),isEmpty);
      final reducedHash=await _shaderFrameHash(t,key);
      expect(reducedHash,hashes[0]);
      await t.pumpWidget(screen());
      await t.pump();
      expect(t.binding.transientCallbackCount,1);
      expect(readShaders(0),isEmpty);
      expect(await _shaderFrameHash(t,key),hashes[0]);
      await t.pump(const Duration(milliseconds:450));
      final rejoined=readShaders(10);
      expect(rejoined.length,baseline?10:3);
      expect(rejoined.intersection(firstWave!),isEmpty);
      final rejoinedHash=await _shaderFrameHash(t,key);
      expect(rejoinedHash,hashes[1]);
      debugPrint('SHIMMER_GRADIENT_SHARING ${direction.name} layers=$counts unique=$uniqueCounts rejoined=${rejoined.length} frames=${hashes.join(",")}/$reducedHash/$rejoinedHash');
      await t.pumpWidget(_screen(const SizedBox.shrink()));
      await t.pump();
      expect(t.binding.transientCallbackCount,0);
      expect(t.binding.hasScheduledFrame,isFalse);
      expect(t.layers.whereType<ShaderMaskLayer>(),isEmpty);
    });
  }


  for (final direction in TextDirection.values) {
    testWidgets('one screen-aligned wave in ${direction.name} past 8 seconds', (
      tester,
    ) async {
      _size(tester);
      final key = GlobalKey();
      await tester.pumpWidget(
        _screen(
          RepaintBoundary(
            key: key,
            child: Stack(
              children: [
                for (final y in [10.0, 60.0])
                  for (final x in [45.0, 215.0])
                    Positioned(
                      left: x,
                      top: y,
                      child: ShimmerPlaceholder.rectangular(
                        width: 70,
                        height: 24,
                        borderRadius: 4,
                      ),
                    ),
                Positioned(
                  left: 45,
                  top: 110,
                  child: ShimmerPlaceholder.group(
                    child: const ColoredBox(
                      color: _base,
                      child: SizedBox(width: 70, height: 24),
                    ),
                  ),
                ),
              ],
            ),
          ),
          direction: direction,
        ),
      );
      await tester.pump();
      const points = [
        Offset(80, 20),
        Offset(250, 20),
        Offset(80, 70),
        Offset(250, 70),
        Offset(80, 120),
      ];
      expect(tester.binding.transientCallbackCount, 1);
      expect(await _sample(tester, key, points), everyElement(0x30));
      // Phase ~0.3. The left column, both rows, and the grouped silhouette
      // see the same point in the band; the right column remains at base.
      await tester.pump(const Duration(milliseconds: 450));
      final left = await _sample(tester, key, points);
      expect(left[0], greaterThan(0x30));
      expect(left[2], closeTo(left[0], 1));
      expect(left[4], closeTo(left[0], 1));
      expect(left[1], 0x30);
      expect(left[3], 0x30);
      expect(tester.layers.whereType<ShaderMaskLayer>(), hasLength(1));

      // Phase ~0.66. The same wave has now reached the right column.
      await tester.pump(const Duration(milliseconds: 540));
      final right = await _sample(tester, key, points);
      expect(right[1], greaterThan(0x30));
      expect(right[3], closeTo(right[1], 1));
      expect(right[0], 0x30);
      expect(right[4], 0x30);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);

      // Every three periods has the same phase, not a 3s animation budget.
      await tester.pump(const Duration(milliseconds: 4500));
      expect(await _sample(tester, key, points), right);
      await tester.pump(const Duration(milliseconds: 4500));
      expect(await _sample(tester, key, points), right);
      await tester.pump(const Duration(milliseconds: 960));
      expect(await _sample(tester, key, points), left);
      expect(tester.binding.transientCallbackCount, 1);
      await tester.pumpWidget(_screen(const Text('ready')));
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
    });
  }

  testWidgets('shimmer sleeps offscreen and wakes on scrolling back', (
    tester,
  ) async {
    _size(tester);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      _screen(
        Center(
          child: SizedBox(
            height: 110,
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  RepaintBoundary(
                    child: ShimmerPlaceholder.rectangular(
                      key: const ValueKey('kept-in-cache'),
                      width: 180,
                      height: 90,
                    ),
                  ),
                  const SizedBox(height: 500),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 1);

    scroll.jumpTo(200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    // The clipped child is mounted and retains its layer, but is idle.
    expect(find.byKey(const ValueKey('kept-in-cache')), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);

    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.binding.transientCallbackCount, 1);
    scroll.jumpTo(200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(_screen(const SizedBox.shrink()));
    await tester.pump();
    expect(scroll.hasClients, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('one clock sleeps behind opaque routes and wakes on return', (
    tester,
  ) async {
    _size(tester);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: Scaffold(
          body: ShimmerPlaceholder.rectangular(width: 100, height: 80),
        ),
      ),
    );
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 1);

    nav.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('next'))),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 1);
  });

  testWidgets(
    'retained silhouettes wake when a partial iOS Back swipe is canceled',
    (tester) async {
      _size(tester);
      final nav = GlobalKey<NavigatorState>();
      final capture = GlobalKey();
      final loading = ValueNotifier(false);
      addTearDown(loading.dispose);
      const right = ValueKey('right loading silhouette');
      const alwaysOutside = ValueKey('offscreen retained silhouette');
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          theme: AppTheme.createDarkTheme(null).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: Colors.white,
              surfaceContainerHighest: _base,
            ),
          ),
          home: const Scaffold(body: Text('previous page')),
        ),
      );
      final route = MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: RepaintBoundary(
            key: capture,
            child: ValueListenableBuilder<bool>(
              valueListenable: loading,
              builder: (_, pending, _) => pending
                  ? Stack(
                      children: [
                        Positioned(
                          left: 28,
                          top: 45,
                          child: RepaintBoundary(
                            child: ShimmerPlaceholder.rectangular(
                              width: 40,
                              height: 24,
                            ),
                          ),
                        ),
                        const Positioned(
                          left: 300,
                          top: 45,
                          child: RepaintBoundary(
                            child: ShimmerPlaceholder.group(
                              key: right,
                              child: ColoredBox(
                                color: _base,
                                child: SizedBox(width: 40, height: 24),
                              ),
                            ),
                          ),
                        ),
                        const Positioned(
                          left: 500,
                          top: 45,
                          child: RepaintBoundary(
                            key: alwaysOutside,
                            child: ShimmerPlaceholder.group(
                              child: ColoredBox(
                                color: _base,
                                child: SizedBox(width: 40, height: 24),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : const SizedBox.expand(),
            ),
          ),
        ),
      );
      nav.currentState!.push<void>(route);
      await tester.pumpAndSettle();
      final swipe = await tester.startGesture(const Offset(1, 145));
      await swipe.moveBy(
        const Offset(30, 0),
        timeStamp: const Duration(milliseconds: 50),
      );
      await tester.pump(const Duration(milliseconds: 32));
      await swipe.moveBy(
        const Offset(78, 0),
        timeStamp: const Duration(milliseconds: 180),
      );
      await tester.pump(const Duration(milliseconds: 40));
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(.5, 1));

      // The async placeholder arrives during the gesture, not after the
      // page is still. The right-hand retained layer first paints offscreen.
      loading.value = true;
      await tester.pump();
      final rightCard = find.byKey(right);
      final heldRight = tester.element(rightCard);
      expect(tester.getRect(rightCard).left, greaterThanOrEqualTo(360));
      expect(ShimmerSweep.debugRouteWakeCount, 1);
      await swipe.up(timeStamp: const Duration(milliseconds: 650));
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(route.isCurrent, isTrue);
      expect(route.popGestureInProgress, isFalse);
      expect(route.animation!.status, AnimationStatus.completed);
      expect(tester.element(rightCard), same(heldRight));
      expect(tester.getCenter(rightCard).dx, 320);
      expect(ShimmerSweep.debugRouteWakeCount, 0);
      expect(tester.binding.transientCallbackCount, 1);

      final outside = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(alwaysOutside),
      );
      outside.debugResetMetrics();
      final samples = [for (var index = 0; index < 2; index++) <int>[]];
      for (var phase = 0; phase < 15; phase++) {
        await tester.pump(const Duration(milliseconds: 100));
        final values = await _sample(tester, capture, const [
          Offset(48, 57),
          Offset(320, 57),
        ]);
        for (var index = 0; index < samples.length; index++) {
          samples[index].add(values[index]);
        }
      }
      expect(samples, everyElement(contains(0x30)));
      expect(samples, everyElement(contains(greaterThan(0x3a))));
      expect(outside.debugSymmetricPaintCount, 0);
      expect(outside.debugAsymmetricPaintCount, 0);
      expect(ShimmerSweep.debugRouteWakeCount, 0);
      expect(tester.binding.transientCallbackCount, 1);

      nav.currentState!.pop();
      for (var frame = 0; frame < 45; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.text('previous page'), findsOneWidget);
      expect(ShimmerSweep.debugRouteWakeCount, 0);
      expect(tester.binding.transientCallbackCount, 0);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('hidden app and reduced motion stop the shared clock', (
    tester,
  ) async {
    _size(tester);
    Widget loading({bool reduceMotion = false}) => _screen(
      Center(child: ShimmerPlaceholder.rectangular(width: 80, height: 40)),
      reduceMotion: reduceMotion,
    );
    await tester.pumpWidget(loading());
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      expect(tester.binding.transientCallbackCount, 0);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(loading(reduceMotion: true));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    expect(find.byType(ShimmerPlaceholder), findsOneWidget);
    expect(find.byType(ShimmerSweep), findsNothing);

    await tester.pumpWidget(loading());
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(_screen(const Text('load error')));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
