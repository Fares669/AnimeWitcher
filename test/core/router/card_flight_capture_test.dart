import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _viewport = Size(390, 844);
const _canvas = ValueKey('card-flight-capture');
const _source = ValueKey('comparison-card');
const _details = ValueKey('comparison-details');
const _frameTime = Duration(microseconds: 33333);
const _accent = Color(0xffffb857);
const _ink = Color(0xff131720);

void main() {
  final path = Platform.environment['AW_CARD_FLIGHT_CAPTURE_DIR'];
  if (path != null) {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() async {
      final font = FontLoader(AppTheme.appFontFamily);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        font.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await font.load();
    });
  }

  testWidgets('capture the real CardFlight route on a fixed Arabic fixture', (
    tester,
  ) async {
    final directory = Directory(path!)..createSync(recursive: true);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = _viewport;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createDarkTheme(null),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: false,
            textScaler: TextScaler.noScaling,
          ),
          child: RepaintBoundary(key: _canvas, child: child!),
        ),
        home: const _Shelf(),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      Directionality.of(tester.element(find.byKey(_source))),
      TextDirection.rtl,
    );

    final phases = <({int frame, String label})>[];
    var frame = 0;
    void mark(String label) => phases.add((frame: frame, label: label));
    Duration timestamp() => _frameTime * (frame + 1);

    Future<void> record(int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(_frameTime);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_canvas),
        );
        final output = File(
          '${directory.path}/frame_${frame.toString().padLeft(4, '0')}.png',
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await output.writeAsBytes(
              png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
            );
          } finally {
            image.dispose();
          }
        });
        frame++;
      }
    }

    Future<void> swipe({required bool commit}) async {
      mark('open');
      await tester.tap(find.byKey(_source));
      await record(19);
      final route = ModalRoute.of(tester.element(find.byKey(_details)))!;
      expect(route.animation!.isCompleted, isTrue);

      final drag = await tester.createGesture();
      await drag.down(const Offset(1, 390), timeStamp: timestamp());
      mark('drag');
      for (final dx in [28.0, ...List.filled(9, 36.0), 36.0]) {
        await drag.moveBy(Offset(dx, 0), timeStamp: timestamp());
        await record(1);
      }
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(0, .2));
      mark('hold');
      await record(10);
      mark('up');
      for (var i = 0; i < 12; i++) {
        await drag.moveBy(const Offset(0, -30), timeStamp: timestamp());
        await record(1);
      }
      await record(8);
      mark('down');
      for (var i = 0; i < 15; i++) {
        await drag.moveBy(const Offset(0, 34), timeStamp: timestamp());
        await record(1);
      }
      mark('hold');
      await record(12);
      if (!commit) {
        mark('retract');
        for (var i = 0; i < 8; i++) {
          await drag.moveBy(const Offset(-37.5, 0), timeStamp: timestamp());
          await record(1);
        }
        expect(route.animation!.value, inExclusiveRange(.5, 1));
      }
      mark(commit ? 'commit' : 'cancel');
      await drag.up(timeStamp: timestamp());
      await tester.pump();
      expect(route.isCurrent, !commit);
      await record(22);
      await tester.pumpAndSettle();
      expect(find.byKey(_details), commit ? findsNothing : findsOneWidget);
      mark(commit ? 'landed' : 'restored');
      await record(12);
    }

    mark('start');
    await record(12);
    await swipe(commit: true);
    await swipe(commit: false);

    File('${directory.path}/capture.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'width': _viewport.width.toInt(),
        'height': _viewport.height.toInt(),
        'fps': 30,
        'frames': frame,
        'platformBehavior': 'Flutter TargetPlatform.iOS',
        'renderer': 'Linux Flutter widget tester (not iOS hardware)',
        'locale': 'ar',
        'dpr': 1,
        'textScale': 1,
        'phases': phases
            .map((phase) => {'frame': phase.frame, 'label': phase.label})
            .toList(),
      }),
    );
  }, skip: path == null, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

class _Shelf extends StatelessWidget {
  const _Shelf();

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _ink,
    body: Padding(
      padding: const EdgeInsets.fromLTRB(16, 56, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'AnimeWitcher',
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.right,
            style: TextStyle(color: _accent, fontSize: 24, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 56),
          const Text(
            'حلقات جديدة',
            style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Row(
            textDirection: TextDirection.ltr,
            children: [
              CardsWrapper(
                key: _source,
                onTap: () => Navigator.of(context).push(
                  CardFlight.route<void>(builder: (_) => const _Details()),
                ),
                child: const _Poster('رحلة الليل', Color(0xff514896)),
              ),
              const SizedBox(width: 12),
              const _Poster('فوق الغيم', Color(0xff236d75)),
              const SizedBox(width: 12),
              const _Poster('الممر', Color(0xff823750)),
            ],
          ),
          const SizedBox(height: 64),
          const Text('المواسم', style: TextStyle(color: Colors.white, fontSize: 20)),
          const SizedBox(height: 12),
          const Row(
            textDirection: TextDirection.ltr,
            children: [
              _Poster('السماء', Color(0xff2d5279)),
              SizedBox(width: 12),
              _Poster('الرحيل', Color(0xff825534)),
              SizedBox(width: 12),
              _Poster('المدار', Color(0xff506c51)),
            ],
          ),
        ],
      ),
    ),
  );
}

class _Poster extends StatelessWidget {
  const _Poster(this.title, this.color);
  final String title;
  final Color color;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: SizedBox(
      width: 110,
      height: 174,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(painter: _Illustration(color)),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(
                title,
                textDirection: TextDirection.rtl,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Details extends StatelessWidget {
  const _Details();

  @override
  Widget build(BuildContext context) => Scaffold(
    key: _details,
    backgroundColor: _ink,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(
          height: 350,
          child: CustomPaint(painter: _Illustration(Color(0xff514896))),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('رحلة الليل', style: TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700)),
              SizedBox(height: 7),
              Text('2026  •  مغامرة  •  12 حلقة', style: TextStyle(color: Color(0xffbbb7d0), fontSize: 14)),
              SizedBox(height: 24),
              DecoratedBox(
                decoration: BoxDecoration(color: _accent, borderRadius: BorderRadius.all(Radius.circular(12))),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 24, vertical: 13),
                  child: Text('أكمل الحلقة 3', style: TextStyle(color: _ink, fontSize: 16, fontWeight: FontWeight.w700)),
                ),
              ),
              SizedBox(height: 31),
              Text('الحلقات', style: TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w700)),
              SizedBox(height: 12),
              Text('03    الرحلة تبدأ', style: TextStyle(color: Colors.white, fontSize: 16)),
              SizedBox(height: 14),
              Text('04    ضوء بعيد', style: TextStyle(color: Colors.white, fontSize: 16)),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Illustration extends CustomPainter {
  const _Illustration(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [color, _ink],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, paint);
    paint
      ..shader = null
      ..color = const Color(0xffffd797);
    canvas.drawCircle(Offset(size.width * .65, size.height * .32), size.shortestSide * .19, paint);
    paint.color = const Color(0xff292139);
    final ridge = Path()
      ..moveTo(0, size.height * .77)
      ..lineTo(size.width * .34, size.height * .45)
      ..lineTo(size.width * .61, size.height * .70)
      ..lineTo(size.width * .86, size.height * .53)
      ..lineTo(size.width, size.height * .73)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(ridge, paint);
  }

  @override
  bool shouldRepaint(_Illustration oldDelegate) => color != oldDelegate.color;
}
