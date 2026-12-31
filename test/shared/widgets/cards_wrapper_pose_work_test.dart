import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _frame = ValueKey('c52-card-pose-frame');
const _destination = ValueKey('c52-card-pose-destination');
const _back = ValueKey('c52-card-pose-back');
const _direct = ValueKey('c52-direct-card');
const _inner = ValueKey('c52-direct-inner');
const _outside = Offset(20, 40);
const _moves = 240;

Finder _card(int index) => find.byKey(ValueKey('c52-card-$index'));

Finder _inside(Finder root, Finder matching) =>
    find.descendant(of: root, matching: matching);

Finder _face(Finder root) => _inside(root, find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_CardFace',
));

Finder _hero(int index) => _inside(_card(index), find.byType(Hero));

List<double> _rect(Rect rect) => [
  rect.left, rect.top, rect.right, rect.bottom,
];

List<double> _point(Offset point) => [point.dx, point.dy];

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

// Temporary paired CI instruments only actual Matrix4 constructions and
// holder admissions/releases in the private production render implementation.
void _phase(String label) {
  debugPrintSynchronously('C52_CARD_POSE_PHASE $label');
}

void _desktop(WidgetTester t) {
  final platform = debugDefaultTargetPlatformOverride;
  final highlight = FocusManager.instance.highlightStrategy;
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  t.view.physicalSize = const Size(800, 480);
  t.view.devicePixelRatio = 1;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = platform;
    FocusManager.instance.highlightStrategy = highlight;
  });
}

Widget _app(Widget body) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: const Locale('ar'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.linux),
  builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
  home: Scaffold(body: body),
);

