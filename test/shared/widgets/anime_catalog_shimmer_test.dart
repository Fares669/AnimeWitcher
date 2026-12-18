import 'dart:typed_data';

import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';

Future<void> _pumpCatalog(
  WidgetTester tester, {
  bool characterCaptionSpace = false,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  try {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AnimeCatalogShimmer(
            itemCount: 6,
            physics: const NeverScrollableScrollPhysics(),
            characterCaptionSpace: characterCaptionSpace,
          ),
        ),
      ),
    );
    await tester.pump();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Finder _posterInCard(int index) {
  final card = find.byType(AnimePosterShimmer).at(index);
  return find
      .descendant(of: card, matching: find.byType(ShimmerPlaceholder))
      .first;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shared mobile catalog metrics match the search reference', () {
    expect(MultimediaCardLayout.handsetPortraitGridColumns, 3);
    expect(MultimediaCardLayout.handsetPortraitGridHorizontalPadding, 12);
    expect(MultimediaCardLayout.handsetPortraitGridCrossAxisSpacing, 10);
    expect(MultimediaCardLayout.handsetPortraitGridMainAxisSpacing, 14);
    expect(
      MultimediaCardLayout.characterGridAspectRatio,
      greaterThan(MultimediaCardLayout.portraitGridAspectRatio),
    );
  });

  testWidgets('catalog skeleton uses the active theme surface color', (
    tester,
  ) async {
    const skeletonSurface = Color(0xFF345678);
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF7A4DFF),
      brightness: Brightness.dark,
    ).copyWith(surfaceContainerHighest: skeletonSurface);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: scheme),
        home: const Scaffold(
          body: SizedBox(width: 120, height: 240, child: AnimePosterShimmer()),
        ),
      ),
    );
    await tester.pump();

    final shimmer = tester.widget<ShimmerSweep>(
      find.byType(ShimmerSweep).first,
    );
    expect(shimmer.baseColor, skeletonSurface);
  });

  testWidgets('a long load keeps ticking in place, then stops at ready', (
    tester,
  ) async {
    const key = ValueKey('bounded-catalog-shimmer');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ShimmerPlaceholder.rectangular(
              key: key,
              width: 120,
              height: 180,
            ),
          ),
        ),
      ),
    );
    final box = find.byKey(key);
    expect(find.byType(ShimmerSweep), findsOneWidget);
    final geometry = tester.getRect(box);
    await tester.pump(const Duration(seconds: 4));
    expect(find.byType(ShimmerSweep), findsOneWidget);
    expect(tester.getRect(box), geometry);
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pump(const Duration(seconds: 4));
    expect(find.byType(ShimmerSweep), findsOneWidget);
    expect(tester.getRect(box), geometry);
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('reduced motion renders a static skeleton immediately', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: ShimmerPlaceholder.rectangular(width: 120, height: 180),
        ),
      ),
    );
    expect(find.byType(ShimmerPlaceholder), findsOneWidget);
    expect(find.byType(ShimmerSweep), findsNothing);
  });

  testWidgets(
    'shimmer parent rebuilds preserve accessibility and one frame clock',
    (tester) async {
      final changes = ValueNotifier<(double, bool)>((40, false));
      addTearDown(changes.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<(double, bool)>(
              valueListenable: changes,
              builder: (_, settings, _) => MediaQuery(
                data: MediaQueryData(disableAnimations: settings.$2),
                child: Wrap(
                  children: [
                    for (var i = 0; i < 18; i++)
                      ShimmerPlaceholder.rectangular(
                        key: ValueKey(i),
                        width: settings.$1,
                        height: 20,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ShimmerSweep), findsNWidgets(18));
      expect(tester.binding.transientCallbackCount, 1);
      for (final width in [52.0, 60.0, 68.0]) {
        changes.value = (width, false);
        await tester.pump();
        expect(tester.getSize(find.byKey(const ValueKey(0))).width, width);
        expect(find.byType(ShimmerSweep), findsNWidgets(18));
      }
      changes.value = (68, true);
      await tester.pump();
      expect(find.byType(ShimmerSweep), findsNothing);
      changes.value = (68, false);
      await tester.pump();
      expect(find.byType(ShimmerSweep), findsNWidgets(18));
      await tester.pump(const Duration(milliseconds: 2900));
      expect(find.byType(ShimmerSweep), findsNWidgets(18));
      await tester.pump(const Duration(milliseconds: 1100));
      expect(find.byType(ShimmerSweep), findsNWidgets(18));
      expect(tester.binding.transientCallbackCount, 1);
      expect(tester.getSize(find.byKey(const ValueKey(0))), const Size(68, 20));
    },
  );

  testWidgets(
    'unchanged shimmer surfaces are retained across parent refreshes',
    (tester) async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0050_BASELINE');
      const original = Color(0xff345a78);
      const newer = Color(0xff896723);
      final style = ValueNotifier<(int, double?, Color, bool)>((
        0,
        40,
        original,
        false,
      ));
      addTearDown(style.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<(int, double?, Color, bool)>(
              valueListenable: style,
              builder: (context, entry, _) => MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: Theme.of(context).colorScheme
                        .copyWith(surfaceContainerHighest: entry.$3),
                  ),
                  child: Wrap(
                    children: [
                      for (var i = 0; i < 18; i++)
                        entry.$4
                            ? ShimmerPlaceholder.circular(
                                key: ValueKey(i),
                                width: entry.$2,
                                height: 20,
                              )
                            : ShimmerPlaceholder.rectangular(
                                key: ValueKey(i),
                                width: entry.$2,
                                height: 20,
                                borderRadius: 4,
                              ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      List<Container> surfaces() => tester
          .widgetList<Container>(
            find.descendant(
              of: find.byType(ShimmerPlaceholder),
              matching: find.byType(Container),
            ),
          )
          .toList();
      final distinct = Set<Container>.identity();
      for (var i = 0; i < 4; i++) {
        if (i > 0) {
          style.value = (i, 40, original, false);
          await tester.pump();
        }
        final current = surfaces();
        expect(current, hasLength(18));
        distinct.addAll(current);
        expect((current.first.decoration as ShapeDecoration).color, original);
      }
      expect(distinct, hasLength(baseline ? 72 : 18));
      final prior = surfaces().first;
      style.value = (4, 64, newer, true);
      await tester.pump();
      final changed = surfaces().first;
      final shape = changed.decoration as ShapeDecoration;
      expect(changed, isNot(same(prior)));
      expect(shape.shape, isA<CircleBorder>());
      expect(shape.color, newer);
      expect(tester.getSize(find.byKey(const ValueKey(0))), const Size(64, 20));

      style.value = (5, 0, newer, true);
      await tester.pump();
      expect(surfaces().first.constraints!.hasTightWidth, isTrue);
      expect(tester.getSize(find.byKey(const ValueKey(0))).width, 0);
      style.value = (6, null, newer, true);
      await tester.pump();
      expect(surfaces().first.constraints!.hasTightWidth, isFalse);
    },
  );

  testWidgets('animated catalog shimmer keeps its motion on parent refresh', (
    tester,
  ) async {
    const stock = bool.fromEnvironment('STOCK_ACTIVE_CATALOG_SHIMMER');
    const blue = Color(0xff3754d1);
    const gold = Color(0xffad6a1e);
    const surface = Color(0xff425263);
    final input = ValueNotifier<(int, Color, bool)>((0, blue, false));
    addTearDown(input.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final frame = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<(int, Color, bool)>(
              valueListenable: input,
              builder: (context, data, _) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: data.$3),
                child: Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: Theme.of(context).colorScheme.copyWith(
                      primary: data.$2,
                      surfaceContainerHighest: surface,
                    ),
                  ),
                  child: AnimeCatalogShimmer(
                    itemCount: 6,
                    physics: const NeverScrollableScrollPhysics(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final render =
        frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    Future<String> viewportDigest() async => (await tester.runAsync(() async {
      final image = await render.toImage();
      try {
        return sha256
            .convert(Uint8List.sublistView((await image.toByteData())!))
            .toString();
      } finally {
        image.dispose();
      }
    }))!;
    Future<void> advance([int ms = 100]) =>
        tester.pump(Duration(milliseconds: ms));
    List<ShimmerSweep> wrappers() =>
        tester.widgetList<ShimmerSweep>(find.byType(ShimmerSweep)).toList();
    await advance();
    final initialGeometry = tester.getRect(_posterInCard(0));
    var prior = wrappers();
    expect(prior, hasLength(18));
    var replacements = 0;
    final pixels = <String>[await viewportDigest()];
    for (var sample = 1; sample <= 12; sample++) {
      input.value = (sample, blue, false);
      await advance();
      final current = wrappers();
      expect(current, hasLength(18));
      for (var i = 0; i < current.length; i++) {
        if (!identical(prior[i], current[i])) replacements++;
      }
      prior = current;
      if (sample % 4 == 0) pixels.add(await viewportDigest());
      expect(tester.getRect(_posterInCard(0)), initialGeometry);
    }
    expect(replacements, stock ? 216 : 0);
    expect(pixels.toSet(), hasLength(4), reason: 'highlight is still moving');
    input.value = (13, gold, false);
    await advance();
    final changed = wrappers();
    expect(changed, hasLength(18));
    expect(changed.first, isNot(same(prior.first)));
    expect(
      changed.first.highlightColor,
      Color.alphaBlend(gold.withValues(alpha: 0.16), surface),
    );
    pixels.add(await viewportDigest());
    input.value = (14, gold, true);
    await advance();
    expect(wrappers(), isEmpty);
    expect(tester.getRect(_posterInCard(0)), initialGeometry);
    pixels.add(await viewportDigest());
    input.value = (15, gold, false);
    await advance();
    expect(wrappers(), hasLength(18));
    await advance(2900);
    expect(wrappers(), hasLength(18));
    await advance(1100);
    expect(wrappers(), hasLength(18));
    expect(tester.binding.transientCallbackCount, 1);
    expect(tester.getRect(_posterInCard(0)), initialGeometry);
    expect(tester.takeException(), isNull);
    debugPrint('ARTWORK08_MOTION replacements=$replacements');
    debugPrint('ARTWORK08_PIXELS ${pixels.join(' ')}');
  });

  testWidgets('anime skeleton renders poster, name and metadata lines', (
    tester,
  ) async {
    await _pumpCatalog(tester);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final firstCard = find.byType(AnimePosterShimmer).first;
    expect(
      find.descendant(of: firstCard, matching: find.byType(ShimmerPlaceholder)),
      findsNWidgets(3),
    );
  });

  testWidgets('catalog skeleton poster matches the final bounded card size', (
    tester,
  ) async {
    await _pumpCatalog(tester);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final first = tester.getRect(_posterInCard(0));
    final fourth = tester.getRect(_posterInCard(3));
    const expectedWidth =
        (390 -
            MultimediaCardLayout.handsetPortraitGridHorizontalPadding * 2 -
            MultimediaCardLayout.handsetPortraitGridCrossAxisSpacing * 2) /
        MultimediaCardLayout.handsetPortraitGridColumns;
    final context = tester.element(find.byType(AnimeCatalogShimmer));
    final expectedCaption = MultimediaCardLayout.animeCaptionExtent(context);
    const expectedCellHeight =
        expectedWidth / MultimediaCardLayout.portraitGridAspectRatio;

    expect(first.width, closeTo(expectedWidth, 0.5));
    expect(first.height, closeTo(expectedCellHeight - expectedCaption, 0.75));

    final rowStride = fourth.top - first.top;
    final reservedCaptionSpace =
        rowStride -
        first.height -
        MultimediaCardLayout.handsetPortraitGridMainAxisSpacing;
    expect(reservedCaptionSpace, closeTo(expectedCaption, 0.75));
  });

  testWidgets('character loading renders name only and keeps smaller caption', (
    tester,
  ) async {
    await _pumpCatalog(tester);
    final animeFirst = tester.getRect(_posterInCard(0));
    final animeFourth = tester.getRect(_posterInCard(3));
    final animeReserved =
        animeFourth.top -
        animeFirst.top -
        animeFirst.height -
        MultimediaCardLayout.handsetPortraitGridMainAxisSpacing;

    await _pumpCatalog(tester, characterCaptionSpace: true);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final characterFirst = tester.getRect(_posterInCard(0));
    final characterFourth = tester.getRect(_posterInCard(3));
    final characterReserved =
        characterFourth.top -
        characterFirst.top -
        characterFirst.height -
        MultimediaCardLayout.handsetPortraitGridMainAxisSpacing;

    final firstCharacterCard = find.byType(AnimePosterShimmer).first;
    expect(
      find.descendant(
        of: firstCharacterCard,
        matching: find.byType(ShimmerPlaceholder),
      ),
      findsNWidgets(2),
    );

    final context = tester.element(find.byType(AnimeCatalogShimmer));
    expect(
      animeReserved,
      closeTo(MultimediaCardLayout.animeCaptionExtent(context), 0.75),
    );
    expect(
      characterReserved,
      closeTo(MultimediaCardLayout.characterCaptionExtent(context), 0.75),
    );
    expect(characterFirst.width, closeTo(animeFirst.width, 0.5));
    expect(characterReserved, lessThan(animeReserved));
  });

  testWidgets('poster caption skeleton stays left aligned inside RTL rails', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(
              child: SizedBox(
                width: 120,
                height: 240,
                child: const AnimePosterShimmer(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final card = find.byType(AnimePosterShimmer);
    final placeholders = find.descendant(
      of: card,
      matching: find.byType(ShimmerPlaceholder),
    );
    expect(placeholders, findsNWidgets(3));

    final cardRect = tester.getRect(card);
    final titleRect = tester.getRect(placeholders.at(1));
    final metadataRect = tester.getRect(placeholders.at(2));

    expect(titleRect.left, closeTo(cardRect.left + 2, 0.5));
    expect(metadataRect.left, closeTo(cardRect.left + 2, 0.5));
    expect(titleRect.right, lessThan(cardRect.right));
    expect(metadataRect.right, lessThan(cardRect.right));
  });
}
