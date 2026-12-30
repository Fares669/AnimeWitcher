import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_character_rails.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_poster_grid.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/test_fonts.dart';
import '../../../../support/debug_shots.dart';
import '../../../../support/settle_loading_layout.dart';

MultimediaItem _item(String title, String id, {String? relation}) {
  return MultimediaItem(
    title: title,
    url: 'https://example.test/$id',
    posterUrl: '',
    year: 2024,
    catalogType: 'مسلسل',
    relationLabel: relation,
  );
}

Actor _actor({
  required String id,
  required String name,
  required String role,
  int likes = 12,
}) {
  return Actor(id: id, name: name, role: role, likes: likes);
}

Future<void> _loadWalkthroughFonts() => TestFonts.loadWalkthroughFonts();

Future<void> _settleCharacterRails(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

ScrollableState _railScrollable(WidgetTester tester, String role) {
  return tester.state<ScrollableState>(
    find.descendant(
      of: find.byKey(ValueKey('details-character-rail-$role')),
      matching: find.byType(Scrollable),
    ),
  );
}

Future<void> _writeShot(WidgetTester tester, String filename, Key key) async {
  final artifacts = debugShotDirectory();
  if (artifacts == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${artifacts.path}/$filename')
        .writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

/// Horizontal span of the gold tab underline, in global logical pixels.
Future<(double, double)> _goldUnderlineXSpan(
  WidgetTester tester,
  Key key,
) async {
  late List<int> pixels;
  late int width;
  late int height;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    width = image.width;
    height = image.height;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    pixels = data!.buffer.asUint8List();
  });

  final shot = tester.getRect(find.byKey(key));
  final tabBar = tester.getRect(find.byType(TabBar));
  final bottom = (tabBar.bottom - shot.top).round().clamp(1, height);
  final top = (bottom - 8).clamp(0, bottom - 1);
  int? minX;
  int? maxX;
  for (var y = top; y < bottom; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final r = pixels[i];
      final g = pixels[i + 1];
      final b = pixels[i + 2];
      if (r > 170 && g > 130 && b < 90) {
        minX = minX == null ? x : (x < minX ? x : minX);
        maxX = maxX == null ? x : (x > maxX ? x : maxX);
      }
    }
  }
  expect(minX, isNotNull, reason: 'expected a gold tab underline');
  return (shot.left + minX!, shot.left + maxX!);
}

List<Actor> _mainActors(int count) {
  return <Actor>[
    for (var index = 0; index < count; index++)
      _actor(
        id: 'm$index',
        name: 'Main $index',
        role: 'شخصية رئيسية',
        likes: 100 - index,
      ),
  ];
}

Widget _app(Widget child) {
  return ProviderScope(
    child: MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: 'NotoSansArabic',
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFEEC60A),
          surface: Color(0xFF000000),
          onSurface: Color(0xFFE5E7EB),
        ),
      ),
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Directionality(textDirection: TextDirection.rtl, child: child),
      ),
    ),
  );
}

final class _CountedActor extends Actor {
  _CountedActor(int index, String value, this.count)
    : super(id: 'count-$index', name: 'Actor $index', role: value);

  final VoidCallback count;

  @override
  String? get role {
    count();
    return super.role;
  }
}

class _SectionProbe extends SingleChildRenderObjectWidget {
  const _SectionProbe({required super.child});

  @override
  _RenderSectionProbe createRenderObject(BuildContext context) =>
      _RenderSectionProbe();
}

class _RenderSectionProbe extends RenderProxyBox {
  int layouts = 0;
  int paints = 0;

  @override
  void performLayout() {
    layouts++;
    super.performLayout();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    paints++;
    super.paint(context, offset);
  }
}

