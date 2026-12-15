import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_metadata_scrim.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/player_ui_fonts.dart';

// Actual paused-player surface. Synthetic frames do not load media or artwork.
class _PauseSurface {
  _PauseSurface(this.t);

  final WidgetTester t;
  final capture = GlobalKey();
  final scrim = find.byType(PlayerMetadataScrim);
  Finder get opacity =>
      find.descendant(of: scrim, matching: find.byType(Opacity)).first;
  Finder get body => find.descendant(
    of: scrim,
    matching: find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).gradient is LinearGradient,
    ),
  );

  static const title = 'موعد مع الغد (2026)';
  static const story =
      'تبدأ رحلة جديدة خلف الجبال. هل يعود المسافر قبل أن يغيب الضوء؟';
  static const genres = ['مغامرات', 'خيال علمي'];
  final reduced = ValueNotifier(false);
  final paused = ValueNotifier(true);
  int taps = 0;
  int requests = 0;

  Future<void> start({
    Size size = const Size(850, 490),
    Size? viewport,
    double scale = 1,
    bool tv = false,
    bool noMotion = false,
    String label = title,
    String? plot = story,
    List<String>? tags = genres,
    int? year = 2026,
    double? score,
    String? logo,
    Episode? episode,
    EdgeInsets safe = EdgeInsets.zero,
    bool white = false,
    bool wait = true,
  }) async {
    await t.binding.setSurfaceSize(size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    addTearDown(paused.dispose);
    addTearDown(reduced.dispose);
    await loadPlayerUiFonts(t);
    reduced.value = noMotion;
    final item = MultimediaItem(
      title: label,
      url: 'local:story',
      posterUrl: '',
      logoUrl: logo,
      description: plot,
      tags: tags,
      year: year,
      score: score,
    );
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'Readex Pro', brightness: Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => RepaintBoundary(
              key: capture,
              child: Center(
                child: SizedBox.fromSize(
                  size: viewport ?? size,
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: ValueListenableBuilder(
                      valueListenable: reduced,
                      builder: (context, reduce, _) => MediaQuery(
                        data: MediaQuery.of(context).copyWith(
                          size: size,
                          disableAnimations: reduce,
                          textScaler: TextScaler.linear(scale),
                          padding: safe,
                          viewPadding: safe,
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => taps++,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: white
                                      ? null
                                      : const LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Color(0xff95cdec),
                                            Color(0xfff5ecd1),
                                            Color(0xff6286a2),
                                          ],
                                        ),
                                  color: white ? Colors.white : null,
                                ),
                              ),
                            ),
                            ValueListenableBuilder(
                              valueListenable: paused,
                              builder: (context, held, _) =>
                                  PlayerMetadataScrim(
                                    item: item,
                                    isPaused: held,
                                    episode: episode,
                                    isSeries: episode != null,
                                    isTv: tv,
                                    onHidePlayerUI: () => requests++,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (wait) {
      await t.pump(const Duration(seconds: 8));
      await t.pumpAndSettle();
    }
  }

  Future<void> snapshot() async {
    const root = String.fromEnvironment('AW_METADATA_OUTPUT');
    if (root.isEmpty) return;
    final box = t.renderObject<RenderRepaintBoundary>(find.byKey(capture));
    await t.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$root-pause.png').writeAsBytes(bytes.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  TextDirection? direction(Finder finder) =>
      t.renderObject<RenderParagraph>(finder).textDirection;

  double contrast(Finder finder) {
    // Worst case: rightmost text pixel over a completely white decoded frame.
    final text = t.widget<Text>(finder);
    final decoration = t.widget<DecoratedBox>(body).decoration as BoxDecoration;
    final g = decoration.gradient! as LinearGradient;
    final rect = t.getRect(body);
    final pos = ((t.getRect(finder).right - rect.left - 1) / rect.width).clamp(
      0.0,
      1.0,
    );
    final stops = g.stops!;
    final right = stops.indexWhere((s) => s >= pos, 1);
    final left = right - 1;
    final shade = Color.lerp(
      g.colors[left],
      g.colors[right],
      (pos - stops[left]) / (stops[right] - stops[left]),
    )!;
    final bg = Color.alphaBlend(shade, Colors.white);
    final ink = Color.alphaBlend(text.style!.color!, bg);
    final ratio =
        (ink.computeLuminance() + 0.05) / (bg.computeLuminance() + 0.05);
    debugPrint('Right-edge contrast at $pos: $ratio');
    return ratio;
  }

  Future<void> finish() async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  }
}

void main() {
  const title = _PauseSurface.title;
  const story = _PauseSurface.story;
  const tags = 'مغامرات، خيال علمي  •  2026';
  group('pause surface', () {
    testWidgets(
      'P275 mixed Arabic title is read from the correct end inside LTR transport',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(scale: 1.35);
        await v.snapshot();
        expect(v.direction(find.text(title)), TextDirection.rtl);
        await v.finish();
      },
    );
    testWidgets('P276 genre punctuation and year follow Arabic reading order', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start();
      expect(find.text(tags), findsOneWidget);
      expect(v.direction(find.text(tags)), TextDirection.rtl);
      await v.finish();
    });
    testWidgets(
      'P277 Arabic episode synopsis keeps its question mark at sentence end',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(label: 'A bright day');
        expect(v.direction(find.text('A bright day')), TextDirection.ltr);
        expect(v.direction(find.text(story)), TextDirection.rtl);
        await v.finish();
      },
    );
    testWidgets('P278 absent release years do not print placeholder zero', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(tags: null, year: 0);
      expect(find.text('0'), findsNothing);
      expect(find.text(title), findsOneWidget);
      await v.finish();
    });
    testWidgets('P279 non-finite ratings are not shown to the viewer', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(tags: null, score: double.infinity);
      expect(find.textContaining('Infinity'), findsNothing);
      expect(find.text('2026'), findsOneWidget);
      await v.finish();
    });
    testWidgets('P280 missing genre fields leave no stray punctuation', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(
        tags: ['  ', '\n', '', ' Drama ', ' ', 'Action '],
        year: null,
      );
      expect(find.text('Drama, Action'), findsOneWidget);
      await v.finish();
    });
    testWidgets('P281 unknown season does not claim season zero', (t) async {
      final v = _PauseSurface(t);
      await v.start(
        tags: null,
        year: null,
        episode: Episode(name: 'Tailwinds', url: 'local:chapter-5', episode: 5),
      );
      expect(find.text('E5'), findsOneWidget);
      await v.finish();
    });
    testWidgets('P282 numbered special retains the original fractional label', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(
        tags: null,
        year: null,
        episode: Episode(
          name: 'Midpoint',
          url: 'local:chapter-6',
          season: 2,
          episode: 6,
          serverNumber: '5.5',
        ),
      );
      expect(find.text('S2:E5.5'), findsOneWidget);
      await v.finish();
    });
    testWidgets('P283 finale flag survives the compact season notation', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(
        tags: null,
        year: null,
        episode: Episode(
          name: 'حلقة 12',
          url: 'local:last-12',
          season: 1,
          episode: 12,
          isFinal: true,
        ),
      );
      expect(find.textContaining('S1:E12'), findsOneWidget);
      expect(find.textContaining('الأخيرة'), findsOneWidget);
      await v.finish();
    });
    testWidgets(
      'P284 episode number is protected from untrusted nonnumeric display metadata',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          tags: null,
          year: null,
          episode: Episode(
            name: 'Road',
            url: 'local:episode-2',
            season: 3,
            episode: 2,
            serverNumber: 'not a number',
          ),
        );
        expect(find.text('S3:E2'), findsOneWidget);
        await v.finish();
      },
    );
    testWidgets(
      'P285 whitespace in title does not consume the first text line',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(label: '   \n$title  ');
        expect(find.text(title), findsOneWidget);
        await v.finish();
      },
    );
    testWidgets(
      'P286 title-only pause card is centered without empty field gutters',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(tags: null, year: null, plot: null);
        final offset =
            t.getCenter(find.text(title)).dy - t.getCenter(v.body).dy;
        debugPrint('P286 offset=$offset');
        expect(offset.abs(), lessThan(.5));
        await v.finish();
      },
    );
    testWidgets(
      'P287 media title omitted by provider leaves no invisible headline',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(label: '', tags: null, year: null);
        expect(
          find.descendant(of: v.scrim, matching: find.byType(Text)),
          findsOneWidget,
        );
        expect(find.text(story), findsOneWidget);
        await v.finish();
      },
    );
    testWidgets(
      'P288 small panel is bounded by the actual parent not desktop screen width',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          size: const Size(1400, 620),
          viewport: const Size(330, 520),
        );
        final rect = t.getRect(v.body);
        debugPrint('P288 overlay=$rect');
        expect(rect.width, lessThanOrEqualTo(330));
        expect(t.getRect(find.text(story)).right, lessThanOrEqualTo(865));
        await v.finish();
      },
    );
    testWidgets(
      'P289 compact desktop keeps every line inside horizontal safe areas',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          size: const Size(305, 620),
          safe: const EdgeInsets.only(left: 36, right: 51),
          plot: '$story $story',
        );
        final rect = t.getRect(find.text('$story $story'));
        debugPrint('P289 story=$rect');
        expect(rect.right, lessThanOrEqualTo(254));
        expect(rect.left, greaterThanOrEqualTo(36));
        await v.finish();
      },
    );
    testWidgets(
      'P290 short desktop at 225 percent shows at least its identity and year',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          size: const Size(480, 224),
          label: 'هواء',
          tags: null,
          scale: 2.25,
        );
        expect(t.takeException(), isNull);
        expect(t.getRect(find.text('هواء')).top, greaterThanOrEqualTo(0));
        expect(t.getRect(find.text('2026')).bottom, lessThanOrEqualTo(224));
        await v.finish();
      },
    );
    testWidgets(
      'P291 low TV picture with safe bands prioritizes the series over plot',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          size: const Size(640, 255),
          tv: true,
          scale: 2,
          safe: const EdgeInsets.symmetric(vertical: 30),
          plot: '$story $story',
        );
        expect(t.takeException(), isNull);
        final rect = t.getRect(find.text(title));
        expect(rect.top, greaterThanOrEqualTo(30));
        expect(rect.bottom, lessThanOrEqualTo(225));
        expect(rect.height, greaterThanOrEqualTo(62));
        await v.finish();
      },
    );
    testWidgets('P292 synopsis remains legible over a completely white frame', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(white: true, plot: '$story $story');
      expect(v.contrast(find.text('$story $story')), greaterThanOrEqualTo(4.5));
      await v.finish();
    });
    testWidgets(
      'P293 rating and season do not fade into the decoded frame at wide TV sizes',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          size: const Size(1600, 800),
          tv: true,
          white: true,
          tags: [
            'Adventure',
            'Fantasy',
            'Slice of Life',
            'Animation',
            'Comedy',
            'Drama',
          ],
          score: 8.7,
          episode: Episode(
            name: 'Field',
            url: 'local:episode-9',
            season: 4,
            episode: 9,
          ),
        );
        expect(
          v.contrast(find.textContaining('S4:E9')),
          greaterThanOrEqualTo(4.5),
        );
        await v.finish();
      },
    );
    testWidgets('P294 title clears large type contrast on a bright scene', (
      t,
    ) async {
      final v = _PauseSurface(t);
      await v.start(white: true, label: '$title $title');
      expect(v.contrast(find.text('$title $title')), greaterThanOrEqualTo(3.0));
      await v.finish();
    });
    testWidgets(
      'P295 reduced motion shows the complete card at the exact idle deadline',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(noMotion: true, wait: false);
        await t.pump(const Duration(milliseconds: 7999));
        expect(v.body, findsNothing);
        await t.pump(const Duration(milliseconds: 1));
        expect(v.requests, 1);
        expect(t.widget<Opacity>(v.opacity).opacity, 1);
        expect(t.getRect(v.body).top, 0);
        await v.finish();
      },
    );
    testWidgets(
      'P296 reduced motion does not leave the synopsis painted on resume',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(noMotion: true);
        expect(v.body, findsOneWidget);
        v.paused.value = false;
        await t.pump();
        expect(v.body, findsNothing);
        await v.finish();
      },
    );
    testWidgets(
      'P297 enabling reduced motion mid-slide settles without a second timeout',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(wait: false);
        await t.pump(const Duration(seconds: 8));
        await t.pump(const Duration(milliseconds: 80));
        expect(t.widget<Opacity>(v.opacity).opacity, inExclusiveRange(0, 1));
        v.reduced.value = true;
        await t.pump();
        expect(t.widget<Opacity>(v.opacity).opacity, 1);
        expect(t.getRect(v.body).top, 0);
        expect(v.requests, 1);
        await v.finish();
      },
    );
    testWidgets(
      'P298 touching synopsis still reaches the picture to resume playback',
      (t) async {
        final v = _PauseSurface(t);
        await v.start();
        await t.tapAt(t.getCenter(find.text(story)));
        await t.pump();
        expect(v.taps, 1);
        await v.finish();
      },
    );
    testWidgets(
      'P299 a TV rotation never lets prior tall content flow below the frame',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          tv: true,
          size: const Size(450, 790),
          scale: 1.85,
          plot: '$story $story',
        );
        expect(t.takeException(), isNull);
        await t.binding.setSurfaceSize(const Size(790, 240));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(t.getRect(find.text(title)).bottom, lessThanOrEqualTo(240));
        expect(v.requests, 1);
        await v.finish();
      },
    );
    testWidgets(
      'P300 a chapter without other valid labels never exposes an empty card',
      (t) async {
        final v = _PauseSurface(t);
        await v.start(
          label: '',
          plot: null,
          tags: null,
          year: null,
          episode: Episode(name: '', url: 'local:no-label'),
        );
        expect(v.requests, 0);
        expect(
          find.descendant(of: v.scrim, matching: find.byType(Opacity)),
          findsNothing,
        );
        await v.finish();
      },
    );
  });
}
