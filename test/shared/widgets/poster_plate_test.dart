import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/shared/widgets/poster_plate.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a title always gets the same colour, and titles differ', () {
    expect(PosterPlate.hueOf('Frieren'), PosterPlate.hueOf('Frieren'));
    expect(PosterPlate.hueOf('Frieren'), isNot(PosterPlate.hueOf('Naruto')));
    expect(PosterPlate.hueOf(''), 0);
    // A long title wraps the hash rather than overflowing it.
    final long = PosterPlate.hueOf('x' * 5000);
    expect(long, inInclusiveRange(0, 359));
  });

  test('palette selection preserves Harbor signed UTF-16 title hashes', () {
    int harborHue(String title) {
      var hash = 0;
      for (final unit in title.codeUnits) {
        hash = (((hash << 5).toSigned(32)) - hash + unit).toSigned(32);
      }
      return hash.abs() % 360;
    }

    // The base-31 digits of 2^31 generate exactly the minimum signed hash.
    final minHashDigits = <int>[];
    for (var value = 0x80000000; value > 0; value ~/= 31) {
      minHashDigits.add(value % 31);
    }
    final minHash = String.fromCharCodes(minHashDigits.reversed);
    expect(PosterPlate.hueOf(minHash), 0x80000000 % 360);

    for (final title in [
      '',
      'JoJo',
      'Frieren: Beyond Journey’s End',
      'Sousou no Frieren',
      'ون بيس: أرك جزيرة البرمائيين',
      '夏目友人帳 漆',
      'Pokémon',
      'ドラゴンボール 🐉 الموسم الثاني',
      String.fromCharCodes([0, 0xff, 0xd800, 0x42, 0xfffe]),
      minHash,
      'ドラゴンボール 🐉 موسم' * 4096,
      for (var i = 0; i < 128; i++) 'عنوان العمل $i · 葬送のフリーレン',
    ]) {
      expect(PosterPlate.hueOf(title), harborHue(title));
    }
  });

  test('retries wait 1.2 s and double, five times, then rest', () {
    final policy = PosterRetryPolicy.instance;
    expect(policy.delayFor(0), const Duration(milliseconds: 1200));
    expect(policy.delayFor(1), const Duration(milliseconds: 2400));
    expect(policy.delayFor(4), const Duration(milliseconds: 19200));
    expect(policy.delayFor(5), isNull);

    const url = 'https://example.test/poster.jpg';
    final now = DateTime(2026, 10, 2, 12);
    expect(policy.canRetry(url, 0), isTrue);
    policy.cool(url, now);
    expect(policy.isCooling(url, now.add(const Duration(minutes: 9))), isTrue);
    expect(
      policy.isCooling(url, now.add(const Duration(minutes: 11))),
      isFalse,
    );
    policy.clear(url);
  });

  test('poster retry delays can be reused without changing their values', () {
    final policy = PosterRetryPolicy.instance;
    for (var retry = 0; retry < PosterRetryPolicy.limit; retry++) {
      final delay = policy.delayFor(retry);
      expect(delay, Duration(milliseconds: 1200 * (1 << retry)));
      expect(policy.delayFor(retry), same(delay));
    }
    expect(policy.delayFor(PosterRetryPolicy.limit), isNull);
  });

  test(
    'poster cooling history forgets only the oldest URLs under pressure',
    () {
      final policy = PosterRetryPolicy.instance;
      final now = DateTime(2026, 10, 8);
      final urls = List.generate(2048, (i) => 'https://example.test/outage/$i');
      addTearDown(() {
        for (final url in urls) {
          policy.clear(url);
        }
      });
      for (final url in urls) {
        policy.cool(url, now);
      }
      expect(policy.isCooling(urls.first, now), isFalse);
      expect(policy.isCooling(urls.last, now), isTrue);
      expect(
        policy.isCooling(urls.last, now.add(const Duration(minutes: 9))),
        isTrue,
      );
    },
  );

  test(
    'cooling preserves its exact instant boundary through timezone changes',
    () {
      final policy = PosterRetryPolicy.instance;
      const url = 'https://example.test/microseconds-poster.jpg';
      final started = DateTime.utc(2026, 12, 1, 2, 0, 0, 0, 975);
      final deadline = started.add(PosterRetryPolicy.cooldown);
      addTearDown(() => policy.clear(url));
      policy.cool(url, started);
      expect(
        policy.isCooling(
          url,
          deadline.subtract(const Duration(microseconds: 1)).toLocal(),
        ),
        isTrue,
      );
      expect(policy.isCooling(url, deadline.toLocal()), isFalse);
    },
  );

  test('new cooling activity releases unrelated expired URLs', () {
    final policy = PosterRetryPolicy.instance;
    final now = DateTime(2026, 10, 9);
    const expired = 'https://example.test/expired-poster';
    const recent = 'https://example.test/recent-poster';
    addTearDown(() {
      policy.clear(expired);
      policy.clear(recent);
    });
    policy.cool(expired, now);
    policy.cool(recent, now.add(PosterRetryPolicy.cooldown));
    // Ask at the old timestamp to distinguish physical removal from the
    // lookup's original lazy "still stored but expired" behavior.
    expect(policy.isCooling(expired, now), isFalse);
    expect(
      policy.isCooling(recent, now.add(PosterRetryPolicy.cooldown)),
      isTrue,
    );
  });

  testWidgets('the plate fills its card', (tester) async {
    await tester.pumpWidget(
      const Center(
        child: SizedBox(
          width: 120,
          height: 180,
          child: PosterPlate(seed: 'Frieren'),
        ),
      ),
    );
    expect(tester.getSize(find.byType(PosterPlate)), const Size(120, 180));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'moving and resizing a poster plate preserves its raster output',
    (tester) async {
      const seed = 'Frieren at the end of the journey';
      await tester.pumpWidget(
        const Center(
          child: SizedBox(
            width: 80,
            height: 110,
            child: PosterPlate(seed: seed),
          ),
        ),
      );
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(PosterPlate),
          matching: find.byType(DecoratedBox),
        ),
      );
      final painter = box.decoration.createBoxPainter();
      addTearDown(painter.dispose);
      final hue = PosterPlate.hueOf(seed).toDouble();
      Color tone(double h, double s, double l) =>
          HSLColor.fromAHSL(1, h, s, l).toColor();
      final outerHue = (hue + 140) % 360;
      final diagonal = (hue + 60) % 360;
      final inside = tone(hue, .45, .40);
      final outside = tone(outerHue, .40, .27);
      final gradients = [
        LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tone(diagonal, .30, .15), tone(outerHue, .25, .07)],
        ),
        RadialGradient(
          center: const Alignment(.5, .5),
          radius: .8,
          colors: [outside, outside.withAlpha(0)],
        ),
        RadialGradient(
          center: const Alignment(-.5, -.4),
          radius: .8,
          colors: [inside, inside.withAlpha(0)],
        ),
      ];

      Future<Uint8List> raster(Offset offset, Size size, bool reference) async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        if (reference) {
          final rect = offset & size;
          for (final g in gradients) {
            canvas.drawRect(rect, Paint()..shader = g.createShader(rect));
          }
        } else {
          painter.paint(canvas, offset, ImageConfiguration(size: size));
        }
        final pic = recorder.endRecording();
        final image = pic.toImageSync(180, 230);
        pic.dispose();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        } finally {
          image.dispose();
        }
      }

      await tester.runAsync(() async {
        const firstSize = Size(77.0, 115.0);
        for (final (offset, size) in [
          (Offset.zero, firstSize),
          (const Offset(11, 17), firstSize),
          (const Offset(30, 42), firstSize),
          (const Offset(8.5, 23.25), firstSize),
          (const Offset(12.25, 30.75), firstSize),
          (const Offset(13, 30), const Size(88, 123)),
        ]) {
          final actual = await raster(offset, size, false);
          final expected = await raster(offset, size, true);
          expect(
            actual,
            orderedEquals(expected),
            reason: 'poster at $offset, $size',
          );
        }
      });
    },
  );

  testWidgets('visible same-size plates can share native gradient shaders', (
    tester,
  ) async {
    const names = ['Une affiche Alpha 0066', 'ملصق تجريبي 0066'];
    expect(PosterPlate.hueOf(names[0]), isNot(PosterPlate.hueOf(names[1])));
    final boundary = GlobalKey();
    debugPrint('ARTWORK_0066_PLATES_BEGIN');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Center(
            child: Wrap(
              spacing: 2,
              runSpacing: 2,
              children: [
                for (var i = 0; i < 24; i++)
                  SizedBox(
                    width: 83,
                    height: 119,
                    child: PosterPlate(seed: names[i % names.length]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    final layer =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final hash = await tester.runAsync(() async {
      final image = await layer.toImage();
      try {
        return sha256.convert(
          Uint8List.sublistView((await image.toByteData())!),
        );
      } finally {
        image.dispose();
      }
    });
    debugPrint('ARTWORK_0066_PLATES_END');
    expect(find.byType(PosterPlate), findsNWidgets(24));
    debugPrint('ARTWORK_0066_PIXELS $hash');
    expect(tester.takeException(), isNull);
  });

  testWidgets('same hue reuses a single decoration across builds', (
    tester,
  ) async {
    Future<List<Decoration>> pumpPlate(String seed) async {
      await tester.pumpWidget(
        Center(
          child: SizedBox(
            width: 120,
            height: 180,
            child: PosterPlate(seed: seed),
          ),
        ),
      );
      return tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(PosterPlate),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((widget) => widget.decoration)
          .toList();
    }

    final first = await pumpPlate('Frieren');
    expect(first, hasLength(1));
    final repeated = await pumpPlate('Frieren');
    for (var i = 0; i < first.length; i++) {
      expect(repeated[i], same(first[i]));
    }
    final different = await pumpPlate('Naruto');
    expect(different[0], isNot(same(first[0])));
  });
}