void main() {
  testWidgets('large Arabic landscape text keeps related retry reachable', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(568, 375);
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => TestFonts.loadFamily('Readex Pro', const [
        'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
        'assets/fonts/readex_pro/ReadexPro-Medium.ttf',
      ]),
    );
    var retries = 0;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            final theme = Theme.of(context);
            return Theme(
              data: theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'Readex Pro'),
              ),
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(3),
                ),
                child: SingleChildScrollView(
                  child: DetailsExtraTabs(
                    similar: const AsyncData([]),
                    related: AsyncError(
                      StateError('unavailable'),
                      StackTrace.empty,
                    ),
                    relatedHasMore: false,
                    cast: const AsyncData([]),
                    onTabBecameVisible: (_) {},
                    onAnimeTap: (_) {},
                    onCharacterTap: (_) {},
                    onRetryRelated: () => retries++,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tab = find.text(animeWitcherRelatedTabLabel);
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final retry = find.text('إعادة المحاولة');
    final bounds = tester.getRect(
      find.byKey(const ValueKey('details-extra-tab-view')),
    );
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    expect(tester.getRect(retry).bottom, lessThanOrEqualTo(bounds.bottom + 1));
    expect(retry.hitTestable(), findsOneWidget);
    await tester.tap(retry);
    expect(retries, 1);
  });

  testWidgets(
    'enlarged RTL tabs keep full labels reachable on a narrow phone',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(
        () => TestFonts.loadFamily('Readex Pro', const [
          'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
          'assets/fonts/readex_pro/ReadexPro-Medium.ttf',
        ]),
      );
      final visited = <int>[];
      const shot = ValueKey('details-extra-large-tabs-shot');
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) {
              final theme = Theme.of(context);
              return Theme(
                data: theme.copyWith(
                  textTheme: theme.textTheme.apply(fontFamily: 'Readex Pro'),
                ),
                child: MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(3)),
                  child: RepaintBoundary(
                    key: shot,
                    child: DetailsExtraTabs(
                      similar: const AsyncData([]),
                      related: const AsyncData([]),
                      relatedHasMore: false,
                      cast: const AsyncData([]),
                      onTabBecameVisible: visited.add,
                      onAnimeTap: (_) {},
                      onCharacterTap: (_) {},
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _writeShot(tester, 'details-extra-tabs-large-rtl.png', shot);
      final tabBar = find.byType(TabBar);
      final strip = tester.getRect(tabBar);
      for (final (label, index) in const [
        (animeWitcherSimilarTabLabel, detailsExtraSimilarTabIndex),
        (animeWitcherRelatedTabLabel, detailsExtraRelatedTabIndex),
        (animeWitcherCharactersTabLabel, detailsExtraCharactersTabIndex),
      ]) {
        final title = find.text(label);
        expect(
          tester.renderObject<RenderParagraph>(title).didExceedMaxLines,
          isFalse,
          reason: 'Tab label "$label" must not be ellipsized',
        );
        await tester.ensureVisible(title);
        await tester.pumpAndSettle();
        final bounds = tester.getRect(title);
        expect(bounds.left, greaterThanOrEqualTo(strip.left - 1));
        expect(bounds.right, lessThanOrEqualTo(strip.right + 1));
        expect(title.hitTestable(), findsOneWidget);
        await tester.tap(title);
        await tester.pumpAndSettle();
        expect(tester.widget<TabBar>(tabBar).controller!.index, index);
      }
      expect(tester.widget<TabBar>(tabBar).isScrollable, isTrue);
      expect(strip.height, greaterThan(56));
      expect(visited, [
        detailsExtraSimilarTabIndex,
        detailsExtraRelatedTabIndex,
        detailsExtraCharactersTabIndex,
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sliding extra tabs leaves the surrounding details section idle',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: _SectionProbe(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Details'),
                  DetailsExtraTabs(
                    similar: const AsyncData([]),
                    related: const AsyncData([]),
                    cast: const AsyncData([]),
                    relatedHasMore: false,
                    onTabBecameVisible: (_) {},
                    onAnimeTap: (_) {},
                    onCharacterTap: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<TabBar>(find.byType(TabBar)).isScrollable, isFalse);
      final controller = tester.widget<TabBar>(find.byType(TabBar)).controller!;
      final section = tester.renderObject<_RenderSectionProbe>(
        find.byType(_SectionProbe),
      );
      await tester.tap(find.byType(Tab).at(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final start = controller.animation!.value;
      final work = (section.layouts, section.paints);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.animation!.value, inExclusiveRange(start, 1));
      expect((section.layouts, section.paints), work);
      await tester.pumpAndSettle();
      expect(controller.index, detailsExtraRelatedTabIndex);
    },
  );

  testWidgets('settled equal-height extra tabs do not rebuild the section', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final visited = <int>[];
    final similar = [_item('Similar One', 'trace-s1'), _item('Similar Two', 'trace-s2')];
    final related = [_item('Related One', 'trace-r1'), _item('Related Two', 'trace-r2')];
    await tester.pumpWidget(
      _app(
        ListView(children: [
          DetailsExtraTabs(
            similar: AsyncData(similar),
            related: AsyncData(related),
            relatedHasMore: false,
            cast: AsyncData([
              ..._mainActors(2),
              _actor(id: 'trace-cast', name: 'Support One', role: 'شخصية ثانوية'),
            ]),
            onTabBecameVisible: visited.add,
            onAnimeTap: (_) {},
            onCharacterTap: (_) {},
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    final body = find.byKey(const ValueKey('details-extra-tab-view'));
    final similarFirst = find.byKey(const ValueKey('similar-0'));
    final similarSecond = find.byKey(const ValueKey('similar-1'));
    final relatedFirst = find.byKey(const ValueKey('related-0'));
    final relatedSecond = find.byKey(const ValueKey('related-1'));
    final section = tester.element(find.byType(DetailsExtraTabs));
    final controller = tester.widget<TabBar>(find.byType(TabBar)).controller!;
    final bodyBounds = tester.getRect(body);
    final similarBounds = tester.getRect(similarFirst);
    expect(Directionality.of(section), TextDirection.rtl);
    expect(visited, [detailsExtraSimilarTabIndex]);
    expect(similarBounds.left, greaterThan(tester.getRect(similarSecond).left));
    Future<void> tapTab(int index) async {
      final label = switch (index) {
        detailsExtraSimilarTabIndex => animeWitcherSimilarTabLabel,
        detailsExtraRelatedTabIndex => animeWitcherRelatedTabLabel,
        _ => animeWitcherCharactersTabLabel,
      };
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(controller.index, index);
      expect(controller.offset, 0);
    }
    await tapTab(detailsExtraRelatedTabIndex);
    final relatedBounds = tester.getRect(relatedFirst);
    expect(relatedBounds.left, greaterThan(tester.getRect(relatedSecond).left));
    expect(tester.getRect(body), bodyBounds);
    await tapTab(detailsExtraSimilarTabIndex);
    var builds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (identical(element, section)) builds++;
    };
    const switches = 8;
    const baseline = bool.fromEnvironment('DETAILS_EQUAL_TABS_BASELINE');
    try {
      for (var i = 0; i < switches; i++) {
        final toRelated = i.isEven;
        await tapTab(toRelated ? detailsExtraRelatedTabIndex : detailsExtraSimilarTabIndex);
        final active = toRelated ? relatedFirst : similarFirst;
        final inactive = toRelated ? similarFirst : relatedFirst;
        expect(active.hitTestable(), findsOneWidget);
        expect(inactive.hitTestable(), findsNothing);
        expect(tester.getRect(active), toRelated ? relatedBounds : similarBounds);
        expect(tester.getRect(body), bodyBounds);
        expect(tester.element(find.byType(DetailsExtraTabs)), same(section));
      }
      debugPrint('DETAILS_EQUAL_TABS settled_switches=$switches section_builds=$builds');
      expect(builds, baseline ? switches : 0);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(visited, [detailsExtraSimilarTabIndex, detailsExtraRelatedTabIndex]);
    final distance = bodyBounds.width * 0.75;
    await tester.timedDrag(body, Offset(distance, 0), const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(controller.index, detailsExtraRelatedTabIndex);
    expect(relatedFirst.hitTestable(), findsOneWidget);
    expect(tester.getRect(body), bodyBounds);
    await tester.timedDrag(body, Offset(-distance, 0), const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(controller.index, detailsExtraSimilarTabIndex);
    expect(similarFirst.hitTestable(), findsOneWidget);
    expect(tester.getRect(body), bodyBounds);
    await tapTab(detailsExtraRelatedTabIndex);
    await tester.tap(find.text(animeWitcherCharactersTabLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _settleCharacterRails(tester);
    expect(controller.index, detailsExtraCharactersTabIndex);
    expect(controller.offset, 0);
    final main = find.byKey(const ValueKey('details-character-rail-Main'));
    final supporting = find.byKey(const ValueKey('details-character-rail-Supporting'));
    expect(main, findsOneWidget);
    expect(supporting, findsOneWidget);
    final characterBounds = tester.getRect(body);
    expect(characterBounds.height, greaterThan(bodyBounds.height));
    expect(tester.getRect(main).bottom, lessThan(tester.getRect(supporting).top));
    expect(tester.getRect(supporting).bottom, lessThanOrEqualTo(characterBounds.bottom + 1));
    await tapTab(detailsExtraRelatedTabIndex);
    expect(tester.getRect(body), bodyBounds);
    expect(relatedFirst.hitTestable(), findsOneWidget);
    expect(visited, [detailsExtraSimilarTabIndex, detailsExtraRelatedTabIndex, detailsExtraCharactersTabIndex]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('character tab remeasures height for changed text layout', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);
    final update = ValueNotifier(-1);
    addTearDown(update.dispose);
    final main = _mainActors(11);
    final both = [
      ...main,
      _actor(id: 's0', name: 'Supporting actor', role: 'شخصية مساعدة'),
    ];
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<int>(
          valueListenable: update,
          builder: (context, revision, _) {
            final theme = Theme.of(context);
            return Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: revision >= 21 ? 305 : 390,
                child: Theme(
                  data: theme.copyWith(
                    textTheme: theme.textTheme.copyWith(
                      titleLarge: theme.textTheme.titleLarge?.copyWith(
                        fontSize: revision >= 22 ? 32 : 20,
                      ),
                    ),
                  ),
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(revision >= 23 ? 1.2 : 1),
                    ),
                    child: Localizations.override(
                      context: context,
                      locale: revision >= 24
                          ? const Locale('ar', 'JO')
                          : const Locale('ar'),
                      child: Directionality(
                        textDirection: revision >= 25
                            ? TextDirection.ltr
                            : TextDirection.rtl,
                        child: DetailsExtraTabs(
                          similar: const AsyncData(<MultimediaItem>[]),
                          related: const AsyncData(<MultimediaItem>[]),
                          relatedHasMore: revision.isOdd,
                          cast: revision < 0
                              ? const AsyncData(<Actor>[])
                              : AsyncData(revision == 26 ? main : both),
                          onTabBecameVisible: (_) {},
                          onAnimeTap: (_) {},
                          onCharacterTap: (_) {},
                          onShowMoreCharacters: (_) {},
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(animeWitcherCharactersTabLabel));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Cast arrives after the characters tab becomes visible.
    update.value = 0;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final body = find.byKey(const ValueKey('details-extra-tab-view'));
    final mainRail = find.byKey(const ValueKey('details-character-rail-Main'));
    final supportingRail = find.byKey(
      const ValueKey('details-character-rail-Supporting'),
    );
    final firstActor = find.byKey(const ValueKey('details-character-Main-0'));
    final originalSize = tester.getSize(body);
    expect(mainRail, findsOneWidget);
    expect(supportingRail, findsOneWidget);
    expect(
      tester.getRect(firstActor).right,
      closeTo(tester.getRect(mainRail).right, 2),
    );

    const benchmark = bool.fromEnvironment('AW_DETAILS_RESUME_BENCH');
    if (benchmark) debugPrintSynchronously('DETAILS_RESUME_01_STEADY_START');
    for (var revision = 1; revision <= 20; revision++) {
      update.value = revision;
      await tester.pump();
      expect(tester.getSize(body), originalSize);
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(firstActor).right,
        closeTo(tester.getRect(mainRail).right, 2),
      );
    }
    if (benchmark) debugPrintSynchronously('DETAILS_RESUME_01_STEADY_END');

    if (benchmark) debugPrintSynchronously('DETAILS_RESUME_01_FONTS_START');
    await tester.binding.handleSystemMessage({'type': 'fontsChange'});
    await tester.pumpAndSettle();
    if (benchmark) debugPrintSynchronously('DETAILS_RESUME_01_FONTS_END');
    expect(tester.getSize(body), originalSize);

    var previousHeight = originalSize.height;
    for (var revision = 21; revision <= 26; revision++) {
      if (benchmark) debugPrintSynchronously('DETAILS_RESUME_01_REV=$revision');
      update.value = revision;
      await tester.pumpAndSettle();
      final size = tester.getSize(body);
      expect(size.width, lessThan(originalSize.width));
      if (revision == 22 || revision == 23) {
        expect(size.height, greaterThan(previousHeight));
      }
      if (revision == 26) {
        expect(size.height, lessThan(previousHeight));
        expect(supportingRail, findsNothing);
      } else {
        expect(supportingRail, findsOneWidget);
        expect(
          tester.getRect(supportingRail).bottom,
          lessThanOrEqualTo(tester.getRect(body).bottom),
        );
      }
      expect(mainRail, findsOneWidget);
      expect(tester.takeException(), isNull);
      if (benchmark) debugPrintSynchronously('DETAILS_RESUME_01_SIZE=$size');
      previousHeight = size.height;
    }
  });

  testWidgets('character role previews reuse the same published cast', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var roleReads = 0;
    const castSize = 240;
    final cast = [
      for (var index = 0; index < castSize; index++)
        _CountedActor(
          index,
          index.isEven ? 'شخصية رئيسية' : 'شخصية مساعدة',
          () => roleReads++,
        ),
    ];
    final revised = [
      _actor(id: 'changed-first', name: 'Updated actor', role: 'شخصية رئيسية'),
      ...cast.skip(1),
    ];
    final revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    final taps = <(int, Actor)>[];
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<int>(
          valueListenable: revision,
          builder: (_, value, _) => ListView(
            children: [
              DetailsCharacterRails(
                cast: value == 9 ? revised : cast,
                onCharacterTap: (actor) => taps.add((value, actor)),
              ),
            ],
          ),
        ),
      ),
    );
    await _settleCharacterRails(tester);
    final cold = roleReads;
    roleReads = 0;
    for (var update = 1; update <= 8; update++) {
      revision.value = update;
      await tester.pump();
      expect(find.text('Actor 0'), findsWidgets);
      expect(find.text('Actor 1'), findsWidgets);
    }
    print('DETAILS0225 cast role reads cold=$cold, eight revisions=$roleReads');
    const stock = bool.fromEnvironment('AW_CYCLE0225_STOCK');
    expect(cold, castSize);
    expect(roleReads, stock ? castSize * 8 : 0);
    final firstRoleCard = find.byKey(
      const ValueKey('details-character-Main-0'),
    );
    await tester.tap(firstRoleCard);
    expect(taps.single.$1, 8);
    expect(taps.single.$2, same(cast.first));
    revision.value = 9;
    await tester.pumpAndSettle();
    expect(find.text('Updated actor'), findsWidgets);
    expect(find.text('Actor 0'), findsNothing);
    await tester.tap(firstRoleCard);
    expect(taps.last.$1, 9);
    expect(taps.last.$2, same(revised.first));
    expect(tester.takeException(), isNull);
  });

  testWidgets('mounted character cards stay stable across parent updates', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cast = _mainActors(14);
    final replacement = [
      _actor(id: 'replacement', name: 'Remounted actor', role: 'شخصية رئيسية'),
      ...cast.skip(1),
    ];
    final update = ValueNotifier<int>(0);
    addTearDown(update.dispose);
    final taps = <(int, Actor)>[];
    await tester.pumpWidget(_app(ValueListenableBuilder<int>(
      valueListenable: update,
      builder: (_, value, _) => ListView(children: [
        DetailsCharacterRails(
          cast: value == 9 ? replacement : cast,
          onCharacterTap: (actor) => taps.add((value, actor)),
        ),
      ]),
    )));
    await _settleCharacterRails(tester);
    final first = find.byKey(const ValueKey('details-character-Main-0'));
    expect(first, findsOneWidget);
    final firstWidget = tester.widget(first);
    var builds = 0;
    final originalDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0245_CHARACTER_CARD') builds++;
    };
    try {
      for (var index = 1; index <= 8; index++) {
        update.value = index;
        await tester.pump();
      }
    } finally {
      debugPrint = originalDebugPrint;
    }
    const stock = bool.fromEnvironment('AW_CYCLE0245_STOCK');
    if (const bool.fromEnvironment('AW_CYCLE0245_INSTRUMENTED')) {
      debugPrint('DETAILS0245 warm mounted card builds=$builds');
      expect(builds, stock ? greaterThanOrEqualTo(8) : 0);
    }
    expect(tester.widget(first), stock ? isNot(same(firstWidget)) : same(firstWidget));
    await tester.tap(first);
    expect(taps.single.$1, 8);
    expect(taps.single.$2, same(cast.first));

    update.value = 9;
    await tester.pumpAndSettle();
    expect(tester.widget(first), isNot(same(firstWidget)));
    expect(find.text('Remounted actor'), findsWidgets);
    await tester.tap(first);
    expect(taps.last.$1, 9);
    expect(taps.last.$2, same(replacement.first));
    expect(tester.takeException(), isNull);
  });

  testWidgets('character tab reuses role presence for the published cast', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var roleReads = 0;
    const castSize = 240;
    final cast = <Actor>[
      for (var index = 0; index < castSize; index++)
        _CountedActor(index, 'شخصية مساعدة', () => roleReads++),
    ];
    final revised = <Actor>[
      _actor(id: 'main', name: 'New main actor', role: 'شخصية رئيسية'),
      ...cast.skip(1),
    ];
    final update = ValueNotifier<int>(0);
    addTearDown(update.dispose);
    await tester.pumpWidget(_app(ValueListenableBuilder<int>(
      valueListenable: update,
      builder: (_, value, _) => ListView(children: [
        DetailsExtraTabs(
          similar: const AsyncData(<MultimediaItem>[]),
          related: const AsyncData(<MultimediaItem>[]),
          relatedHasMore: false,
          cast: AsyncData(value == 9 ? revised : cast),
          onTabBecameVisible: (_) {},
          onAnimeTap: (_) {},
          onCharacterTap: (_) {},
        ),
      ]),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text(animeWitcherCharactersTabLabel));
    await tester.pumpAndSettle();
    final body = find.byKey(const ValueKey('details-extra-tab-view'));
    final main = find.byKey(const ValueKey('details-character-rail-Main'));
    final supporting =
        find.byKey(const ValueKey('details-character-rail-Supporting'));
    final originalHeight = tester.getSize(body).height;
    expect(main, findsNothing);
    expect(supporting, findsOneWidget);
    roleReads = 0;
    for (var index = 1; index <= 8; index++) {
      update.value = index;
      await tester.pump();
      expect(tester.getSize(body).height, originalHeight);
    }
    const stock = bool.fromEnvironment('AW_CYCLE0246_STOCK');
    debugPrint('DETAILS0246 steady layout role reads=$roleReads');
    expect(roleReads, stock ? 8 * (castSize + 1) : 0);

    update.value = 9;
    await tester.pumpAndSettle();
    expect(main, findsOneWidget);
    expect(supporting, findsOneWidget);
    expect(tester.getSize(body).height, greaterThan(originalHeight));
    expect(find.text('New main actor'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('character rails avoid redundant role reads on initial layout', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var roleReads = 0;
    const castSize = 120;
    final cast = [
      for (var index = 0; index < castSize; index++)
        _CountedActor(
          index,
          index.isEven ? 'شخصية رئيسية' : 'شخصية مساعدة',
          () => roleReads++,
        ),
    ];
    final castState = ValueNotifier<AsyncValue<List<Actor>>>(
      const AsyncLoading<List<Actor>>(),
    );
    addTearDown(castState.dispose);
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<AsyncValue<List<Actor>>>(
          valueListenable: castState,
          builder: (_, cast, _) => DetailsExtraTabs(
            similar: const AsyncData(<MultimediaItem>[]),
            related: const AsyncData(<MultimediaItem>[]),
            relatedHasMore: false,
            cast: cast,
            onTabBecameVisible: (_) {},
            onAnimeTap: (_) {},
            onCharacterTap: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(roleReads, 0);
    await tester.tap(find.text(animeWitcherCharactersTabLabel));
    // The app loads cast only after opening this tab.
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    castState.value = AsyncData(cast);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('details-character-rail-Main')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-rail-Supporting')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    debugPrint('METRIC cast_role_reads=$roleReads cast=$castSize');
    const stock = bool.fromEnvironment('AW_CAST_ROLE_BASELINE');
    if (stock) {
      expect(roleReads, greaterThanOrEqualTo(castSize * 4));
    } else {
      expect(roleReads, lessThan(castSize * 4));
    }
  });

  test(
    'cast strip shows المزيد only when more than 10 characters are fetched',
    () {
      expect(animeWitcherCastStripShowsMore(10), isFalse);
      expect(animeWitcherCastStripShowsMore(11), isTrue);
      expect(animeWitcherCastStripVisibleCount(10), 10);
      expect(animeWitcherCastStripVisibleCount(11), 10);
      expect(animeWitcherCastStripVisibleCount(3), 3);
    },
  );

  testWidgets('extra-tab labels ellipsize instead of overflowing the slot', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        DetailsExtraTabs(
          similar: const AsyncData(<MultimediaItem>[]),
          related: const AsyncData(<MultimediaItem>[]),
          relatedHasMore: false,
          cast: const AsyncData(<Actor>[]),
          onTabBecameVisible: (_) {},
          onAnimeTap: (_) {},
          onCharacterTap: (_) {},
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final slotWidth = tester
        .getRect(
          find.byWidget(
            tester
                .widgetList<InkWell>(
                  find.descendant(
                    of: find.byType(TabBar),
                    matching: find.byType(InkWell),
                  ),
                )
                .first,
          ),
        )
        .width;
    for (final tab in tester.widgetList<Tab>(find.byType(Tab))) {
      expect(
        tester.getRect(find.byWidget(tab)).width,
        lessThanOrEqualTo(slotWidth + 0.5),
      );
    }
  });

  testWidgets('details extra tabs use APK names and a 3-column similar grid', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    final visited = <int>[];
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('details-extra-tabs-order-shot'),
          child: ColoredBox(
            color: Colors.black,
            child: ListView(
              children: [
                DetailsExtraTabs(
                  similar: AsyncData(<MultimediaItem>[
                    _item('SimilarOne', 's1'),
                    _item('SimilarTwo', 's2'),
                    _item('SimilarThree', 's3'),
                    _item('SimilarFour', 's4'),
                  ]),
                  related: const AsyncLoading(),
                  relatedHasMore: false,
                  cast: const AsyncLoading(),
                  onTabBecameVisible: visited.add,
                  onAnimeTap: (_) {},
                  onCharacterTap: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text(animeWitcherSimilarTabLabel), findsOneWidget);
    expect(find.text(animeWitcherRelatedTabLabel), findsOneWidget);
    expect(find.text(animeWitcherCharactersTabLabel), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(find.text('المزيد مثل هذا'), findsNothing);
    expect(find.text('طاقم الشخصيات'), findsNothing);
    expect(visited, contains(detailsExtraSimilarTabIndex));

    final tabBar = tester.getRect(find.byType(TabBar));
    expect(tabBar.left, closeTo(0, 0.5));
    expect(tabBar.width, closeTo(390, 0.5));
    final tabBarWidget = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabBarWidget.indicatorSize, isNull);
    expect(tabBarWidget.labelPadding, isNull);
    expect(tabBarWidget.indicatorAnimation, isNull);
    for (final styleTab in tester.widgetList<FilterStyleTab>(
      find.byType(FilterStyleTab),
    )) {
      expect(styleTab.maxWidth, isNull);
    }
    final slotRects = tester
        .widgetList<InkWell>(
          find.descendant(
            of: find.byType(TabBar),
            matching: find.byType(InkWell),
          ),
        )
        .map((ink) => tester.getRect(find.byWidget(ink)))
        .toList();
    expect(slotRects, hasLength(3));
    expect((slotRects[0].width - slotRects[1].width).abs(), lessThan(1));
    expect((slotRects[1].width - slotRects[2].width).abs(), lessThan(1));
    expect(slotRects[0].width, closeTo(390 / 3, 1));
    expect(slotRects[0].center.dx, greaterThan(slotRects[1].center.dx));
    expect(slotRects[1].center.dx, greaterThan(slotRects[2].center.dx));
    final labelRects = tester.widgetList<Tab>(find.byType(Tab)).map((tab) {
      return tester.getRect(find.byWidget(tab));
    }).toList();
    expect(labelRects, hasLength(3));
    expect(labelRects[0].width, lessThan(slotRects[0].width * 0.85));
    expect(labelRects[1].width, lessThan(slotRects[1].width * 0.85));
    expect(labelRects[2].width, lessThan(slotRects[2].width * 0.85));
    expect(
      tester.getCenter(find.text(animeWitcherSimilarTabLabel)).dx,
      greaterThan(tester.getCenter(find.text(animeWitcherRelatedTabLabel)).dx),
    );
    expect(
      tester.getCenter(find.text(animeWitcherRelatedTabLabel)).dx,
      greaterThan(
        tester.getCenter(find.text(animeWitcherCharactersTabLabel)).dx,
      ),
    );
    await _writeShot(
      tester,
      'details_extra_tabs_rtl_order.png',
      const ValueKey('details-extra-tabs-order-shot'),
    );

    final first = tester.getRect(find.byKey(const ValueKey('similar-0')));
    final second = tester.getRect(find.byKey(const ValueKey('similar-1')));
    final third = tester.getRect(find.byKey(const ValueKey('similar-2')));
    final fourth = tester.getRect(find.byKey(const ValueKey('similar-3')));
    expect((first.top - second.top).abs(), lessThan(1));
    expect((second.top - third.top).abs(), lessThan(1));
    expect(first.left, greaterThan(second.left));
    expect(second.left, greaterThan(third.left));
    expect(fourth.top, greaterThan(first.bottom - 1));
    expect(find.text('مسلسل'), findsWidgets);
    expect(find.text('2024'), findsWidgets);

    await tester.tap(find.text(animeWitcherRelatedTabLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(visited, contains(detailsExtraRelatedTabIndex));
    expect(find.text(animeWitcherRelatedEmptyMessage), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('related-loading-grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('related-loading-5')), findsOneWidget);

    final artifacts = debugShotDirectory();
    if (artifacts == null) return;
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('details-extra-tabs-shot'),
          child: ColoredBox(
            color: Colors.black,
            child: ListView(
              children: [
                DetailsExtraTabs(
                  similar: AsyncData(<MultimediaItem>[
                    _item('SimilarOne', 's1'),
                    _item('SimilarTwo', 's2'),
                    _item('SimilarThree', 's3'),
                    _item('SimilarFour', 's4'),
                  ]),
                  related: const AsyncLoading(),
                  relatedHasMore: false,
                  cast: const AsyncLoading(),
                  onTabBecameVisible: (_) {},
                  onAnimeTap: (_) {},
                  onCharacterTap: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('details-extra-tabs-shot')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${artifacts.path}/details_extra_tabs_similar_grid.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets(
    'extra-tab gold underline sizes to the label like Details/Episodes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(_loadWalkthroughFonts);

      await tester.pumpWidget(
        _app(
          RepaintBoundary(
            key: const ValueKey('details-extra-tabs-indicator-shot'),
            child: ColoredBox(
              color: Colors.black,
              child: DetailsExtraTabs(
                similar: AsyncData(<MultimediaItem>[_item('SimilarOne', 's1')]),
                related: const AsyncData(<MultimediaItem>[]),
                relatedHasMore: false,
                cast: const AsyncData(<Actor>[]),
                onTabBecameVisible: (_) {},
                onAnimeTap: (_) {},
                onCharacterTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final tabBar = tester.widget<TabBar>(find.byType(TabBar));
      expect(tabBar.indicatorSize, isNull);
      expect(tabBar.indicatorAnimation, isNull);

      final similarLabel = tester.getRect(
        find.text(animeWitcherSimilarTabLabel),
      );
      final similarTab = tester.widgetList<Tab>(find.byType(Tab)).first;
      final similarLabelBox = tester.getRect(find.byWidget(similarTab));
      final similarSlot = tester.getRect(
        find.byWidget(
          tester
              .widgetList<InkWell>(
                find.descendant(
                  of: find.byType(TabBar),
                  matching: find.byType(InkWell),
                ),
              )
              .first,
        ),
      );
      expect(similarLabelBox.width, lessThan(similarSlot.width * 0.9));
      expect(
        (similarLabelBox.center.dx - similarLabel.center.dx).abs(),
        lessThan(12),
      );

      final (goldLeft, goldRight) = await _goldUnderlineXSpan(
        tester,
        const ValueKey('details-extra-tabs-indicator-shot'),
      );
      final goldWidth = goldRight - goldLeft;
      expect(goldWidth, greaterThan(12));
      expect(goldWidth, lessThan(similarSlot.width * 0.9));
      expect(
        ((goldLeft + goldRight) / 2 - similarLabel.center.dx).abs(),
        lessThan(18),
      );

      await _writeShot(
        tester,
        'details_extra_tabs_label_indicator.png',
        const ValueKey('details-extra-tabs-indicator-shot'),
      );
    },
  );

  testWidgets('extra-tab underline follows the finger like Details/Episodes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('details-extra-tabs-indicator-drag-shot'),
          child: ColoredBox(
            color: Colors.black,
            child: DetailsExtraTabs(
              similar: AsyncData(<MultimediaItem>[_item('SimilarOne', 's1')]),
              related: const AsyncData(<MultimediaItem>[]),
              relatedHasMore: false,
              cast: const AsyncData(<Actor>[]),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final controller = tester.widget<TabBar>(find.byType(TabBar)).controller!;
    expect(controller.index, detailsExtraSimilarTabIndex);
    expect(controller.offset, 0);

    final extraRect = tester.getRect(
      find.byKey(const ValueKey('details-extra-tab-view')),
    );
    final gesture = await tester.startGesture(extraRect.center);
    await gesture.moveBy(const Offset(110, 0));
    await tester.pump();

    var value = controller.animation!.value;
    if (value.abs() < 0.08) {
      await gesture.moveBy(const Offset(-220, 0));
      await tester.pump();
      value = controller.animation!.value;
    }
    expect(value, greaterThan(0.08));
    expect(value, lessThan(0.95));
    expect(find.text(animeWitcherSimilarTabLabel), findsOneWidget);
    expect(find.text(animeWitcherRelatedTabLabel), findsOneWidget);

    await _writeShot(
      tester,
      'details_extra_tabs_indicator_mid_drag.png',
      const ValueKey('details-extra-tabs-indicator-drag-shot'),
    );

    await gesture.moveBy(
      controller.offset >= 0 ? const Offset(130, 0) : const Offset(-130, 0),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.index, detailsExtraRelatedTabIndex);
  });

  testWidgets('related tab wraps 3 posters and appends المزيد after five', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    var showMore = 0;
    await tester.pumpWidget(
      _app(
        ListView(
          children: [
            DetailsExtraTabs(
              similar: const AsyncData(<MultimediaItem>[]),
              related: AsyncData(<MultimediaItem>[
                for (var index = 1; index <= 7; index++)
                  _item(
                    'Related$index',
                    'r$index',
                    relation: index == 1 ? 'السابق' : 'اخري',
                  ),
              ]),
              relatedHasMore: true,
              cast: const AsyncLoading(),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
              onShowMoreRelated: () => showMore++,
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(animeWitcherRelatedTabLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);

    expect(find.byKey(const ValueKey('related-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('related-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('related-5')), findsNothing);
    expect(find.byKey(const ValueKey('related-more')), findsOneWidget);
    expect(find.text(animeWitcherShowMoreLabel), findsOneWidget);
    expect(find.text('السابق'), findsOneWidget);

    final first = tester.getRect(find.byKey(const ValueKey('related-0')));
    final second = tester.getRect(find.byKey(const ValueKey('related-1')));
    final third = tester.getRect(find.byKey(const ValueKey('related-2')));
    expect((first.top - second.top).abs(), lessThan(1));
    expect(first.left, greaterThan(second.left));
    expect(second.left, greaterThan(third.left));

    await tester.tap(find.byKey(const ValueKey('related-more')));
    expect(showMore, 1);
  });

  testWidgets('character tab uses catalog cards on horizontal rails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    final main = _mainActors(11);
    final supporting = <Actor>[
      _actor(id: 's1', name: 'Support One', role: 'شخصية ثانوية', likes: 9),
      _actor(id: 's2', name: 'Support Two', role: 'شخصية ثانوية', likes: 4),
    ];
    final openedRoles = <String>[];

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('details-character-rails-shot'),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              DetailsCharacterRails(
                cast: <Actor>[...main, ...supporting],
                onCharacterTap: (_) {},
                onShowMore: openedRoles.add,
              ),
            ],
          ),
        ),
      ),
    );
    await _settleCharacterRails(tester);

    expect(find.text(animeWitcherMainCharactersHeader), findsOneWidget);
    expect(find.text(animeWitcherSupportingCharactersHeader), findsOneWidget);
    expect(find.text('طاقم الشخصيات'), findsNothing);
    expect(find.byType(CircleAvatar), findsNothing);
    expect(
      find.byKey(const ValueKey('details-character-rail-Main')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-rail-Supporting')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ListView && widget.scrollDirection == Axis.horizontal,
      ),
      findsNWidgets(2),
    );
    expect(find.byType(GridView), findsNothing);
    expect(
      find.byKey(const ValueKey('details-character-Main-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-10')),
      findsNothing,
    );

    final mainScrollable = _railScrollable(tester, 'Main');
    expect(
      mainScrollable.position.pixels,
      mainScrollable.position.minScrollExtent,
    );
    expect(
      _railScrollable(tester, 'Supporting').position.pixels,
      _railScrollable(tester, 'Supporting').position.minScrollExtent,
    );

    final rail = tester.getRect(
      find.byKey(const ValueKey('details-character-rail-Main')),
    );
    final mainFirst = tester.getRect(
      find.byKey(const ValueKey('details-character-Main-0')),
    );
    final mainSecond = tester.getRect(
      find.byKey(const ValueKey('details-character-Main-1')),
    );
    expect(mainFirst.left, greaterThan(mainSecond.left));
    expect(mainFirst.right, closeTo(rail.right, 1.5));
    expect(
      find.byKey(const ValueKey('details-character-Main-more')),
      findsNothing,
    );

    final directionality = tester.widget<Directionality>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('details-character-rail-Main')),
            matching: find.byType(Directionality),
          )
          .first,
    );
    expect(directionality.textDirection, TextDirection.rtl);
    expect(
      tester
          .widget<PagedRail>(
            find.byKey(const ValueKey('details-character-rail-Main')),
          )
          .reverse,
      isFalse,
    );

    await _writeShot(
      tester,
      'details_character_rails_rtl_start.png',
      const ValueKey('details-character-rails-shot'),
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('details-character-Main-more')),
      120,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('details-character-rail-Main')),
        matching: find.byType(Scrollable),
      ),
    );
    final moreScrollable = _railScrollable(tester, 'Main');
    moreScrollable.position.jumpTo(moreScrollable.position.maxScrollExtent);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('details-character-Main-more')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-9')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-10')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('details-character-Supporting-more')),
      findsNothing,
    );

    await _writeShot(
      tester,
      'details_character_rails_more_left_end.png',
      const ValueKey('details-character-rails-shot'),
    );

    await tester.tap(find.byKey(const ValueKey('details-character-Main-more')));
    expect(openedRoles, <String>['Main']);
  });

  testWidgets('exactly 10 main characters skip المزيد', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('details-character-ten-shot'),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              DetailsCharacterRails(
                cast: _mainActors(10),
                onCharacterTap: (_) {},
                onShowMore: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await _settleCharacterRails(tester);

    expect(
      find.byKey(const ValueKey('details-character-Main-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-10')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-more')),
      findsNothing,
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('details-character-Main-9')),
      120,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('details-character-rail-Main')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-9')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-more')),
      findsNothing,
    );
    expect(find.text(animeWitcherShowMoreLabel), findsNothing);

    await _writeShot(
      tester,
      'details_character_rails_ten_no_more.png',
      const ValueKey('details-character-ten-shot'),
    );
  });

  testWidgets('opening the characters extra tab keeps rails at the RTL start', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        ListView(
          children: [
            DetailsExtraTabs(
              similar: AsyncData(<MultimediaItem>[_item('SimilarOne', 's1')]),
              related: const AsyncData(<MultimediaItem>[]),
              relatedHasMore: false,
              cast: AsyncData(_mainActors(11)),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
              onShowMoreCharacters: (_) {},
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('similar-0')), findsOneWidget);

    await tester.tap(find.text(animeWitcherCharactersTabLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _settleCharacterRails(tester);

    final mainScrollable = _railScrollable(tester, 'Main');
    expect(
      mainScrollable.position.pixels,
      mainScrollable.position.minScrollExtent,
    );
    final rail = tester.getRect(
      find.byKey(const ValueKey('details-character-rail-Main')),
    );
    final mainFirst = tester.getRect(
      find.byKey(const ValueKey('details-character-Main-0')),
    );
    expect(mainFirst.right, closeTo(rail.right, 2));
    expect(
      find.byKey(const ValueKey('details-character-Main-more')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('details-character-Main-10')),
      findsNothing,
    );
  });

  testWidgets('similar search-disabled message matches the APK', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        DetailsPosterGrid(items: const <MultimediaItem>[], onItemTap: (_) {}),
      ),
    );
    await tester.pumpWidget(
      _app(
        DetailsExtraTabs(
          similar: AsyncError<List<MultimediaItem>>(
            const AnimeWitcherSearchDisabledException(
              animeWitcherSimilarSearchDisabledMessage,
            ),
            StackTrace.empty,
          ),
          related: const AsyncData(<MultimediaItem>[]),
          relatedHasMore: false,
          cast: const AsyncData(<Actor>[]),
          onTabBecameVisible: (_) {},
          onAnimeTap: (_) {},
          onCharacterTap: (_) {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text(animeWitcherSimilarSearchDisabledMessage), findsOneWidget);
    expect(find.text(animeWitcherSimilarEmptyMessage), findsNothing);
  });

  testWidgets(
    'empty and loading extra tabs keep the 6-card height and center',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(_loadWalkthroughFonts);

      Future<Size> pumpBody({
        required AsyncValue<List<MultimediaItem>> similar,
        required AsyncValue<List<MultimediaItem>> related,
      }) async {
        await tester.pumpWidget(
          _app(
            DetailsExtraTabs(
              similar: similar,
              related: related,
              relatedHasMore: false,
              cast: const AsyncLoading(),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        return tester.getSize(
          find.byKey(const ValueKey('details-extra-tab-view')),
        );
      }

      final loadingSize = await pumpBody(
        similar: const AsyncLoading(),
        related: const AsyncLoading(),
      );
      final emptySize = await pumpBody(
        similar: const AsyncData(<MultimediaItem>[]),
        related: const AsyncData(<MultimediaItem>[]),
      );
      final filledSize = await pumpBody(
        similar: AsyncData(<MultimediaItem>[
          for (var index = 0; index < 6; index++) _item('S$index', 's$index'),
        ]),
        related: const AsyncData(<MultimediaItem>[]),
      );

      expect(loadingSize.height, closeTo(emptySize.height, 0.5));
      expect(emptySize.height, closeTo(filledSize.height, 0.5));
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(animeWitcherRelatedTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(animeWitcherRelatedEmptyMessage), findsOneWidget);
      final box = tester.getRect(
        find.byKey(const ValueKey('details-extra-tab-view')),
      );
      final message = tester.getCenter(
        find.text(animeWitcherRelatedEmptyMessage),
      );
      expect((message.dx - box.center.dx).abs(), lessThan(24));
      expect((message.dy - box.center.dy).abs(), lessThan(48));

      final artifacts = debugShotDirectory();
      if (artifacts == null) return;
      await tester.pumpWidget(
        _app(
          RepaintBoundary(
            key: const ValueKey('details-extra-empty-shot'),
            child: ColoredBox(
              color: Colors.black,
              child: DetailsExtraTabs(
                similar: const AsyncData(<MultimediaItem>[]),
                related: const AsyncData(<MultimediaItem>[]),
                relatedHasMore: false,
                cast: const AsyncData(<Actor>[]),
                onTabBecameVisible: (_) {},
                onAnimeTap: (_) {},
                onCharacterTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text(animeWitcherRelatedTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('details-extra-empty-shot')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${artifacts.path}/details_extra_tabs_related_empty.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    },
  );

  testWidgets(
    'similar tab shows five posters plus المزيد when count exceeds 6',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var openedSimilar = 0;
      await tester.pumpWidget(
        _app(
          ListView(
            children: [
              DetailsExtraTabs(
                similar: AsyncData(<MultimediaItem>[
                  for (var index = 0; index < 7; index++)
                    _item('Similar$index', 's$index'),
                ]),
                similarHasMore: true,
                related: const AsyncData(<MultimediaItem>[]),
                relatedHasMore: false,
                cast: const AsyncLoading(),
                onTabBecameVisible: (_) {},
                onAnimeTap: (_) {},
                onCharacterTap: (_) {},
                onShowMoreSimilar: () => openedSimilar++,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('similar-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('similar-4')), findsOneWidget);
      expect(find.byKey(const ValueKey('similar-5')), findsNothing);
      expect(find.byKey(const ValueKey('similar-more')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('similar-more')));
      expect(openedSimilar, 1);
    },
  );

  testWidgets('six similar titles show all posters and skip المزيد', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        ListView(
          children: [
            DetailsExtraTabs(
              similar: AsyncData(<MultimediaItem>[
                for (var index = 0; index < 6; index++)
                  _item('Similar$index', 's$index'),
              ]),
              related: const AsyncData(<MultimediaItem>[]),
              relatedHasMore: false,
              cast: const AsyncLoading(),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('similar-5')), findsOneWidget);
    expect(find.byKey(const ValueKey('similar-more')), findsNothing);
  });

  testWidgets('similar المزيد opens the full similar page', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            return ListView(
              children: [
                DetailsExtraTabs(
                  similar: AsyncData(<MultimediaItem>[
                    for (var index = 0; index < 8; index++)
                      _item('Similar$index', 's$index'),
                  ]),
                  similarHasMore: true,
                  related: const AsyncData(<MultimediaItem>[]),
                  relatedHasMore: false,
                  cast: const AsyncLoading(),
                  onTabBecameVisible: (_) {},
                  onAnimeTap: (_) {},
                  onCharacterTap: (_) {},
                  onShowMoreSimilar: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          appBar: AppBar(
                            title: const Text(animeWitcherSimilarTabLabel),
                          ),
                          body: const Center(child: Text('similar-full-page')),
                        ),
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('similar-more')));
    await tester.pumpAndSettle();
    expect(find.text('similar-full-page'), findsOneWidget);
    expect(find.text(animeWitcherSimilarTabLabel), findsWidgets);
  });

  testWidgets('related المزيد opens the full related page', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            return ListView(
              children: [
                DetailsExtraTabs(
                  similar: const AsyncData(<MultimediaItem>[]),
                  related: AsyncData(<MultimediaItem>[
                    for (var index = 0; index < 8; index++)
                      _item('Related$index', 'r$index'),
                  ]),
                  relatedHasMore: true,
                  cast: const AsyncLoading(),
                  onTabBecameVisible: (_) {},
                  onAnimeTap: (_) {},
                  onCharacterTap: (_) {},
                  onShowMoreRelated: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          appBar: AppBar(
                            title: const Text(animeWitcherRelatedTabLabel),
                          ),
                          body: const Center(child: Text('related-full-page')),
                        ),
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text(animeWitcherRelatedTabLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('related-more')));
    await tester.pumpAndSettle();
    expect(find.text('related-full-page'), findsOneWidget);
    expect(find.text(animeWitcherRelatedTabLabel), findsWidgets);
  });

  testWidgets('extra-tab swipe does not switch details and episodes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final parentController = TabController(length: 2, vsync: tester);
    addTearDown(parentController.dispose);

    await tester.pumpWidget(
      _app(
        Column(
          children: [
            Expanded(
              child: TabBarView(
                key: const ValueKey('parent-details-pager'),
                controller: parentController,
                children: [
                  ListView(
                    children: [
                      const SizedBox(
                        height: 160,
                        child: Center(child: Text('above-extra')),
                      ),
                      DetailsExtraTabs(
                        similar: AsyncData(<MultimediaItem>[
                          _item('SimilarOne', 's1'),
                        ]),
                        related: const AsyncData(<MultimediaItem>[]),
                        relatedHasMore: false,
                        cast: const AsyncData(<Actor>[]),
                        onTabBecameVisible: (_) {},
                        onAnimeTap: (_) {},
                        onCharacterTap: (_) {},
                      ),
                    ],
                  ),
                  const Center(child: Text('episodes-page')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(parentController.index, 0);
    expect(find.text('above-extra'), findsOneWidget);

    final extraRect = tester.getRect(
      find.byKey(const ValueKey('details-extra-tab-view')),
    );
    await tester.timedDragFrom(
      extraRect.center,
      const Offset(-280, 0),
      const Duration(milliseconds: 280),
    );
    await tester.pumpAndSettle();
    if (find.text(animeWitcherRelatedEmptyMessage).evaluate().isEmpty &&
        find.text(animeWitcherCharactersEmptyMessage).evaluate().isEmpty) {
      await tester.timedDragFrom(
        extraRect.center,
        const Offset(280, 0),
        const Duration(milliseconds: 280),
      );
      await tester.pumpAndSettle();
    }
    expect(parentController.index, 0);
    expect(find.text('episodes-page'), findsNothing);
    expect(
      find.text(animeWitcherRelatedEmptyMessage).evaluate().isNotEmpty ||
          find.text(animeWitcherCharactersEmptyMessage).evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets(
    'characters tab has no nested vertical scroll and both rails stay in view',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(_loadWalkthroughFonts);

      await tester.pumpWidget(
        _app(
          ListView(
            children: [
              DetailsExtraTabs(
                similar: AsyncData(<MultimediaItem>[_item('SimilarOne', 's1')]),
                related: const AsyncData(<MultimediaItem>[]),
                relatedHasMore: false,
                cast: AsyncData(<Actor>[
                  ..._mainActors(11),
                  _actor(
                    id: 's1',
                    name: 'Support One',
                    role: 'شخصية ثانوية',
                    likes: 9,
                  ),
                  _actor(
                    id: 's2',
                    name: 'Support Two',
                    role: 'شخصية ثانوية',
                    likes: 4,
                  ),
                ]),
                onTabBecameVisible: (_) {},
                onAnimeTap: (_) {},
                onCharacterTap: (_) {},
                onShowMoreCharacters: (_) {},
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text(animeWitcherCharactersTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _settleCharacterRails(tester);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('details-extra-tab-view')),
          matching: find.byWidgetPredicate((widget) {
            return widget is Scrollable &&
                (widget.axisDirection == AxisDirection.down ||
                    widget.axisDirection == AxisDirection.up);
          }),
        ),
        findsNothing,
      );

      final tabView = tester.getRect(
        find.byKey(const ValueKey('details-extra-tab-view')),
      );
      final mainHeader = tester.getRect(
        find.text(animeWitcherMainCharactersHeader),
      );
      final supportHeader = tester.getRect(
        find.text(animeWitcherSupportingCharactersHeader),
      );
      final supportRail = tester.getRect(
        find.byKey(const ValueKey('details-character-rail-Supporting')),
      );
      expect(mainHeader.top, greaterThanOrEqualTo(tabView.top - 0.5));
      expect(supportHeader.top, greaterThan(mainHeader.bottom));
      expect(supportRail.bottom, lessThanOrEqualTo(tabView.bottom + 1));
    },
  );

  testWidgets('vertical drag on characters scrolls the parent details page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(_loadWalkthroughFonts);

    await tester.pumpWidget(
      _app(
        ListView(
          children: [
            const SizedBox(
              height: 360,
              child: Center(child: Text('above-extra')),
            ),
            DetailsExtraTabs(
              similar: AsyncData(<MultimediaItem>[_item('SimilarOne', 's1')]),
              related: const AsyncData(<MultimediaItem>[]),
              relatedHasMore: false,
              cast: AsyncData(_mainActors(11)),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
              onShowMoreCharacters: (_) {},
            ),
            const SizedBox(
              height: 1400,
              child: Center(child: Text('below-extra')),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text(animeWitcherCharactersTabLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _settleCharacterRails(tester);

    final parent = tester.state<ScrollableState>(
      find.byWidgetPredicate((widget) {
        return widget is Scrollable &&
            widget.axisDirection == AxisDirection.down;
      }).first,
    );
    expect(parent.position.pixels, 0);

    await tester.timedDrag(
      find.text(animeWitcherMainCharactersHeader),
      const Offset(0, -220),
      const Duration(milliseconds: 280),
    );
    await tester.pumpAndSettle();

    expect(parent.position.pixels, greaterThan(80));
  });

  Widget loadingRail(List<int> visited, {double above = 0}) => _app(
    CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            children: [
              if (above > 0)
                SizedBox(height: above, child: const Text('above-fold')),
              DetailsExtraTabs(
                similar: const AsyncLoading(),
                related: const AsyncLoading(),
                relatedHasMore: false,
                cast: const AsyncLoading(),
                onTabBecameVisible: visited.add,
                onAnimeTap: (_) {},
                onCharacterTap: (_) {},
              ),
            ],
          ),
        ),
      ],
    ),
  );

  testWidgets('a canceled peek paints the next tab without visiting it', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final visited = <int>[];
    await tester.pumpWidget(loadingRail(visited));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final pager = tester.getRect(
      find.byKey(const ValueKey('details-extra-tab-view')),
    );
    final swipe = await tester.startGesture(pager.center);
    await swipe.moveBy(const Offset(28, 0));
    await tester.pump();
    await swipe.moveBy(const Offset(74, 0));
    await tester.pump();
    final grid = find.byKey(const ValueKey('related-loading-grid'));
    expect(grid, findsOneWidget);
    expect(
      tester.getRect(grid).intersect(pager).width,
      inExclusiveRange(0, pager.width),
    );
    expect(visited, [detailsExtraSimilarTabIndex]);
    final sweep = find.byType(ShimmerSweep);
    expect(sweep, findsOneWidget);
    expect(find.descendant(of: sweep, matching: grid), findsNothing);
    await swipe.cancel();
    await settleLoadingLayout(tester, const Duration(milliseconds: 40));
    expect(visited, [detailsExtraSimilarTabIndex]);
    expect(grid, findsNothing);
    expect(tester.binding.transientCallbackCount, 1);
  });

  testWidgets('all three sweeps change pixels without moving the card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: loadingRail([])));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    Future<int> sample(Offset point) async => (await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return bytes.getUint32(
          4 * (point.dy.floor() * image.width + point.dx.floor()),
        );
      } finally {
        image.dispose();
      }
    }))!;

    for (final (label, slot) in [
      (animeWitcherSimilarTabLabel, 'similar-loading-1'),
      (animeWitcherRelatedTabLabel, 'related-loading-1'),
      (animeWitcherCharactersTabLabel, 'characters-loading-main'),
    ]) {
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 350));
      final silhouette = find.byKey(ValueKey(slot));
      final rect = tester.getRect(silhouette);
      expect(find.byType(ShimmerSweep), findsOneWidget);
      final samples = <int>{};
      for (var i = 0; i < 3; i++) {
        samples.add(await sample(rect.center));
        await tester.pump(const Duration(milliseconds: 360));
        expect(tester.getRect(silhouette), rect);
      }
      expect(samples.length, greaterThan(1), reason: label);
    }
    await tester.pump(const Duration(seconds: 4));
    expect(find.byType(ShimmerSweep), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('one moving highlight follows pending tabs through rapid taps', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final visited = <int>[];
    await tester.pumpWidget(loadingRail(visited));
    await tester.pump();
    final shine = find.byType(ShimmerSweep);
    expect(shine, findsOneWidget);
    final scheme = Theme.of(tester.element(shine)).colorScheme;
    final sweep = tester.widget<ShimmerSweep>(shine);
    expect(sweep.baseColor, scheme.surfaceContainerHighest);
    expect(sweep.highlightColor, isNot(sweep.baseColor));
    for (final (label, key) in [
      (animeWitcherCharactersTabLabel, 'characters-loading-main'),
      (animeWitcherRelatedTabLabel, 'related-loading-grid'),
      (animeWitcherSimilarTabLabel, 'similar-loading-grid'),
    ]) {
      await tester.tap(find.text(label));
      await tester.pump();
      // When the previous slide is interrupted it may first have to
      // travel past another page. Check its first *exposed* frame.
      final targetIndex = tester
          .widget<TabBar>(find.byType(TabBar))
          .controller!
          .index;
      final pages = tester.widget<PageView>(find.byType(PageView)).controller!;
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if ((pages.page! - targetIndex).abs() < 1) break;
      }
      expect(shine, findsOneWidget, reason: label);
      final target = find.descendant(
        of: shine,
        matching: find.byKey(ValueKey(key)),
      );
      expect(target, findsOneWidget, reason: label);
      final rect = tester.getRect(target);
      final pager = tester.getRect(
        find.byKey(const ValueKey('details-extra-tab-view')),
      );
      expect(rect.overlaps(pager), isTrue);
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.pump(const Duration(seconds: 4));
    expect(shine, findsOneWidget);
    expect(find.byKey(const ValueKey('similar-loading-grid')), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion gives each pending tab a static silhouette', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final visited = <int>[];
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(loadingRail(visited));
    await tester.pump();
    expect(find.byType(ShimmerSweep), findsNothing);
    for (final label in [
      animeWitcherRelatedTabLabel,
      animeWitcherCharactersTabLabel,
    ]) {
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.byType(ShimmerSweep), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(ShimmerSweep), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }
    expect(
      find.byKey(const ValueKey('characters-loading-main')),
      findsOneWidget,
    );
    expect(visited, [0, 1, 2]);
  });

  testWidgets('a taller viewport wakes a deferred Similar rail once', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 600);
    addTearDown(tester.view.reset);
    final visited = <int>[];
    await tester.pumpWidget(loadingRail(visited, above: 640));
    await tester.pump();
    expect(visited, isEmpty);
    tester.view.physicalSize = const Size(390, 1280);
    await tester.pump();
    await tester.pump();
    expect(visited, <int>[detailsExtraSimilarTabIndex]);
    expect(find.byKey(const ValueKey('similar-loading-grid')), findsOneWidget);
    expect(find.byType(ShimmerSweep), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 1);
  });

  testWidgets('a loading grid is accessible and repaints without the section', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final semantics = tester.ensureSemantics();
    final visited = <int>[];
    try {
      await tester.pumpWidget(loadingRail(visited));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(visited, <int>[detailsExtraSimilarTabIndex]);
      expect(find.bySemanticsLabel('جارٍ التحميل...'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    for (var index = 0; index < 6; index++) {
      final card = find.byKey(ValueKey('similar-loading-$index'));
      expect(card, findsOneWidget);
      expect(card.hitTestable(), findsNothing);
    }

    final section = tester.renderObject(find.byType(SliverToBoxAdapter).first);
    final painted = <RenderObject>[];
    final previous = debugOnProfilePaint;
    try {
      debugOnProfilePaint = painted.add;
      await tester.pump(const Duration(milliseconds: 80));
    } finally {
      debugOnProfilePaint = previous;
    }
    expect(tester.binding.transientCallbackCount, 1);
    expect(painted, isNot(contains(section)));
  });

  testWidgets(
    'similar extra tab waits until the section is on screen and caches',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final visited = <int>[];
      await tester.pumpWidget(loadingRail(visited, above: 2000));
      await tester.pump();
      await tester.pump();

      expect(find.text('above-fold'), findsOneWidget);
      expect(find.text(animeWitcherSimilarTabLabel), findsOneWidget);
      expect(visited, isEmpty);
      expect(find.byKey(const ValueKey('similar-loading-grid')), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.ensureVisible(find.byType(DetailsExtraTabs));
      await tester.pump();
      await tester.pump();

      expect(visited, <int>[detailsExtraSimilarTabIndex]);
      expect(
        find.byKey(const ValueKey('similar-loading-grid')),
        findsOneWidget,
      );
      expect(find.byType(ShimmerSweep), findsOneWidget);

      final verticalScrollable = find.byWidgetPredicate((widget) {
        return widget is Scrollable &&
            widget.axisDirection == AxisDirection.down;
      });
      await tester.drag(verticalScrollable.first, const Offset(0, 1600));
      await tester.pump();
      expect(find.byType(ShimmerSweep), findsNothing);
      await tester.ensureVisible(find.byType(DetailsExtraTabs));
      await tester.pump();
      await tester.pump();

      expect(visited, <int>[detailsExtraSimilarTabIndex]);
    },
  );

  testWidgets(
    'reselecting أنميات مشابهة after related does not notify similar again',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final visited = <int>[];
      await tester.pumpWidget(
        _app(
          DetailsExtraTabs(
            similar: const AsyncLoading(),
            related: const AsyncLoading(),
            relatedHasMore: false,
            cast: const AsyncLoading(),
            onTabBecameVisible: visited.add,
            onAnimeTap: (_) {},
            onCharacterTap: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(visited, <int>[detailsExtraSimilarTabIndex]);

      await tester.tap(find.text(animeWitcherRelatedTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(visited, <int>[
        detailsExtraSimilarTabIndex,
        detailsExtraRelatedTabIndex,
      ]);

      await tester.tap(find.text(animeWitcherSimilarTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(visited, <int>[
        detailsExtraSimilarTabIndex,
        detailsExtraRelatedTabIndex,
      ]);
    },
  );

  testWidgets(
    'switching away from a pending cast does not overflow a short pager',
    (tester) async {
      tester.view.physicalSize = const Size(840, 390);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final visited = <int>[];
      await tester.pumpWidget(loadingRail(visited));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(animeWitcherCharactersTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final main = find.byKey(const ValueKey('characters-loading-main'));
      final supporting = find.byKey(
        const ValueKey('characters-loading-supporting'),
      );
      expect(main, findsOneWidget);
      expect(supporting, findsOneWidget);
      expect(tester.getSize(main).height, detailsCharacterRailRowHeight);
      expect(
        tester.getBottomLeft(main).dy,
        lessThan(tester.getTopLeft(supporting).dy),
      );
      final pager = find.byKey(const ValueKey('details-extra-tab-view'));
      final castHeight = tester.getSize(pager).height;
      await tester.tap(find.text(animeWitcherRelatedTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(const ValueKey('related-loading-grid')),
        findsOneWidget,
      );
      expect(tester.getSize(pager).height, lessThan(castHeight));
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'single-row similar, related and single-rail characters keep the full two-row height on phones',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 920));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final body = find.byKey(const ValueKey('details-extra-tab-view'));
      await tester.pumpWidget(
        _app(
          DetailsExtraTabs(
            similar: AsyncData(<MultimediaItem>[
              for (var index = 0; index < 6; index++) _item('S$index', 's$index'),
            ]),
            related: AsyncData(<MultimediaItem>[_item('R0', 'r0')]),
            relatedHasMore: false,
            cast: AsyncData(<Actor>[
              _actor(
                id: 'm1',
                name: 'Main One',
                role: 'شخصية رئيسية',
                likes: 10,
              ),
            ]),
            onTabBecameVisible: (_) {},
            onAnimeTap: (_) {},
            onCharacterTap: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final twoRowHeight = tester.getSize(body).height;

      // Switch to Related (1 item = single row): height must stay fixed.
      await tester.tap(find.text(animeWitcherRelatedTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.getSize(body).height, closeTo(twoRowHeight, 0.5));

      // Switch to Characters (single role rail): height must not shrink below
      // the two-row height.
      await tester.tap(find.text(animeWitcherCharactersTabLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.getSize(body).height, closeTo(twoRowHeight, 0.5));

      // Repump with 0–3 similar items: height must still match two rows.
      for (final count in [0, 1, 3]) {
        await tester.pumpWidget(
          _app(
            DetailsExtraTabs(
              similar: AsyncData(<MultimediaItem>[
                for (var index = 0; index < count; index++)
                  _item('S$index', 's$index'),
              ]),
              related: const AsyncData(<MultimediaItem>[]),
              relatedHasMore: false,
              cast: const AsyncData(<Actor>[]),
              onTabBecameVisible: (_) {},
              onAnimeTap: (_) {},
              onCharacterTap: (_) {},
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.getSize(body).height,
          closeTo(twoRowHeight, 0.5),
          reason: 'similar count=$count must keep the full two-row height',
        );
      }
    },
  );
}
