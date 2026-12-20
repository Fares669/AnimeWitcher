import 'dart:collection';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
// Match the app's Material route.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/card_flight_samples.dart';

const _screen = Size(390, 844);
const _homeShelf = ValueKey('source-shelf');
const _otherShelf = ValueKey('other-shelf');
const _destination = ValueKey('shelf-destination');
const _capture = ValueKey('shelf-flight-capture');
final _clip = find.byKey(const ValueKey('card-flight-clip'));
final _lift = find.byKey(const ValueKey('card-flight-lift'));

MultimediaItem _item(String id, {String? title, String? episode}) =>
    MultimediaItem(
      title: title ?? id,
      url: '/titles/$id',
      posterUrl: '',
      episodeBadge: episode,
      provider: 'fixture',
      contentType: MultimediaContentType.anime,
    );

RRect? _clipNow(WidgetTester t) =>
    t.widget<ClipRRect>(_clip).clipper?.getClip(t.getSize(_clip));

void _expectCenteredReturn(WidgetTester t) {
  final clip = _clipNow(t)!.outerRect;
  expect((clip.center - _screen.center(Offset.zero)).distance, lessThan(.001));
  expect(clip.width, inExclusiveRange(0, _screen.width));
  expect(_lift, findsNothing);
}

Future<List<int>> _pixel(WidgetTester t, Offset position) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_capture));
  return (await t.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final start =
          (position.dy.floor() * image.width + position.dx.floor()) * 4;
      return List.generate(4, (i) => data.getUint8(start + i));
    } finally {
      image.dispose();
    }
  }))!;
}

MultimediaItem _blankItem(String title, String url) => MultimediaItem.fromJson({
  'title': title,
  if (url.isNotEmpty) 'url': url,
  'type': 'anime',
  'provider': 'fixture',
});

class _CountedCatalog extends ListBase<MultimediaItem> {
  _CountedCatalog(this._items);
  final List<MultimediaItem> _items;
  int reads = 0;
  int iterations = 0;

  @override
  Iterator<MultimediaItem> get iterator {
    iterations++;
    return super.iterator;
  }

  @override
  int get length => _items.length;

  @override
  set length(int value) => throw UnsupportedError('fixed inventory');

