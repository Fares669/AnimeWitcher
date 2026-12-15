part of 'player_episode_drawer_focus_test.dart';

// Use the actual player drawer over a synthetic solid backdrop in Flutter.
// Capture is opt-in; routine tests never create files.
void _registerDrawerSurface() {
  const title = 'ضوء القمر';
  const next = 'المفاجأة الأخيرة في المدينة';
  const third = 'Midnight? (Part II)';
  const font = 'EpisodeReadex';
  const output = String.fromEnvironment('AW_DRAWER_OUTPUT');

  for (final (code, scenario) in [
    ('P120', 'outside tap has enough room on a portrait phone'),
    ('P121', 'a phone with enlarged type keeps the complete episode title'),
    (
      'P122',
      'a split pane keeps both artwork and the separate action in bounds',
    ),
    ('P123', 'reduced motion also disables row highlight animations'),
    ('P124', 'a dark application accent must not hide the current title'),
    ('P125', 'the secondary title stays legible over a white player backdrop'),
    ('P126', 'Latin title punctuation follows the title inside the RTL menu'),
    ('P127', 'Arabic title direction survives a Latin adjacent episode'),
    ('P128', 'the title is not announced twice by one episode action'),
    ('P129', 'watched text stays within a thumbnail at large type'),
    ('P130', 'the watched label contrasts with a bright accent'),
    ('P131', 'the drawer heading fits at 275 percent in a split pane'),
    ('P132', 'an empty catalogue has a labeled live response'),
    ('P133', 'the empty message can be read in a low-height player'),
    ('P134', 'the current episode jump remains a full desktop touch target'),
    ('P135', 'a light theme still exposes the save glyph over glass'),
  ]) {
    testWidgets('$code $scenario', (t) async {
      final scale = switch (code) {
        'P121' => 1.85,
        'P129' || 'P131' || 'P133' => 2.75,
        _ => 1.0,
      };
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      if (code == 'P123') {
        t.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      }
      final size = switch (code) {
        'P120' || 'P121' => const Size(320, 620),
        'P122' => const Size(208, 530),
        'P131' => const Size(256, 530),
        'P133' => const Size(352, 166),
        _ => const Size(760, 420),
      };
      final empty = code == 'P132' || code == 'P133';
      final long = code == 'P134';
      final watched = code == 'P129' || code == 'P130';
      final episodes = [
        if (!empty)
          for (var i = 0; i < (long ? 80 : 3); i++)
            Episode(
              name: i == 0
                  ? title
                  : i == 1
                  ? next
                  : i == 2
                  ? third
                  : 'Episode title $i',
              url: 'local:episode-${i + 1}',
              episode: i + 1,
              season: 1,
              isFiller: i == 1,
            ),
      ];
      final active = empty ? 'local:none' : episodes[long ? 46 : 0].url;
      final f = _Fixture(t, episodes, activeUrl: active, isTv: false);
      await t.runAsync(() async {
        final fonts = FontLoader(font);
        for (final weight in ['Regular', 'SemiBold', 'Bold']) {
          fonts.addFont(
            rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
          );
        }
        await fonts.load();
        final icons = FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
      });
      await f.mount(
        size: size,
        watched: watched,
        theme: ThemeData(
          fontFamily: font,
          scaffoldBackgroundColor: code == 'P121'
              ? const Color(0xff213446)
              : Colors.white,
          platform: code == 'P134'
              ? TargetPlatform.windows
              : TargetPlatform.iOS,
          visualDensity: code == 'P134'
              ? VisualDensity.compact
              : VisualDensity.standard,
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal).copyWith(
            primary: code == 'P124'
                ? const Color(0xff102018)
                : watched
                ? const Color(0xffffee22)
                : const Color(0xff18b0a5),
          ),
        ),
      );
      final l10n = AppLocalizations.of(
        t.element(find.byType(PlayerEpisodesPanel)),
      )!;
      final heading = find.text(l10n.episodes);
      final panel = find.byType(PlayerEpisodesPanel);
      final box = t.renderObject<RenderRepaintBoundary>(find.byKey(f.paint));
      Future<Color> sample(Offset point) async {
        final value = await t.runAsync(() async {
          final image = await box.toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final i = (point.dy.floor() * image.width + point.dx.floor()) * 4;
            return Color.fromARGB(
              data.getUint8(i + 3),
              data.getUint8(i),
              data.getUint8(i + 1),
              data.getUint8(i + 2),
            );
          } finally {
            image.dispose();
          }
        });
        return value!;
      }

      double contrast(Color ink, Color background) {
        final a = Color.alphaBlend(ink, background).computeLuminance() + .05;
        final b = background.computeLuminance() + .05;
        return a > b ? a / b : b / a;
      }

      if (code == 'P121' && output.isNotEmpty) {
        await t.runAsync(() async {
          final image = await box.toImage(pixelRatio: 2);
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File('$output-drawer.png')
                .writeAsBytes(data.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      switch (code) {
        case 'P120':
          final drawer = t.getRect(panel);
          debugPrint('P120 gap=${drawer.left}');
          await t.tapAt(const Offset(32, 438));
          await t.pumpAndSettle();
          expect(f.opened, isFalse);
          expect(f.files.probes, 0);
          expect(f.transportTaps, 0);
        case 'P121':
          final paragraph = t.renderObject<RenderParagraph>(find.text(next));
          debugPrint(
            'P121 titleWidth=${paragraph.size.width} truncated=${paragraph.didExceedMaxLines}',
          );
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(find.byTooltip('تنزيل الحلقة').hitTestable(), findsWidgets);
        case 'P122':
          expect(t.takeException(), isNull);
          final download = find.byTooltip('تنزيل الحلقة').first;
          final area = t.getRect(download);
          expect(area.width, greaterThanOrEqualTo(44));
          expect(area.left, greaterThanOrEqualTo(t.getRect(panel).left));
          expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
        case 'P123':
          final rows = find.ancestor(
            of: find.text(next),
            matching: find.byType(AnimatedContainer),
          );
          expect(
            t.widget<AnimatedContainer>(rows.first).duration,
            Duration.zero,
          );
        case 'P124':
        case 'P125':
          final name = find.text(code == 'P124' ? title : next);
          final rect = t.getRect(name);
          final background = await sample(rect.centerLeft - const Offset(3, 0));
          final ratio = contrast(
            t.widget<Text>(name).style!.color!,
            background,
          );
          debugPrint('$code contrast=$ratio background=$background');
          expect(ratio, greaterThanOrEqualTo(4.5));
        case 'P126':
        case 'P127':
          final label = find.text(code == 'P126' ? third : title);
          final text = t.widget<Text>(label);
          expect(
            text.textDirection ?? Directionality.of(t.element(label)),
            code == 'P126' ? TextDirection.ltr : TextDirection.rtl,
          );
          expect(Directionality.of(t.element(heading)), TextDirection.rtl);
        case 'P128':
          final node = t.getSemantics(find.text(title));
          debugPrint('P128 label=${node.label}');
          expect(RegExp(title).allMatches(node.label), hasLength(1));
        case 'P129':
          final label = find.text(l10n.watched.toUpperCase()).first;
          final thumbnail = find
              .ancestor(of: label, matching: find.byType(ClipRRect))
              .first;
          final a = t.getRect(label), b = t.getRect(thumbnail);
          debugPrint('P129 text=$a thumbnail=$b');
          expect(a.right, lessThanOrEqualTo(b.right));
          expect(a.bottom, lessThanOrEqualTo(b.bottom));
        case 'P130':
          final label = find.text(l10n.watched.toUpperCase()).first;
          final mark = find
              .ancestor(of: label, matching: find.byType(Container))
              .first;
          final fill =
              (t.widget<Container>(mark).decoration! as BoxDecoration).color!;
          final ratio = contrast(
            t.widget<Text>(label).style!.color!,
            Color.alphaBlend(fill, Colors.white),
          );
          debugPrint('P130 contrast=$ratio');
          expect(ratio, greaterThanOrEqualTo(4.5));
        case 'P131':
          final text = t.renderObject<RenderParagraph>(heading);
          expect(text.didExceedMaxLines, isFalse);
          expect(t.getRect(heading).right, lessThanOrEqualTo(size.width));
        case 'P132':
          final empty = find.text(l10n.noEpisodesFound);
          expect(
            t
                .getSemantics(empty)
                .getSemanticsData()
                .flagsCollection
                .isLiveRegion,
            isTrue,
          );
        case 'P133':
          final empty = find.text(l10n.noEpisodesFound);
          final viewport = find.ancestor(
            of: empty,
            matching: find.byType(Scrollable),
          );
          expect(viewport, findsWidgets);
          await Scrollable.ensureVisible(t.element(empty), alignment: 1);
          await t.pumpAndSettle();
          expect(t.getRect(empty).bottom, lessThanOrEqualTo(size.height + .01));
        case 'P135':
          final glyph = find.byIcon(Icons.save_alt_rounded).at(1);
          final background = await sample(
            t.getCenter(glyph) - const Offset(16, 0),
          );
          final ratio = contrast(t.widget<Icon>(glyph).color!, background);
          debugPrint('P135 save contrast=$ratio');
          expect(ratio, greaterThanOrEqualTo(3));
        case 'P134':
          final jump = find.byTooltip('انتقل إلى الحلقة الحالية');
          debugPrint('P134 jump=${t.getSize(jump)}');
          expect(t.getSize(jump).shortestSide, greaterThanOrEqualTo(48));
          await t.tap(jump);
          await t.pumpAndSettle();
          expect(f.focusInDrawer, isTrue);
      }
      expect(t.takeException(), isNull);
    });
  }
}
