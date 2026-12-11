part of 'player_settings_panel_test.dart';

// Exercise the real transport and the gear on compact surfaces, using only
// bundled fonts, a synthetic backdrop and the controlled provider fixture.
class _CompactGear {
  _CompactGear(this.t);

  final WidgetTester t;
  final capture = GlobalKey();
  final resized = <BoxFit>[];
  late _RouteController session;
  final panel = find.byType(PlayerSettingsPanel);

  Finder text(String label) =>
      find.descendant(of: panel, matching: find.text(label));

  Future<void> start({
    Size size = const Size(844, 390),
    double scale = 1,
    StreamResult initial = _RouteController.active,
  }) async {
    session = _RouteController(initial: initial);
    await _openPlayerQuality(
      t,
      session,
      openChoices: false,
      viewport: size,
      onResize: resized.add,
      theme: ThemeData(
        fontFamily: 'PlaybackReadex',
        platform: TargetPlatform.iOS,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xff24354b),
      ),
      overlay: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: RepaintBoundary(key: capture, child: child),
      ),
    );
  }

  Future<void> show(Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
  }

  Future<void> activate(Finder target) async {
    await show(target);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> inventory([List<StreamResult> rows = _inventory]) async {
    session.choices.complete(rows);
    await activate(text('الجودة'));
  }

  Future<void> snapshot(String suffix) async {
    const prefix = String.fromEnvironment('AW_GEAR_OUTPUT');
    if (prefix.isEmpty) return;
    final box = t.renderObject<RenderRepaintBoundary>(find.byKey(capture));
    await t.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$prefix-$suffix.png')
            .writeAsBytes(bytes.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Future<void> finish() async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  }
}

void _registerQualitySurfaces() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader('PlaybackReadex');
    for (final weight in ['Regular', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
    for (final (name, path) in [
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
      (
        'packages/lucide_icons_flutter/Lucide200',
        'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
      ),
    ]) {
      await (FontLoader(name)..addFont(rootBundle.load(path))).load();
    }
  });

  _registerWindowControls();

  testWidgets('P231 Arabic quality summary is readable with 200 percent text', (
    t,
  ) async {
    final g = _CompactGear(t);
    await g.start(
      scale: 2,
      initial: _RouteController.active.copyWith(
        source: 'الخادم المباشر (عربي مترجم)',
      ),
    );
    final value = g.text('1080p · الخادم المباشر');
    await g.show(value);
    final box = t.renderObject<RenderParagraph>(value);
    debugPrint(
      'P231 summary bounds=${t.getRect(value)} clipped=${box.didExceedMaxLines}',
    );
    await g.snapshot('summary');
    expect(box.didExceedMaxLines, isFalse);
    expect(t.getRect(value).overlaps(t.getRect(g.text('الجودة'))), isFalse);
    await g.finish();
  });

  testWidgets(
    'P232 chosen zoom name remains legible after returning to the gear',
    (t) async {
      final g = _CompactGear(t);
      await g.start(scale: 2.2);
      await g.activate(g.text('الحجم'));
      final zoom = g.text('تغيير الحجم والتركيز');
      await g.activate(zoom);
      expect(g.resized, [BoxFit.cover]);
      await g.show(zoom);
      await g.snapshot('zoom');
      final box = t.renderObject<RenderParagraph>(zoom);
      debugPrint(
        'P232 zoom bounds=${t.getRect(zoom)} clipped=${box.didExceedMaxLines}',
      );
      expect(box.didExceedMaxLines, isFalse);
      await g.finish();
    },
  );

  testWidgets(
    'P233 absent playing metadata has a meaningful value instead of punctuation',
    (t) async {
      final g = _CompactGear(t);
      await g.start(
        initial: const StreamResult(
          url: 'https://offline.test/anon',
          source: '',
        ),
      );
      expect(g.text('غير معروف'), findsOneWidget);
      expect(g.text('—'), findsNothing);
      await g.finish();
    },
  );

  testWidgets(
    'P234 compact horizontal quality text keeps the resolution first',
    (t) async {
      final g = _CompactGear(t);
      await g.start(size: const Size(844, 390));
      final summary = g.text('1080p · PD');
      await g.show(summary);
      expect(
        t.renderObject<RenderParagraph>(summary).textDirection,
        TextDirection.ltr,
      );
      await g.finish();
    },
  );

  testWidgets('P235 audio-edition controls own the full 48-point tap area', (
    t,
  ) async {
    final g = _CompactGear(t);
    await g.start();
    await g.inventory();
    final tab = _filter('mode-dubbed');
    await g.show(tab);
    final rect = t.getRect(tab);
    debugPrint('P235 audio tap area $rect');
    await t.tapAt(Offset(rect.center.dx, rect.center.dy + 23));
    await t.pumpAndSettle();
    expect(g.text('Dub'), findsOneWidget);
    expect(rect.height, greaterThanOrEqualTo(48));
    await g.finish();
  });

  testWidgets('P236 all source languages remain tappable at enlarged text', (
    t,
  ) async {
    final g = _CompactGear(t);
    await g.start(scale: 1.75);
    await g.inventory([
      ..._inventory,
      const StreamResult(url: 'https://offline.test/filter', source: 'Direct'),
    ]);
    await g.activate(_filter('language-unknown'));
    expect(g.text('Direct'), findsOneWidget);
    expect(_filter('mode-dubbed'), findsNothing);
    await g.finish();
  });

  testWidgets(
    'P237 screen readers can close gear without touching the picture',
    (t) async {
      final g = _CompactGear(t);
      await g.start(size: const Size(844, 390));
      final target = find.bySemanticsLabel('إغلاق إعدادات المشغّل');
      expect(target, findsOneWidget);
      final node = t.getSemantics(target);
      expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
      t.semantics.tap(find.semantics.byLabel('إغلاق إعدادات المشغّل'));
      await t.pumpAndSettle();
      expect(g.panel, findsNothing);
      await g.finish();
    },
  );

  testWidgets(
    'P238 screen readers get the quality name, current value and action separately',
    (t) async {
      final g = _CompactGear(t);
      await g.start();
      final label = g.text('الجودة');
      await g.show(label);
      final node = t.getSemantics(label).getSemanticsData();
      expect(node.label, 'الجودة');
      expect(node.value, '1080p · PD');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.hasAction(ui.SemanticsAction.tap), isTrue);
      await g.finish();
    },
  );

  testWidgets('P239 quality sections are accessible headings', (t) async {
    final g = _CompactGear(t);
    await g.start();
    await g.inventory();
    final title = g.text('1080p');
    await g.show(title);
    final node = t.getSemantics(title).getSemanticsData();
    expect(node.flagsCollection.isHeader, isTrue);
    await g.finish();
  });

  testWidgets(
    'P240 focused server announces its resolution and audio context, not a URL',
    (t) async {
      final g = _CompactGear(t);
      await g.start();
      await g.inventory();
      final server = g.text('MF');
      await g.show(server);
      final node = t.getSemantics(server).getSemanticsData();
      expect(
        node.label,
        allOf(
          contains('MF'),
          contains('720p'),
          contains('العربية'),
          contains('ترجمة'),
        ),
      );
      expect(node.label, isNot(contains('offline.test')));
      expect(node.hasAction(ui.SemanticsAction.tap), isTrue);
      await g.finish();
    },
  );

  testWidgets(
    'P241 equally named mirrors get unique visible and spoken ordinals',
    (t) async {
      final g = _CompactGear(t);
      await g.start();
      final second = _RouteController.active.copyWith(
        url: 'https://offline.test/second',
      );
      await g.inventory([_RouteController.active, second]);
      expect(g.text('PD'), findsNWidgets(2));
      await g.snapshot('mirrors');
      expect(g.text('1'), findsOneWidget);
      expect(g.text('2'), findsOneWidget);
      final a = t.getSemantics(g.text('PD').first).getSemanticsData();
      final b = t.getSemantics(g.text('PD').last).getSemanticsData();
      expect(a.label, isNot(b.label));
      await g.activate(g.text('2'));
      expect(g.session.switched, [same(second)]);
      await g.finish();
    },
  );

  testWidgets(
    'P242 nameless providers use numbered source labels, not two dashes',
    (t) async {
      final g = _CompactGear(t);
      await g.start();
      const rows = [
        StreamResult(url: 'https://offline.test/one', source: ''),
        StreamResult(url: 'https://offline.test/two', source: '  '),
      ];
      await g.inventory(rows);
      expect(g.text('المصدر 1'), findsOneWidget);
      expect(g.text('المصدر 2'), findsOneWidget);
      await g.activate(g.text('المصدر 2'));
      expect(g.session.switched, [same(rows[1])]);
      await g.finish();
    },
  );

  testWidgets(
    'P243 whitespace-only playback links do not get fake source buttons',
    (t) async {
      final g = _CompactGear(t);
      await g.start();
      await g.inventory([const StreamResult(url: '   ', source: 'Broken')]);
      expect(g.text('Broken'), findsNothing);
      expect(g.text('لا توجد مصادر أخرى لهذه الحلقة'), findsOneWidget);
      expect(g.session.switched, isEmpty);
      await g.finish();
    },
  );

  testWidgets(
    'P244 a successful empty inventory is announced without showing an error',
    (t) async {
      final g = _CompactGear(t);
      await g.start();
      await g.inventory([]);
      final result = g.text('لا توجد مصادر أخرى لهذه الحلقة');
      await g.show(result);
      expect(
        t.getSemantics(result).getSemanticsData().flagsCollection.isLiveRegion,
        isTrue,
      );
      expect(g.text('إعادة المحاولة'), findsNothing);
      await g.finish();
    },
  );

  testWidgets(
    'P245 error recovery remains reachable on a short surface with large text',
    (t) async {
      final g = _CompactGear(t);
      await g.start(size: const Size(640, 320), scale: 2.35);
      await g.show(g.text('الجودة'));
      await t.tap(g.text('الجودة'));
      await t.pump();
      g.session.choices.completeError(StateError('offline'));
      await t.pumpAndSettle();
      g.session.choices = Completer<List<StreamResult>>()..complete([_mirror]);
      await g.activate(g.text('إعادة المحاولة'));
      await g.activate(g.text('MF'));
      expect(g.session.switched, [same(_mirror)]);
      await g.finish();
    },
  );

  testWidgets(
    'P246 opening quality from the bottom of a scrolled gear keeps Back reachable',
    (t) async {
      final g = _CompactGear(t);
      await g.start(size: const Size(780, 360), scale: 1.75);
      await g.inventory();
      final back = find.descendant(
        of: g.panel,
        matching: find.byIcon(Icons.chevron_left_rounded),
      );
      debugPrint('P246 back top ${t.getTopLeft(back)}');
      await g.snapshot('entry');
      expect(back.hitTestable(), findsOneWidget);
      await t.tap(back);
      await t.pumpAndSettle();
      expect(g.text('الجودة').hitTestable(), findsOneWidget);
      await g.finish();
    },
  );
}
