part of 'player_subtitle_overlay_test.dart';

// Real overlay and MediaKit SubtitleView, with in-memory cues and an iOS
// themed Flutter surface. No player, connection or physical display needed.
void _registerCaptionFit() {
  const size = Size(520, 248);
  const safe = EdgeInsets.fromLTRB(44, 12, 38, 22);
  const lines = [
    'ظننت أن الليل سيطول',
    'لكن ضوء القمر ظهر فجأة',
    'توقّفنا قليلًا عند ضفّة النهر',
    'ثم أكملنا طريقنا إلى المنزل',
  ];
  for (final (code, scenario) in [
    ('P097', 'opening the transport makes room for a large current cue'),
    ('P098', 'a new many-line cue fits above the landscape home indicator'),
    ('P099', 'the next short cue regains normal scale on the same stream'),
  ]) {
    testWidgets('$code $scenario', (tester) async {
      final long = code == 'P097' ? lines.take(3).toList() : lines;
      final media = _MediaPlayer(code == 'P097' ? long : ['انتظر']);
      final visible = ValueNotifier(false);
      final key = GlobalKey();
      final store = _MemorySettings();
      await store.setPlayerSetting(
        'player_sub_size',
        code == 'P097' ? 32.0 : 44.0,
      );
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(visible.dispose);
      addTearDown(media.cues.close);
      const font = 'Readex Pro';
      await tester.runAsync(
        () =>
            (FontLoader(font)..addFont(
                  rootBundle.load(
                    'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
                  ),
                ))
                .load(),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playerControllerProvider.overrideWith(_AppPlayer.new),
            settingsRepositoryProvider.overrideWithValue(
              SettingsRepository(store),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(fontFamily: font, platform: TargetPlatform.iOS),
            home: Scaffold(
              body: RepaintBoundary(
                key: key,
                child: MediaQuery(
                  data: const MediaQueryData(size: size, viewPadding: safe),
                  child: PlayerLtr(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [Color(0xff172232), Color(0xff355976)],
                            ),
                          ),
                        ),
                        PlayerSubtitleOverlay(
                          controller: _VideoController(media),
                          controlsVisible: visible,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final view = find.bySubtype<SubtitleView>();
      final state = tester.state<SubtitleViewState>(view);
      final previous = code == 'P099'
          ? tester.getRect(find.text('انتظر'))
          : null;
      if (code == 'P097') {
        visible.value = true;
      } else {
        media.emit(long);
      }
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.text(long.join('\n')));
      debugPrint('$code caption=$rect');
      const output = String.fromEnvironment('AW_CAPTION_OUTPUT');
      if (output.isNotEmpty && code == 'P098') {
        final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
        await tester.runAsync(() async {
          final image = await box.toImage(pixelRatio: 2);
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File('$output-captions.png')
                .writeAsBytes(data.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      if (previous != null) {
        media.emit(['انتظر']);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.text('انتظر')), previous);
      } else {
        expect(rect.top, greaterThanOrEqualTo(safe.top - .01));
        expect(
          rect.bottom,
          lessThanOrEqualTo(
            size.height - (visible.value ? 132 : safe.bottom) + .01,
          ),
        );
        expect(rect.left, greaterThanOrEqualTo(safe.left - .01));
        expect(rect.right, lessThanOrEqualTo(size.width - safe.right + .01));
      }
      expect(tester.state(view), same(state));
      expect(media.cues.hasListener, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
