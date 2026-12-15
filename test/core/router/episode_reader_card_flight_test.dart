import 'dart:async';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderOpacity;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../support/card_flight_samples.dart';

// Keep the production typed push and page builder, never start a renderer.
class _Video extends PlayerRoute {
  const _Video({required super.$extra});

  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const Text('video');
}

class _Reader extends MangaReaderRoute {
  const _Reader({required super.$extra});

  @override
  Widget build(BuildContext context, GoRouterState state) =>
      const Text('reader');
}

void main() {
  for (final reader in [false, true]) {
    final path = reader ? '/manga-reader' : '/player';
    testWidgets(
      'card motion: typed async $path push owns only its tapped origin',
      (tester) async {
        final item = MultimediaItem(
          title: 'Series',
          url: 'show',
          posterUrl: '',
        );
        const chapter = MangaChapter(
          id: 'five',
          mangaId: 'book',
          url: 'fixture-chapter',
          name: 'Chapter 5',
          number: 5,
        );
        final local = MangaReaderRouteExtra(
          manga: item,
          chapter: chapter,
          chapters: const [chapter],
          localChapterDirectory: 'saved-chapter',
        );
        final video = PlayerRouteExtra(
          item: item,
          episode: Episode(name: 'Episode 5', url: 'show|5', episode: 5),
          videoUrl: 'fixture-video',
          progressUrl: 'show|5',
          sourceResolution: Future.value(const []),
          autoSelectEpisodeSource: true,
        );
        const key = ValueKey('tapped-row');
        final ready = Completer<void>();
        Future<void> launch(BuildContext context) async {
          await ready.future;
          if (!context.mounted) return;
          if (reader) {
            await MangaReaderRoute($extra: local).push<void>(context);
          } else {
            await PlayerRoute($extra: video).push<void>(context);
          }
        }

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              pageBuilder: (context, state) => MaterialPage<void>(
                key: state.pageKey,
                child: Scaffold(
                  body: Center(
                    child: reader
                        ? MangaChapterRow(
                            key: key,
                            chapter: chapter,
                            onTap: () => launch(context),
                          )
                        : buildDetailsHeroPrimaryPill(
                            materialKey: key,
                            label: 'Play',
                            background: Colors.indigo,
                            onTap: () => launch(context),
                            child: const Text('Play'),
                          ),
                  ),
                ),
              ),
            ),
            GoRoute(
              path: path,
              pageBuilder: (context, state) {
                if (reader) {
                  final extra = state.extra! as MangaReaderRouteExtra;
                  expect(extra.chapters, same(local.chapters));
                  expect(extra.chapter, same(chapter));
                  expect(
                    extra.localChapterDirectory,
                    local.localChapterDirectory,
                  );
                  return _Reader($extra: extra).buildPage(context, state);
                }
                final extra = state.extra! as PlayerRouteExtra;
                expect(extra.episode, same(video.episode));
                expect(extra.progressUrl, video.progressUrl);
                expect(extra.sourceResolution, same(video.sourceResolution));
                expect(extra.autoSelectEpisodeSource, isTrue);
                return _Video($extra: extra).buildPage(context, state);
              },
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();
        final source = find.byKey(key);
        final origin = tester.getRect(source);
        double sourceOpacity() => tester
            .renderObject<RenderOpacity>(find.byType(CardFlightSource))
            .opacity;
        await tester.tap(source);
        await tester.pump();
        // The pending resolution is scoped to its own async launch.
        expect(CardFlight.take(), isNull);
        expect(sourceOpacity(), 1);
        ready.complete();
        await tester.idle();
        await tester.pump();
        await tester.pump();
        final frame = find.byKey(const ValueKey('card-flight-clip'));
        final clip = tester.widget<ClipRRect>(frame);
        expect(clip.clipper!.getClip(tester.getSize(frame)).outerRect, origin);
        await tester.pump(FlightSamples.openBlend);
        final lift = find.byKey(const ValueKey('card-flight-lift'));
        expect(lift, findsOneWidget);
        final blend = tester
            .widget<ClipRRect>(frame)
            .clipper!
            .getClip(tester.getSize(frame));
        expect(sourceOpacity(), 0);
        await tester.pump(FlightSamples.openHalf - FlightSamples.openBlend);
        expect(lift, findsNothing);
        expect(sourceOpacity(), 0);
        await tester.pumpAndSettle();
        expect(find.text(reader ? 'reader' : 'video'), findsOneWidget);
        final route = ModalRoute.of(
          tester.element(find.text(reader ? 'reader' : 'video')),
        )!;
        expect((route.settings as CardFlightPage<void>).detailPage, isFalse);
        router.pop();
        await tester.pump();
        await tester.pump(FlightSamples.backHalf);
        expect(sourceOpacity(), 0);
        expect(lift, findsNothing);
        await tester.pump(FlightSamples.backBlend - FlightSamples.backHalf);
        expect(lift, findsOneWidget);
        final back = tester
            .widget<ClipRRect>(frame)
            .clipper!
            .getClip(tester.getSize(frame));
        expect(
          back.outerRect,
          rectMoreOrLessEquals(blend.outerRect, epsilon: .01),
        );
        expect(back.tlRadiusX, closeTo(blend.tlRadiusX, .001));
        await tester.pumpAndSettle();
        expect(tester.getRect(source), origin);
        expect(lift, findsNothing);
        expect(sourceOpacity(), 1);

        // Reusing the unmodified extra without a card keeps ordinary navigation.
        unawaited(launch(tester.element(source)));
        await tester.pumpAndSettle();
        expect(find.text(reader ? 'reader' : 'video'), findsOneWidget);
        expect(frame, findsNothing);
      },
    );
  }
}