  @override
  MultimediaItem operator [](int index) {
    reads++;
    return _items[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('fixed inventory');
}

typedef _ShelfBinding = ({Object? identity, ViewAllCategory category});

class _Shelf {
  _Shelf({MultimediaItem? selected})
    : selected = selected ?? _item('selected', title: 'العمل الأول');

  final MultimediaItem selected;
  final neighbor = _item('neighbour', title: 'العمل المجاور');
  late final items = ValueNotifier<List<MultimediaItem>?>([selected, neighbor]);
  final binding = ValueNotifier<_ShelfBinding>((
    identity: _homeShelf,
    category: ViewAllCategory.providerContent,
  ));
  final opens = <String>[];

  Finder card(String title, {Key shelf = _homeShelf}) => find.descendant(
    of: find.byKey(shelf, skipOffstage: false),
    matching: find.byWidgetPredicate(
      (widget) => widget is MultimediaCard && widget.title == title,
      skipOffstage: false,
    ),
    skipOffstage: false,
  );

  Finder source(String title, {Key shelf = _homeShelf}) => find.descendant(
    of: card(title, shelf: shelf),
    matching: find.byType(CardFlightSource, skipOffstage: false),
    skipOffstage: false,
  );

  RenderOpacity render(
    WidgetTester t,
    String title, {
    Key shelf = _homeShelf,
  }) => t.renderObject<RenderOpacity>(source(title, shelf: shelf));

  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = _screen;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(items.dispose);
    addTearDown(binding.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => RepaintBoundary(key: _capture, child: child!),
        home: Builder(
          builder: (context) {
            void open(MultimediaItem item) {
              opens.add(item.url);
              Navigator.of(context).push(
                CardFlight.route<void>(
                  builder: (_) => const Scaffold(
                    key: _destination,
                    backgroundColor: Color(0xff0000ff),
                    body: SizedBox.expand(),
                  ),
                ),
              );
            }

            return Scaffold(
              body: Column(
                children: [
                  ValueListenableBuilder(
                    key: _homeShelf,
                    valueListenable: binding,
                    builder: (_, displayed, _) => ValueListenableBuilder(
                      valueListenable: items,
                      builder: (_, visible, _) => visible == null
                          ? const SizedBox.shrink()
                          : MediaHorizontalList(
                              flightShelfIdentity: displayed.identity,
                              title: 'رف المصدر',
                              mediaList: visible,
                              category: displayed.category,
                              showViewAll: false,
                              forcePortrait: true,
                              onTap: open,
                            ),
                    ),
                  ),
                  MediaHorizontalList(
                    key: _otherShelf,
                    flightShelfIdentity: _otherShelf,
                    title: 'رف آخر',
                    mediaList: [selected],
                    category: ViewAllCategory.providerContent,
                    showViewAll: false,
                    forcePortrait: true,
                    onTap: open,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> enter(WidgetTester t) async {
    await t.tap(card(selected.title));
    await t.pumpAndSettle();
    expect(find.byKey(_destination), findsOneWidget);
    expect(opens, [selected.url]);
  }

  Future<void> replace(WidgetTester t, List<MultimediaItem>? next) async {
    items.value = next;
    await t.pumpAndSettle();
  }

  Future<void> back(
    WidgetTester t, {
    Duration elapsed = const Duration(milliseconds: 125),
  }) async {
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(elapsed);
  }
}

typedef _OpeningRemount = ({
  _Shelf shelf,
  MultimediaItem updated,
  RenderOpacity decoy,
  Rect target,
  RRect presented,
});

Future<_OpeningRemount> _remountDuringOpening(
  WidgetTester t, {
  bool ambiguous = false,
}) async {
  final shelf = _Shelf();
  await shelf.mount(t);
  final original = shelf.render(t, shelf.selected.title);
  final originalRect = t.getRect(shelf.source(shelf.selected.title));
  final decoy = shelf.render(t, shelf.selected.title, shelf: _otherShelf);
  await t.tap(shelf.card(shelf.selected.title));
  await t.pump();
  await t.pump();
  final route = ModalRoute.of(t.element(find.byKey(_destination)))!;
  var openingPresented = false;
  for (var i = 0; i < 120; i++) {
    final clip = _clipNow(t);
    if (clip != null &&
        clip.outerRect.width >=
            originalRect.width + (_screen.width - originalRect.width) * .23) {
      openingPresented = true;
      break;
    }
    await t.pump(const Duration(milliseconds: 4));
  }
  expect(openingPresented, isTrue);
  expect(route.animation!.status, AnimationStatus.forward);

  // Keep the original shelf and its scope alive. Don't pumpAndSettle here:
  // reacquiring an origin on Back after completing the push already worked.
  shelf.items.value = [shelf.neighbor];
  await t.pump();
  expect(original.attached, isFalse);
  final updated = _item(
    'selected',
    title: 'العمل بعد التحديث',
    episode: 'الحلقة 12',
  );
  final far = _item('selected', title: 'نسخة مكررة بعيدة');
  shelf.items.value = [
    shelf.neighbor,
    updated,
    if (ambiguous) ...[
      for (var i = 0; i < 20; i++) _item('while-opening-$i'),
      far,
    ],
  ];
  await t.pump();
  expect(route.animation!.status, AnimationStatus.forward);
  if (ambiguous) expect(shelf.source(far.title), findsNothing);
  final candidate = shelf.render(t, updated.title);
  final target = t.getRect(shelf.source(updated.title));
  expect(candidate, isNot(same(original)));
  expect(target.left, isNot(closeTo(originalRect.left, 1)));
  expect(candidate.opacity, 1);
  expect(decoy.opacity, 1);
  return (
    shelf: shelf,
    updated: updated,
    decoy: decoy,
    target: target,
    presented: _clipNow(t)!,
  );
}

Future<RRect> _interruptOpening(WidgetTester t) async {
  expect(await t.binding.handlePopRoute(), isTrue);
  await t.pump();
  return _clipNow(t)!;
}

void _expectClipPose(RRect actual, RRect previous) {
  expect(
    (actual.outerRect.topLeft - previous.outerRect.topLeft).distance,
    lessThan(.01),
  );
  expect(
    (actual.outerRect.bottomRight - previous.outerRect.bottomRight).distance,
    lessThan(.01),
  );
  expect(actual.tlRadiusX, closeTo(previous.tlRadiusX, .01));
}

void main() {
  testWidgets(
    'an interrupted opening preserves velocity when the Home card moves',
    (t) async {
      final f = await _remountDuringOpening(t);
      final before = _clipNow(t)!.outerRect;
      const dt = Duration(microseconds: 100);
      Future<Rect> step() async {
        await t.pump(dt);
        expect(f.decoy.opacity, 1);
        return _clipNow(t)!.outerRect;
      }

      final b = await step();
      final frame = await step();
      final start = await _interruptOpening(t);
      expect(start.outerRect, frame);
      final d = await step();
      final e = await step();
      for (final edge in <double Function(Rect)>[
        (r) => r.left,
        (r) => r.top,
        (r) => r.right,
        (r) => r.bottom,
      ]) {
        final incoming = (3 * edge(frame) - 4 * edge(b) + edge(before)) / .0002;
        final outgoing = (-3 * edge(frame) + 4 * edge(d) - edge(e)) / .0002;
        expect(outgoing, closeTo(incoming, 1 + .005 * incoming.abs()));
      }
      await t.pumpAndSettle();
      expect(f.decoy.opacity, 1);
      expect(find.byKey(_destination), findsNothing);
    },
  );

  testWidgets(
    'an interrupted push lands on its remounted Home card, not a second rail',
    (t) async {
      final f = await _remountDuringOpening(t);
      _expectClipPose(await _interruptOpening(t), f.presented);
      final replacement = f.shelf.render(t, f.updated.title);

      var borrowedReplacement = false;
      Rect? last;
      for (var i = 0; i < 220; i++) {
        final clip = _clip.evaluate().isEmpty ? null : _clipNow(t);
        if (clip == null) break;
        last = clip.outerRect;
        expect(
          f.decoy.opacity,
          1,
          reason: 'matching work in another shelf is not this source',
        );
        borrowedReplacement |= replacement.opacity == 0;
        await t.pump(const Duration(milliseconds: 4));
      }
      expect(borrowedReplacement, isTrue);
      expect(last, isNotNull);
      expect((last!.topLeft - f.target.topLeft).distance, lessThan(2));
      expect((last.bottomRight - f.target.bottomRight).distance, lessThan(2));
      await t.pumpAndSettle();
      expect(find.byKey(_destination), findsNothing);
      expect(replacement.opacity, 1);
      expect(f.decoy.opacity, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'an interrupted landing does not chase a second remount after source loss',
    (t) async {
      final f = await _remountDuringOpening(t);
      _expectClipPose(await _interruptOpening(t), f.presented);
      final replacement = f.shelf.render(t, f.updated.title);
      await t.pump(const Duration(milliseconds: 12));
      expect(
        replacement.opacity,
        0,
        reason: 'the correct source was already borrowed',
      );
      final beforeLoss = _clipNow(t)!;

      f.shelf.items.value = [f.shelf.neighbor];
      await t.pump();
      expect(replacement.attached, isFalse);
      _expectClipPose(_clipNow(t)!, beforeLoss);

      f.shelf.items.value = [f.updated, f.shelf.neighbor];
      await t.pump();
      final later = f.shelf.render(t, f.updated.title);
      expect(later, isNot(same(replacement)));
      _expectClipPose(_clipNow(t)!, beforeLoss);
      for (
        var i = 0;
        i < 220 && find.byKey(_destination).evaluate().isNotEmpty;
        i++
      ) {
        expect(
          later.opacity,
          1,
          reason: 'the return may fade, but may not claim new sources',
        );
        expect(f.decoy.opacity, 1);
        expect(_lift, findsNothing);
        await t.pump(const Duration(milliseconds: 4));
      }
      await t.pumpAndSettle();
      expect(find.byKey(_destination), findsNothing);
      expect(later.opacity, 1);
      expect(f.decoy.opacity, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'an interrupted push does not adopt an ambiguous same-shelf remount',
    (t) async {
      final f = await _remountDuringOpening(t, ambiguous: true);
      _expectClipPose(await _interruptOpening(t), f.presented);
      final candidate = f.shelf.render(t, f.updated.title);
      for (
        var i = 0;
        i < 220 && find.byKey(_destination).evaluate().isNotEmpty;
        i++
      ) {
        expect(candidate.opacity, 1);
        expect(f.decoy.opacity, 1);
        expect(_lift, findsNothing);
        await t.pump(const Duration(milliseconds: 4));
      }
      await t.pumpAndSettle();
      expect(find.byKey(_destination), findsNothing);
      expect(candidate.opacity, 1);
      expect(f.decoy.opacity, 1);
      expect(t.takeException(), isNull);
    },
  );

  for (final (label, url) in [
    ('empty', ''),
    ('whitespace-only', ' \t\u00a0'),
  ]) {
    for (final remount in [false, true]) {
      testWidgets(
        'a $label URL cannot borrow a different Home poster after ${remount ? 'remount' : 'same-slot refresh'}',
        (t) async {
          final selected = _blankItem('العمل الأول بلا رابط', url);
          final unrelated = _blankItem('عمل آخر بلا رابط', url);
          expect(unrelated.provider, selected.provider);
          expect(unrelated.contentType, selected.contentType);
          expect(unrelated.url, selected.url);
          final shelf = _Shelf(selected: selected);
          await shelf.mount(t);
          final original = shelf.render(t, selected.title);
          await shelf.enter(t);
          if (remount) {
            // Remove just this card, not the shelf or its source registry.
            await shelf.replace(t, [shelf.neighbor]);
            expect(original.attached, isFalse);
          }
          await shelf.replace(t, [unrelated, shelf.neighbor]);
          final replacement = shelf.render(t, unrelated.title);
          expect(replacement.opacity, 1);

          await shelf.back(t);
          _expectCenteredReturn(t);
          expect(_lift, findsNothing);
          expect(replacement.opacity, 1);
          await t.pumpAndSettle();
          expect(find.byKey(_destination), findsNothing);
          expect(replacement.opacity, 1);
        },
      );
    }
  }

  testWidgets('a blank URL can still use its same mounted Home poster', (
    t,
  ) async {
    final selected = _blankItem('العمل بلا رابط', '');
    final shelf = _Shelf(selected: selected);
    await shelf.mount(t);
    final source = shelf.render(t, selected.title);
    await shelf.enter(t);
    await shelf.replace(t, [selected, _item('new-neighbor')]);
    expect(shelf.render(t, selected.title), same(source));

    await shelf.back(t);
    expect(_clipNow(t), isNotNull);
    expect(source.opacity, 0);
    await t.pumpAndSettle();
    expect(source.opacity, 1);
  });

  testWidgets(
    'a detached blank poster is not recoverable even with the same object',
    (t) async {
      final selected = _blankItem('العمل بلا رابط', '');
      final shelf = _Shelf(selected: selected);
      await shelf.mount(t);
      final original = shelf.render(t, selected.title);
      await shelf.enter(t);
      await shelf.replace(t, [shelf.neighbor]);
      expect(original.attached, isFalse);
      await shelf.replace(t, [selected, shelf.neighbor]);

      final remount = shelf.render(t, selected.title);
      await shelf.back(t);
      _expectCenteredReturn(t);
      expect(remount.opacity, 1);
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'the same mounted blank item cannot migrate to a new shelf scope',
    (t) async {
      final selected = _blankItem('العمل بلا رابط', '');
      final shelf = _Shelf(selected: selected);
      await shelf.mount(t);
      await shelf.enter(t);
      shelf.binding.value = (
        identity: 'new section',
        category: ViewAllCategory.providerContent,
      );
      await t.pumpAndSettle();

      final replacement = shelf.render(t, selected.title);
      await shelf.back(t);
      _expectCenteredReturn(t);
      expect(replacement.opacity, 1);
      await t.pumpAndSettle();
    },
  );

  testWidgets('Back lands on the remounted work in its original Home shelf', (
    t,
  ) async {
    final shelf = _Shelf();
    await shelf.mount(t);
    final original = shelf.render(t, shelf.selected.title);
    final oldRect = t.getRect(shelf.source(shelf.selected.title));
    final duplicate = shelf.render(t, shelf.selected.title, shelf: _otherShelf);
    await shelf.enter(t);

    await shelf.replace(t, [shelf.neighbor]);
    expect(original.attached, isFalse);
    final updated = _item(
      'selected',
      title: 'العمل بعد التحديث',
      episode: 'الحلقة 12',
    );
    await shelf.replace(t, [shelf.neighbor, updated]);
    expect(
      t.widget<MultimediaCard>(shelf.card(updated.title)).episodeBadge,
      'الحلقة 12',
    );
    final replacement = shelf.render(t, updated.title);
    final target = t.getRect(shelf.source(updated.title));
    expect(replacement, isNot(same(original)));
    expect(replacement.opacity, 1);
    expect(target.left, isNot(closeTo(oldRect.left, 1)));

    await shelf.back(t, elapsed: FlightSamples.backHalf);
    final halfway = Rect.lerp(target, Offset.zero & _screen, .5)!;
    final moving = _clipNow(t)?.outerRect;
    expect(moving, isNotNull, reason: 'the same shelf still owns this work');
    expect(moving!.left, closeTo(halfway.left, .2));
    expect(moving.top, closeTo(halfway.top, .2));
    expect(replacement.opacity, 0);
    expect(duplicate.opacity, 1);
    // Also retain the mid-flight check and pre-landing sample.
    await t.pump(const Duration(milliseconds: 125) - FlightSamples.backHalf);
    expect(
      (_clipNow(t)!.outerRect.center - target.center).distance,
      lessThan((halfway.center - target.center).distance),
    );
    expect(replacement.opacity, 0);
    expect(duplicate.opacity, 1);
    await t.pump(const Duration(milliseconds: 269));
    expect(_lift, findsOneWidget);
    final spot = target.center + const Offset(0, -30);
    final beforeLanding = await _pixel(t, spot);
    await t.pump(const Duration(milliseconds: 16));
    final landed = await _pixel(t, spot);
    expect(landed, beforeLanding, reason: 'no blank frame at the handoff');
    expect(find.byKey(_destination), findsNothing);
    expect(replacement.opacity, 1);
    expect(duplicate.opacity, 1);
    expect(t.getRect(shelf.source(updated.title)), target);
    expect(t.takeException(), isNull);
  });

  testWidgets('updated local metadata alone preserves the mounted source', (
    t,
  ) async {
    final shelf = _Shelf();
    await shelf.mount(t);
    final old = shelf.render(t, shelf.selected.title);
    await shelf.enter(t);
    final updated = _item('selected', title: 'عنوان منقح', episode: 'الحلقة 8');
    await shelf.replace(t, [updated, shelf.neighbor]);
    expect(shelf.render(t, updated.title), same(old));
    expect(
      t.widget<MultimediaCard>(shelf.card(updated.title)).episodeBadge,
      'الحلقة 8',
    );
    await shelf.back(t);
    expect(_clipNow(t), isNotNull);
    expect(old.opacity, 0);
    await t.pumpAndSettle();
    expect(old.opacity, 1);
  });

  testWidgets('a long Home shelf does not inventory cards between launches', (
    t,
  ) async {
    final shelf = _Shelf();
    final catalog = _CountedCatalog([
      shelf.selected,
      for (var i = 0; i < 5000; i++) _item('counted-$i'),
    ]);
    shelf.items.value = catalog;
    await shelf.mount(t);
    expect(catalog.iterations, 0);
    expect(catalog.reads, lessThan(32), reason: 'only the mounted viewport');
    final mountedReads = catalog.reads;
    await shelf.enter(t);
    expect(catalog.iterations, 1);
    final launchReads = catalog.reads - mountedReads;
    expect(launchReads, catalog.length);
    await shelf.back(t);
    await t.pumpAndSettle();
    expect(catalog.iterations, 1);
    debugPrint(
      'HOME_FLIGHT_INVENTORY length=${catalog.length} '
      'idle=$mountedReads launch=$launchReads',
    );
  });

  testWidgets('a copy in another shelf is never taken after removal', (
    t,
  ) async {
    final shelf = _Shelf();
    await shelf.mount(t);
    await shelf.enter(t);
    await shelf.replace(t, [shelf.neighbor]);
    final other = shelf.render(t, shelf.selected.title, shelf: _otherShelf);
    await shelf.back(t);
    _expectCenteredReturn(t);
    expect(_lift, findsNothing);
    expect(other.opacity, 1);
    await t.pumpAndSettle();
    expect(find.byKey(_destination), findsNothing);
    expect(other.opacity, 1);
  });

  testWidgets('an offscreen duplicate inside the source shelf is ambiguous', (
    t,
  ) async {
    final shelf = _Shelf();
    await shelf.mount(t);
    await shelf.enter(t);
    await shelf.replace(t, [shelf.neighbor]);
    final first = _item('selected', title: 'نسخة قريبة');
    final second = _item('selected', title: 'نسخة بعيدة');
    await shelf.replace(t, [
      first,
      for (var i = 1; i < 20; ++i) _item('filler-$i'),
      second,
    ]);
    expect(shelf.source(second.title), findsNothing);
    final mountedCandidate = shelf.render(t, first.title);
    await shelf.back(t);
    _expectCenteredReturn(t);
    expect(_lift, findsNothing);
    expect(mountedCandidate.opacity, 1);
    await t.pumpAndSettle();
    expect(mountedCandidate.opacity, 1);
  });

  testWidgets('a source already ambiguous at launch cannot claim a survivor', (
    t,
  ) async {
    final shelf = _Shelf();
    final offscreen = _item('selected', title: 'نسخة بعيدة عند الفتح');
    shelf.items.value = [
      shelf.selected,
      for (var i = 1; i < 20; ++i) _item('launch-filler-$i'),
      offscreen,
    ];
    await shelf.mount(t);
    expect(shelf.source(offscreen.title), findsNothing);
    await shelf.enter(t);
    await shelf.replace(t, [shelf.neighbor]);
    await shelf.replace(t, [shelf.selected]);
    final survivor = shelf.render(t, shelf.selected.title);
    await shelf.back(t);
    _expectCenteredReturn(t);
    expect(survivor.opacity, 1);
    await t.pumpAndSettle();
  });

  testWidgets('a recreated shelf with the same key is not the old shelf', (
    t,
  ) async {
    final shelf = _Shelf();
    await shelf.mount(t);
    final old = shelf.render(t, shelf.selected.title);
    await shelf.enter(t);
    await shelf.replace(t, null);
    expect(old.attached, isFalse);
    await shelf.replace(t, [shelf.selected, shelf.neighbor]);
    final recreated = shelf.render(t, shelf.selected.title);
    await shelf.back(t);
    _expectCenteredReturn(t);
    expect(recreated.opacity, 1);
    await t.pumpAndSettle();
    expect(recreated.opacity, 1);
  });

  for (final (aspect, next) in <(String, _ShelfBinding)>[
    (
      'provenance',
      (
        identity: 'different section',
        category: ViewAllCategory.providerContent,
      ),
    ),
    ('category', (identity: _homeShelf, category: ViewAllCategory.trending)),
  ]) {
    testWidgets('a keyless shelf cannot borrow across in-place $aspect reuse', (
      t,
    ) async {
      final shelf = _Shelf();
      await shelf.mount(t);
      final sourceShelf = find.descendant(
        of: find.byKey(_homeShelf, skipOffstage: false),
        matching: find.byType(MediaHorizontalList, skipOffstage: false),
        skipOffstage: false,
      );
      final state = t.state(sourceShelf);
      final source = shelf.render(t, shelf.selected.title);
      await shelf.enter(t);
      shelf.binding.value = next;
      await t.pumpAndSettle();
      expect(t.state(sourceShelf), same(state));
      expect(shelf.render(t, shelf.selected.title), same(source));
      expect(source.attached, isTrue);
      await shelf.back(t);
      _expectCenteredReturn(t);
      expect(source.opacity, 1);
      expect(_lift, findsNothing);
      await t.pumpAndSettle();
    });
  }

  testWidgets('a shelf without explicit provenance cannot reacquire a card', (
    t,
  ) async {
    final shelf = _Shelf();
    shelf.binding.value = (
      identity: null,
      category: ViewAllCategory.providerContent,
    );
    await shelf.mount(t);
    await shelf.enter(t);
    await shelf.replace(t, [shelf.neighbor]);
    await shelf.replace(t, [shelf.selected]);
    final remount = shelf.render(t, shelf.selected.title);
    await shelf.back(t);
    _expectCenteredReturn(t);
    expect(remount.opacity, 1);
    await t.pumpAndSettle();
  });

  testWidgets(
    'after cancelling a centred return, the next Back can land on its card',
    (t) async {
      final shelf = _Shelf();
      await shelf.mount(t);
      await shelf.enter(t);
      await shelf.replace(t, [shelf.neighbor]);

      final route = ModalRoute.of(t.element(find.byKey(_destination)))!;
      final gesture = await t.startGesture(const Offset(1, 410));
      await gesture.moveBy(
        const Offset(44, 0),
        timeStamp: const Duration(milliseconds: 140),
      );
      await t.pump(const Duration(milliseconds: 140));
      await gesture.moveBy(
        const Offset(42, 0),
        timeStamp: const Duration(milliseconds: 280),
      );
      await t.pump(const Duration(milliseconds: 140));
      expect(route.popGestureInProgress, isTrue);
      expect(_clipNow(t), isNotNull);
      expect(_lift, findsNothing);

      shelf.items.value = [shelf.neighbor, shelf.selected];
      await t.pump(const Duration(milliseconds: 60));
      final remount = shelf.render(t, shelf.selected.title);
      expect(remount.opacity, 1, reason: 'this gesture cannot adopt it');
      await gesture.cancel(timeStamp: const Duration(milliseconds: 340));
      await t.pumpAndSettle();
      expect(find.byKey(_destination), findsOneWidget);
      expect(remount.opacity, 1);
      expect(_clipNow(t), isNull);

      final target = t.getRect(shelf.source(shelf.selected.title));
      await shelf.back(t);
      expect(remount.opacity, 0, reason: 'new Back remeasures the source');
      await t.pump(const Duration(milliseconds: 240));
      final landing = _clipNow(t)!.outerRect;
      expect((landing.center - target.center).distance, lessThan(1));
      await t.pumpAndSettle();
      expect(remount.opacity, 1);
      expect(find.byKey(_destination), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a cancelled Back gesture restores the remounted card for the next Back',
    (t) async {
      final shelf = _Shelf();
      await shelf.mount(t);
      await shelf.enter(t);
      await shelf.replace(t, [shelf.neighbor]);
      await shelf.replace(t, [shelf.neighbor, shelf.selected]);
      final replacement = shelf.render(t, shelf.selected.title);

      final route = ModalRoute.of(t.element(find.byKey(_destination)))!;
      final gesture = await t.startGesture(const Offset(1, 410));
      await gesture.moveBy(
        const Offset(44, 0),
        timeStamp: const Duration(milliseconds: 140),
      );
      await t.pump(const Duration(milliseconds: 140));
      await gesture.moveBy(
        const Offset(42, 0),
        timeStamp: const Duration(milliseconds: 280),
      );
      await t.pump(const Duration(milliseconds: 140));
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(.5, 1));
      expect(_clipNow(t), isNotNull);
      expect(replacement.opacity, 0);
      // The native recognizer can end an accepted pointer cancellation with
      // its last velocity. Stop moving first to test the cancelled return.
      await t.pump(const Duration(milliseconds: 60));
      await gesture.cancel(timeStamp: const Duration(milliseconds: 340));
      await t.pumpAndSettle();
      expect(find.byKey(_destination), findsOneWidget);
      expect(replacement.opacity, 1);
      await shelf.replace(t, [shelf.neighbor]);
      expect(replacement.attached, isFalse);
      await shelf.replace(t, [shelf.neighbor, shelf.selected]);
      final nextSource = shelf.render(t, shelf.selected.title);
      expect(nextSource, isNot(same(replacement)));
      await shelf.back(t);
      expect(_clipNow(t), isNotNull);
      expect(nextSource.opacity, 0);
      await t.pumpAndSettle();
      expect(find.byKey(_destination), findsNothing);
      expect(nextSource.opacity, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
