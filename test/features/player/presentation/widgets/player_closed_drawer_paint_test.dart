import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _openButton = ValueKey('open-inert-drawer');
const _episodeButton = ValueKey('inert-episode');
const _episodeLabel = 'الحلقة التجريبية';

class _PaintProbe extends CustomPainter {
  _PaintProbe(this.revision, this.painted) : super(repaint: revision);

  final ValueNotifier<int> revision;
  final List<int> painted;

  @override
  void paint(Canvas canvas, Size size) {
    painted.add(revision.value);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = revision.value.isEven ? Colors.indigo : Colors.blueGrey,
    );
  }

  @override
  bool shouldRepaint(_PaintProbe oldDelegate) => oldDelegate != this;
}

class _DrawerFixture {
  final visible = ValueNotifier(false);
  final revision = ValueNotifier(0);
  final scroll = ScrollController();
  final rowFocus = FocusNode();
  final painted = <int>[];
  int selections = 0;

  void dispose() {
    visible.dispose();
    revision.dispose();
    scroll.dispose();
    rowFocus.dispose();
  }

  Finder get clip => find
      .descendant(
        of: find.byType(PlayerSidePanel),
        matching: find.byType(ClipRect),
      )
      .first;

  double width(WidgetTester tester) => tester.getSize(clip).width;

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byKey(_openButton));
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    // The real shell's leading scrim handles this touch and requests closure.
    await tester.tapAt(const Offset(32, 215));
    await tester.pump();
  }

  Widget get content => Stack(
    fit: StackFit.expand,
    children: [
      CustomPaint(painter: _PaintProbe(revision, painted)),
      ListView(
        controller: scroll,
        children: [
          for (var index = 0; index < 3; index++) const SizedBox(height: 64),
          TextButton(
            key: _episodeButton,
            focusNode: rowFocus,
            onPressed: () => selections++,
            child: const Text(_episodeLabel),
          ),
          for (var index = 0; index < 20; index++) const SizedBox(height: 64),
        ],
      ),
    ],
  );
}

Future<_DrawerFixture> _mount(
  WidgetTester tester, {
  bool reduceMotion = false,
}) async {
  tester.view.physicalSize = const Size(800, 450);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final fixture = _DrawerFixture();
  addTearDown(fixture.dispose);
  final content = fixture.content;
  // Real drawer shell only. The queue, interaction and paint signal are
  // local values, with no Player, service, history or provider data.
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(platform: TargetPlatform.iOS),
      home: Scaffold(
        body: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reduceMotion),
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF202039)),
                Positioned(
                  left: 12,
                  top: 16,
                  child: TextButton(
                    key: _openButton,
                    onPressed: () => fixture.visible.value = true,
                    child: const Text('إظهار الحلقات'),
                  ),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: fixture.visible,
                  builder: (context, visible, _) => PlayerSidePanel(
                    isVisible: visible,
                    onDismiss: () => fixture.visible.value = false,
                    child: content,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fixture;
}

int _backdrops(WidgetTester tester) =>
    tester.layers.whereType<BackdropFilterLayer>().length;

void main() {
  testWidgets('a never-opened drawer stays idle while the player expands', (
    tester,
  ) async {
    final height = ValueNotifier<double>(220);
    final visible = ValueNotifier(false);
    addTearDown(height.dispose);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          child: ValueListenableBuilder<double>(
            valueListenable: height,
            builder: (_, value, child) =>
                SizedBox(width: 390, height: value, child: child),
            child: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, open, _) => PlayerSidePanel(
                isVisible: open,
                onDismiss: () => visible.value = false,
                child: const Text('Queue'),
              ),
            ),
          ),
        ),
      ),
    );
    final panel = find
        .descendant(
          of: find.byType(PlayerSidePanel),
          matching: find.byType(ClipRect),
        )
        .first;
    final shell = tester.widget(panel);
    for (final h in [250.0, 370.0, 510.0]) {
      height.value = h;
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget(panel), same(shell));
      expect(find.text('Queue'), findsNothing);
    }

    // The first entrance must still animate from zero, not pop into place.
    visible.value = true;
    await tester.pump();
    expect(tester.getSize(panel).width, 0);
    await tester.pump(const Duration(milliseconds: 90));
    final partial = tester.getSize(panel).width;
    await tester.pumpAndSettle();
    expect(partial, inExclusiveRange(0, tester.getSize(panel).width));
    expect(find.text('Queue'), findsOneWidget);
  });

  testWidgets('P581 a fully closed drawer paints no hidden content or blur', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    expect(fixture.painted, isEmpty);
    expect(_backdrops(tester), 0);
    await fixture.open(tester);
    await tester.pumpAndSettle();
    final openWidth = fixture.width(tester);
    expect(openWidth, greaterThan(0));
    expect(_backdrops(tester), 1);
    fixture.revision.value++;
    await tester.pump();
    expect(fixture.painted.last, fixture.revision.value);

    await fixture.close(tester);
    await tester.pump(const Duration(milliseconds: 110));
    expect(fixture.width(tester), greaterThan(0));
    expect(fixture.width(tester), lessThan(openWidth));
    expect(_backdrops(tester), 1); // The visible slide must still paint.
    await tester.pumpAndSettle();
    expect(fixture.width(tester), 0);

    final start = fixture.painted.length;
    final layersAtRest = _backdrops(tester);
    var largestLayerCount = layersAtRest;
    for (var frame = 0; frame < 6; frame++) {
      fixture.revision.value++;
      await tester.pump();
      final layers = _backdrops(tester);
      if (layers > largestLayerCount) largestLayerCount = layers;
    }
    final hiddenPaints = fixture.painted.length - start;
    debugPrint(
      'DRAWER581 hiddenPaints=$hiddenPaints '
      'layersAtRest=$layersAtRest peakClosedLayers=$largestLayerCount',
    );
    expect(hiddenPaints, 0);
    expect(largestLayerCount, 0);

    await fixture.open(tester);
    await tester.pumpAndSettle();
    expect(fixture.width(tester), openWidth);
    expect(_backdrops(tester), 1);
    expect(fixture.painted.last, fixture.revision.value);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P582 reopening keeps queue scroll, focus and accessibility', (
    tester,
  ) async {
    final fixture = await _mount(tester, reduceMotion: true);
    await fixture.open(tester);
    expect(fixture.width(tester), greaterThan(0));
    fixture.scroll.jumpTo(112);
    await tester.pump();
    final row = find.byKey(_episodeButton, skipOffstage: false);
    final element = tester.element(row);
    final spoken = find.semantics.byLabel(_episodeLabel);
    expect(spoken, findsOne);
    fixture.rowFocus.requestFocus();
    await tester.pump();
    expect(fixture.rowFocus.hasPrimaryFocus, isTrue);

    await fixture.close(tester);
    expect(fixture.width(tester), 0);
    expect(tester.element(row), same(element));
    expect(fixture.scroll.offset, 112);
    expect(fixture.rowFocus.hasFocus, isFalse);
    expect(spoken, findsNothing);

    await fixture.open(tester);
    expect(tester.element(row), same(element));
    expect(fixture.scroll.offset, 112);
    expect(spoken, findsOne);
    fixture.rowFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(fixture.selections, 1);
    debugPrint(
      'DRAWER582 retainedOffset=${fixture.scroll.offset} choices=${fixture.selections}',
    );
    expect(tester.takeException(), isNull);
  });
}