Future<void> _settle(WidgetTester t) async {
  await t.pumpAndSettle(const Duration(milliseconds: 16),
      EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
  expect(t.takeException(), isNull);
}

void _heroScale(WidgetTester t, int index, double expected) {
  final hero = _hero(index);
  final box = t.renderObject<RenderBox>(hero);
  expect(t.getRect(hero).width, closeTo(box.size.width * expected, .001));
  expect(t.getRect(hero).height, closeTo(box.size.height * expected, .001));
}

// Independent controls for nonstandard virtual callers. They intentionally
// mutate the supplied matrix after processing it, as a custom recorder or
// accumulator is free to do. The next normal call must remain unaffected.
class _MutatingHitResult extends BoxHitTestResult {
  List<double>? received;

  @override
  bool addWithPaintTransform({
    required Matrix4? transform,
    required Offset position,
    required BoxHitTest hitTest,
  }) {
    received = transform == null ? null : List<double>.of(transform.storage);
    final hit = super.addWithPaintTransform(
      transform: transform, position: position, hitTest: hitTest,
    );
    transform?.setIdentity();
    return hit;
  }
}

class _MutatingReceiver extends Matrix4 {
  _MutatingReceiver() : super.zero() {
    setIdentity();
  }

  List<double>? received;

  @override
  void multiply(Matrix4 arg) {
    received = List<double>.of(arg.storage);
    super.multiply(arg);
    arg.setIdentity();
  }
}

class _MutatingPaintContext extends PaintingContext {
  _MutatingPaintContext()
    : super(OffsetLayer(), const Rect.fromLTWH(0, 0, 800, 480));

  List<double>? received;

  @override
  TransformLayer? pushTransform(
    bool needsCompositing,
    Offset offset,
    Matrix4 transform,
    PaintingContextCallback painter, {
    TransformLayer? oldLayer,
  }) {
    received = List<double>.of(transform.storage);
    transform.setIdentity();
    // A recording context does not need to paint children or change the
    // live scene's previously assigned TransformLayer in this control.
    return oldLayer;
  }
}

Matrix4 _referencePose(Size size, double scale) {
  final center = size.center(Offset.zero);
  return Matrix4.translationValues(center.dx, center.dy, 0)
    ..scaleByDouble(scale, scale, 1, 1)
    ..translateByDouble(-center.dx, -center.dy, 0, 1);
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

  testWidgets('steady desktop pointer motion on real catalogue posters retains exact pose and CardFlight', (t) async {
    _desktop(t);
    final width = ValueNotifier<double>(120);
    addTearDown(width.dispose);
    final pushes = <int>[];
    final flightRoutes = <bool>[];
    final frames = <Object?>[];
    final focus = [FocusNode(), FocusNode()];
    addTearDown(() {
      for (final node in focus) {
        node.dispose();
      }
    });
    await t.pumpWidget(_app(Center(
      child: ValueListenableBuilder<double>(
        valueListenable: width,
        builder: (_, firstWidth, __) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < 2; index++) ...[
              if (index != 0) const SizedBox(width: 48),
              SizedBox(
                width: index == 0 ? firstWidth : 120,
                height: 220,
                child: Builder(builder: (context) => MultimediaCard(
                  key: ValueKey('c52-card-$index'),
                  imageUrl: null,
                  title: index == 0 ? 'رحلة جديدة' : 'مدينة النجوم',
                  subtitle: 'مسلسل',
                  heroTag: 'c52-poster-$index',
                  focusNode: focus[index],
                  showImageLoadingShimmer: false,
                  onTap: () {
                    final route = CardFlight.route<void>(
                      builder: (context) => Scaffold(
                        key: _destination,
                        backgroundColor: const Color(0xff104060),
                        body: Center(
                          child: TextButton(
                            key: _back,
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('رجوع'),
                          ),
                        ),
                      ),
                    );
                    pushes.add(index);
                    flightRoutes.add(CardFlight.isFlightRoute(route));
                    unawaited(Navigator.of(context).push(route));
                  },
                )),
              ),
            ],
          ],
        ),
      ),
    )));
    await _settle(t);
    final heroes = [for (var i = 0; i < 2; i++) t.state(_hero(i))];
    final posters = [
      for (var i = 0; i < 2; i++)
        t.state(_inside(_card(i), find.byType(FallbackPosterImage))),
    ];
    final renderFaces = [
      for (var i = 0; i < 2; i++) t.renderObject<RenderBox>(_face(_card(i))),
    ];
    void mountedCards() {
      for (var i = 0; i < 2; i++) {
        expect(t.state(_hero(i)), same(heroes[i]));
        expect(t.state(_inside(_card(i), find.byType(FallbackPosterImage))),
            same(posters[i]));
        expect(t.renderObject<RenderBox>(_face(_card(i))), same(renderFaces[i]));
      }
    }

    Future<void> capture(String name, {bool cards = true}) async {
      if (cards) mountedCards();
      frames.add([
        name,
        if (cards) [for (var i = 0; i < 2; i++) _rect(t.getRect(_hero(i)))],
        if (cards) [for (final node in focus) node.hasPrimaryFocus],
        CardFlight.isAnimating.value,
        await _pixels(t),
      ]);
    }

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: _outside);
    var connected = true;
    addTearDown(() async {
      if (connected) await mouse.removePointer();
    });
    await _settle(t);
    _heroScale(t, 0, 1);
    _heroScale(t, 1, 1);
    _phase('desktop-idle');
    await capture('idle');

    final center = t.getRect(_hero(0)).center;
    await mouse.moveTo(center);
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    await capture('first-80ms');
    await _settle(t);
    _heroScale(t, 0, 1.05);
    _heroScale(t, 1, 1);
    await capture('first-settled');
    _phase('desktop-steady-start');

    // Real pointer events through GestureBinding/MouseTracker; no direct
    // render calls or repeated test geometry reads inside the work window.
    // Each position differs from the previous one and stays within the card.
    for (var i = 0; i < _moves; i++) {
      await mouse.moveTo(center + Offset(
        (i % 20 - 10).toDouble(), (i ~/ 20 - 6).toDouble(),
      ));
      await t.pump(const Duration(milliseconds: 8));
    }
    _phase('desktop-steady-end');
    _heroScale(t, 0, 1.05);
    expect(pushes, isEmpty);
    await capture('first-after-240-moves');
    expect((frames[2] as List).last, (frames[3] as List).last);

    width.value = 148;
    await _settle(t);
    _heroScale(t, 0, 1.05);
    await capture('first-resized-while-hovered');
    _phase('desktop-resized');

    // Reverse A and begin B without reaching rest, then retarget out
    // before B settles. The original easing and hit policy stay intact.
    await mouse.moveTo(t.getRect(_hero(1)).center);
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    await capture('retarget-mid');
    await mouse.moveTo(_outside);
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    await capture('retarget-reverse-mid');
    await _settle(t);
    _heroScale(t, 0, 1);
    _heroScale(t, 1, 1);
    _phase('desktop-idle-after-retarget');
    await capture('retarget-rest');

    await mouse.moveTo(t.getRect(_hero(1)).center);
    await _settle(t);
    _heroScale(t, 1, 1.05);
    await capture('second-settled');
    await t.tapAt(t.getRect(_hero(1)).center);
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(pushes, [1]);
    expect(flightRoutes, [true]);
    await capture('flight-open-80ms', cards: false);
    await _settle(t);
    expect(find.byKey(_destination).hitTestable(), findsOneWidget);
    expect(find.byKey(_back).hitTestable(), findsOneWidget);
    expect(CardFlight.isAnimating.value, isFalse);
    await capture('flight-open-rest', cards: false);
    await t.tap(find.byKey(_back));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    await capture('flight-close-80ms', cards: false);
    await _settle(t);
    expect(find.byKey(_destination), findsNothing);
    expect(CardFlight.isAnimating.value, isFalse);
    await mouse.moveTo(_outside);
    await _settle(t);
    mountedCards();
    expect(_card(1).hitTestable(), findsOneWidget);
    await capture('returned');
    _phase('desktop-returned-idle');

    // Detach a card with a live scaled pose, rather than waiting for rest.
    await mouse.moveTo(t.getRect(_hero(0)).center);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    _phase('desktop-before-active-detach');
    await t.pumpWidget(const SizedBox.shrink());
    await mouse.removePointer();
    connected = false;
    await _settle(t);
    expect(renderFaces.every((box) => !box.attached), isTrue);
    expect(t.binding.transientCallbackCount, 0);
    _phase('desktop-disposed');
    debugPrintSynchronously('C52_CARD_POSE_WIRE desktop frames=${frames.length} '
        'sha=${_digest([frames, pushes, flightRoutes])}');
  });

  testWidgets('custom transforms cannot poison active pose; live local hits, layers and keyboard/touch match', (t) async {
    _desktop(t);
    final node = FocusNode();
    addTearDown(node.dispose);
    final downs = <Offset>[];
    final frames = <Object?>[];
    final opens = <String>[];
    await t.pumpWidget(_app(Center(
      child: CardsWrapper(
        key: _direct,
        retainChildOnScale: true,
        scaleFactor: 1.1,
        openWithCardFlight: false,
        focusNode: node,
        onTap: () => opens.add('tap'),
        onLongPress: () => opens.add('hold'),
        child: RepaintBoundary(
          child: Listener(
            key: _inner,
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) => downs.add(event.localPosition),
            child: const SizedBox(
              width: 100,
              height: 80,
              child: ColoredBox(color: Color(0xffa3632a)),
            ),
          ),
        ),
      ),
    )));
    await _settle(t);
    final child = find.byKey(_inner);
    final box = t.renderObject<RenderBox>(child);
    final face = t.renderObject<RenderProxyBox>(_face(find.byKey(_direct)));
    final rest = t.getRect(child);
    final originalLayers = t.layers.toSet();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: _outside);
    var connected = true;
    addTearDown(() async {
      if (connected) await mouse.removePointer();
    });
    await _settle(t);
    _phase('direct-idle');

    Future<void> capture(String label) async {
      expect(t.renderObject<RenderBox>(child), same(box));
      frames.add([label, _rect(t.getRect(child)),
          node.hasPrimaryFocus, await _pixels(t)]);
    }
    await mouse.moveTo(rest.center);
    await _settle(t);
    expect(t.getRect(child).width, closeTo(rest.width * 1.1, .001));
    final layer = t.layers.whereType<TransformLayer>().singleWhere(
      (candidate) => !originalLayers.contains(candidate),
    );
    await capture('hover-before-custom');
    _phase('direct-custom-start');

    final expected = _referencePose(face.size, 1.1);
    final values = List<double>.of(expected.storage);
    // Actual pinned Matrix4 and stock hit-test boundary leave their
    // forward operand unchanged, including the inverse preparation.
    final normal = Matrix4.identity()..multiply(expected);
    expect(normal.storage, values);
    expect(expected.storage, values);
    expect(BoxHitTestResult().addWithPaintTransform(
      transform: expected,
      position: face.size.center(Offset.zero),
      hitTest: (_, __) => true,
    ), isTrue);
    expect(expected.storage, values);

    final hit = _MutatingHitResult();
    expect(face.hitTest(hit, position: face.size.center(Offset.zero)), isTrue);
    expect(hit.received, values);
    final receiver = _MutatingReceiver();
    face.applyPaintTransform(face.child!, receiver);
    expect(receiver.received, values);
    expect(receiver.storage, values);
    final context = _MutatingPaintContext();
    // Exercise only the virtual pushTransform argument, without recording
    // a new scene or replacing the attached TransformLayer.
    face.paint(context, Offset.zero);
    expect(context.received, values);
    expect(layer.attached, isTrue);

    final result = Matrix4.identity();
    face.applyPaintTransform(face.child!, result);
    expect(result.storage, values);
    expect(face.hitTest(BoxHitTestResult(),
        position: face.size.center(Offset.zero)), isTrue);
    _phase('direct-custom-end');
    await t.pump();
    await capture('hover-after-custom');
    expect((frames[0] as List).last, (frames[1] as List).last);

    const local = Offset(24, 19);
    await t.tapAt(box.localToGlobal(local));
    expect(downs.single.dx, closeTo(local.dx, .001));
    expect(downs.single.dy, closeTo(local.dy, .001));
    expect(opens, ['tap']);
    await mouse.moveTo(_outside);
    await _settle(t);
    expect(layer.attached, isFalse);
    expect(t.getRect(child), rest);
    _phase('direct-idle-after-hover');
    await capture('idle-after-hover');

    node.requestFocus();
    await _settle(t);
    expect(node.hasPrimaryFocus, isTrue);
    final focusedSize = box.size;
    expect(t.getRect(child).width, closeTo(focusedSize.width, .001));
    await t.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    expect(opens, ['tap', 'tap']);
    await t.sendKeyDownEvent(LogicalKeyboardKey.select, platform: 'android');
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
    await t.sendKeyUpEvent(LogicalKeyboardKey.select, platform: 'android');
    expect(opens, ['tap', 'tap', 'hold']);
    await capture('keyboard-focus-and-repeat');
    node.unfocus();
    await _settle(t);

    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    node.requestFocus();
    await _settle(t);
    expect(node.hasPrimaryFocus, isTrue);
    expect(t.getRect(child).width, closeTo(box.size.width * 1.1, .001));
    await capture('touch-focus');
    await t.longPressAt(box.localToGlobal(const Offset(28, 23)));
    expect(opens, ['tap', 'tap', 'hold', 'hold']);
    expect(downs.last.dx, closeTo(28, .001));
    expect(downs.last.dy, closeTo(23, .001));
    node.unfocus();
    await _settle(t);
    expect(t.getRect(child), rest);
    await capture('touch-rest');
    _phase('direct-rest-before-dispose');
    await t.pumpWidget(const SizedBox.shrink());
    await mouse.removePointer();
    connected = false;
    await _settle(t);
    expect(face.attached, isFalse);
    expect(t.binding.transientCallbackCount, 0);
    _phase('direct-disposed');
    debugPrintSynchronously('C52_CARD_POSE_WIRE direct frames=${frames.length} '
        'sha=${_digest([frames, opens, downs.map(_point).toList()])}');
  });
}
