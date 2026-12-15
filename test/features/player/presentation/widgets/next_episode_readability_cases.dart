part of 'player_ui_continuation_prompt_test.dart';

// Keep the same iOS-sized, LTR player with Arabic localization as the
// established entry-point probes. All catalogue and video data is synthetic.
void _registerNextReadability() {
  NextEpisodeOverlay candidate({
    String title = 'هبوب الريح',
    String? series,
    String? name,
    String? plot,
    int? episode = 3,
    int? seconds,
    double? rating,
    bool isFinal = false,
    String? jump,
    VoidCallback? onPlay,
    VoidCallback? onJump,
  }) => NextEpisodeOverlay(
    nextEpisodeTitle: title,
    nextEpisodeNumber: episode,
    nextEpisodeRuntime: seconds,
    nextEpisodeServerName: name,
    nextEpisodeDescription: plot,
    nextEpisodeRating: rating,
    nextEpisodeIsFinal: isFinal,
    nextEpisodeIsFiller: jump != null,
    animeTitle: series,
    skipFillerLabel: jump,
    onSkipFiller: onJump,
    isPlaying: false,
    onPlayNext: onPlay ?? () {},
    onDismiss: () {},
  );

  double ratio(WidgetTester t, String value) {
    final box = find
        .descendant(
          of: find.byType(BackdropFilter),
          matching: find.byType(ColoredBox),
        )
        .first;
    final bg = Color.alphaBlend(t.widget<ColoredBox>(box).color, Colors.white);
    final fg = Color.alphaBlend(
      t.widget<Text>(find.text(value)).style!.color!,
      bg,
    );
    final contrast =
        (fg.computeLuminance() + .05) / (bg.computeLuminance() + .05);
    debugPrint('NEXT_TEXT $value $contrast');
    return contrast;
  }

  testWidgets(
    'P321 a special identified by its Arabic track name never loses its label',
    (t) async {
      await _mount(t, child: candidate(title: 'مترجم', episode: null));
      expect(find.text('مترجم'), findsOneWidget);
    },
  );
  testWidgets(
    'P322 a provider episode label survives missing structured episode metadata',
    (t) async {
      await _mount(
        t,
        child: candidate(title: 'الحلقة ٠٥ والأخيرة', episode: 0),
      );
      expect(find.text('الحلقة ٠٥ والأخيرة'), findsOneWidget);
    },
  );
  testWidgets(
    'P323 creative provider name is not repeated as the secondary title',
    (t) async {
      await _mount(t, child: candidate(name: 'هبوب الريح'));
      expect(find.text('هبوب الريح'), findsOneWidget);
    },
  );
  testWidgets(
    'P324 surrounding line breaks do not consume the creative title budget',
    (t) async {
      await _mount(t, child: candidate(title: ' \n هبوب الريح \n '));
      expect(find.text('هبوب الريح'), findsOneWidget);
    },
  );
  testWidgets('P325 a space-only synopsis cannot occupy the last row', (
    t,
  ) async {
    await _mount(t, child: candidate(plot: ' \n    '));
    expect(find.text(' \n    '), findsNothing);
    expect(find.text('هبوب الريح'), findsOneWidget);
  });
  testWidgets('P326 a non-finite rating cannot break the Up Next action', (
    t,
  ) async {
    var calls = 0;
    await _mount(
      t,
      child: candidate(rating: double.infinity, onPlay: () => calls++),
    );
    expect(t.takeException(), isNull);
    await t.tap(find.text('هبوب الريح'));
    await t.pump();
    expect(calls, 1);
    expect(find.textContaining('Infinity'), findsNothing);
  });
  testWidgets(
    'P327 out-of-range provider scores are not shown as more than ten',
    (t) async {
      await _mount(t, child: candidate(rating: 97));
      expect(find.text('97.0'), findsNothing);
      expect(find.text('/10'), findsNothing);
    },
  );
  testWidgets(
    'P328 valid half-star score stays available as one spoken value',
    (t) async {
      await _mount(t, child: candidate(rating: 9.5));
      expect(find.text('9.5'), findsOneWidget);
      expect(find.byIcon(Icons.star_half_rounded), findsOneWidget);
      expect(find.bySemanticsLabel('التقييم 9.5 من 10'), findsOneWidget);
    },
  );
  testWidgets('P329 a narrow large-type rating does not force overflow', (
    t,
  ) async {
    await _mount(
      t,
      size: const Size(270, 610),
      insets: const EdgeInsets.symmetric(horizontal: 48),
      scale: 3,
      child: candidate(rating: 10),
    );
    expect(t.takeException(), isNull);
    final score = t.getRect(find.text('10.0'));
    expect(score.left, greaterThanOrEqualTo(48));
    expect(score.right, lessThanOrEqualTo(222));
  });
  testWidgets('P330 a poster badge exposes the duration in the app language', (
    t,
  ) async {
    await _mount(t, child: candidate(seconds: 1440));
    expect(find.text('24m'), findsOneWidget);
    expect(find.bySemanticsLabel('المدة: 24 دقيقة'), findsOneWidget);
  });
  testWidgets('P331 an hour-only special does not announce zero minutes', (
    t,
  ) async {
    await _mount(t, child: candidate(seconds: 3600));
    expect(find.textContaining('0m'), findsNothing);
    expect(find.bySemanticsLabel('المدة: ساعة واحدة'), findsOneWidget);
  });
  testWidgets(
    'P332 when there is no poster duration still has an accessible label',
    (t) async {
      await _mount(
        t,
        size: const Size(720, 288),
        scale: 1.6,
        child: candidate(seconds: 5400),
      );
      final runtime = find.text('1h 30m');
      await t.ensureVisible(runtime);
      await t.pumpAndSettle();
      expect(
        find.bySemanticsLabel('المدة: ساعة واحدة و30 دقيقة'),
        findsOneWidget,
      );
    },
  );
  testWidgets('P333 a short clip has no misleading zero-minute badge', (
    t,
  ) async {
    await _mount(t, child: candidate(seconds: 59));
    expect(find.text('0m'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('^المدة:')), findsNothing);
  });
  testWidgets('P334 series name remains readable over white video', (t) async {
    await _mount(t, child: candidate(series: 'السفر إلى القمر'));
    expect(ratio(t, 'السفر إلى القمر'), greaterThanOrEqualTo(4.5));
  });
  testWidgets('P335 chapter synopsis contrast survives a bright scene', (
    t,
  ) async {
    await _mount(t, child: candidate(plot: 'يتغير الطقس قبيل العودة.'));
    expect(ratio(t, 'يتغير الطقس قبيل العودة.'), greaterThanOrEqualTo(4.5));
  });
  testWidgets(
    'P336 creative title contrast survives the transparent card backdrop',
    (t) async {
      await _mount(t, child: candidate());
      expect(ratio(t, 'هبوب الريح'), greaterThanOrEqualTo(4.5));
    },
  );
  testWidgets('P337 a light scene does not wash out the numeric score', (
    t,
  ) async {
    await _mount(t, child: candidate(rating: 8.2));
    expect(ratio(t, '8.2'), greaterThanOrEqualTo(4.5));
    expect(ratio(t, '/10'), greaterThanOrEqualTo(4.5));
  });
  testWidgets(
    'P338 the series and next episode name never collapse to a blank button',
    (t) async {
      await _mount(
        t,
        child: candidate(
          title: ' ',
          episode: null,
          series: '  ',
          name: '',
          plot: '',
        ),
      );
      expect(find.text('الحلقة التالية'), findsOneWidget);
    },
  );
  testWidgets(
    'P339 whitespace-only next-story label cannot become a jump target',
    (t) async {
      var calls = 0;
      await _mount(
        t,
        child: candidate(jump: '  ', onJump: () => calls++),
      );
      expect(find.textContaining('تخطي إلى'), findsNothing);
      await t.tap(find.text('فلر'));
      await t.pump();
      expect(calls, 0);
    },
  );
  testWidgets(
    'P340 provider chapter label retaining a decimal is not reformatted',
    (t) async {
      await _mount(
        t,
        child: candidate(title: 'منتصف الطريق', name: 'الحلقة ٥٫٥', episode: 6),
      );
      expect(find.text('الحلقة ٥٫٥'), findsOneWidget);
      expect(find.text('منتصف الطريق'), findsOneWidget);
    },
  );
}
