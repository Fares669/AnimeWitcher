import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_zoom_surface.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_navigation_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _current = MangaChapter(
  id: '1',
  mangaId: 'm',
  url: '/1',
  name: 'الفصل الأول',
);
const _next = MangaChapter(
  id: '2',
  mangaId: 'm',
  url: '/2',
  name: 'الفصل الثاني',
);

Widget _app(Widget body, TextDirection locale) => MaterialApp(
  home: Directionality(
    textDirection: locale,
    child: Scaffold(body: body),
  ),
);

void main() {
  testWidgets('panning beyond zoomed content follows the actual scroll axis', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(200, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final reversed in [false, true]) {
      final controller = ScrollController(initialScrollOffset: 300);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Center(
            child: SizedBox(
              width: 200,
              height: 200,
              child: MangaContinuousZoomSurface(
                key: ValueKey(reversed),
                scrollController: controller,
                scrollDirection: Axis.horizontal,
                settings: const MangaReaderSettings(),
                child: ListView.builder(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  reverse: reversed,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: 6,
                  itemExtent: 200,
                  itemBuilder: (_, i) =>
                      ColoredBox(color: Colors.black, child: Text('$i')),
                ),
              ),
            ),
          ),
          TextDirection.ltr,
        ),
      );
      final center = tester.getCenter(find.byType(MangaContinuousZoomSurface));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      final transform = tester.widget<Transform>(
        find
            .descendant(
              of: find.byType(MangaContinuousZoomSurface),
              matching: find.byType(Transform),
            )
            .first,
      );
      expect(transform.transform.getMaxScaleOnAxis(), greaterThan(1));
      final before = controller.offset;
      // Real drag after zooming, far enough beyond the content edge to
      // hand over the excess movement to the underlying list.
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 7; i++) {
        await gesture.moveBy(Offset(reversed ? 50 : -50, 0));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(before));
    }
  });

  testWidgets(
    'chapter arrow points from completed to next in both interface and reading directions',
    (tester) async {
      for (final locale in TextDirection.values) {
        for (final mode in [
          MangaReaderMode.pagedLtr,
          MangaReaderMode.pagedRtl,
        ]) {
          var continued = false;
          await tester.pumpWidget(
            _app(
              MangaReaderChapterTransitionPage(
                mangaName: 'مانجا',
                currentChapter: _current,
                nextChapter: _next,
                readerMode: mode,
                onContinue: () => continued = true,
              ),
              locale,
            ),
          );
          final start = tester.getCenter(find.text(_current.name)).dx;
          final end = tester.getCenter(find.text(_next.name)).dx;
          final arrow = tester
              .getCenter(
                find.byIcon(
                  mode.isRtl
                      ? Icons.keyboard_arrow_left
                      : Icons.keyboard_arrow_right,
                ),
              )
              .dx;
          expect(
            mode.isRtl
                ? end < arrow && arrow < start
                : start < arrow && arrow < end,
            isTrue,
          );
          await tester.tap(find.text(_next.name));
          expect(continued, isTrue);
        }
      }
    },
  );

  testWidgets(
    'guides mark the same physical horizontal zones as reader taps, irrespective of interface locale',
    (tester) async {
      for (final locale in TextDirection.values) {
        for (final layout in [1, 2, 3, 4]) {
          for (final rtl in [false, true]) {
            for (final inversion in [0, 1, 2, 3]) {
              final widget = MangaReaderNavigationOverlay(
                navigationLayout: layout,
                tappingInversion: inversion,
                isRtl: rtl,
                onClose: () {},
              );
              await tester.pumpWidget(_app(widget, locale));
              final next = tester.getCenter(find.text('التالي'));
              final previous = tester.getCenter(find.text('السابق'));
              final nextOnLeft = rtl != (inversion == 1 || inversion == 3);
              expect(
                next.dx < previous.dx,
                nextOnLeft,
                reason:
                    'locale=$locale, layout=$layout, rtl=$rtl, inversion=$inversion',
              );
              if (layout == 1) expect(next.dy < previous.dy, nextOnLeft);
            }
          }
        }
      }
    },
  );
}
