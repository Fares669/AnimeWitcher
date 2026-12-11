part of 'downloads_tab_test.dart';

// Real, navigated DownloadsScreen; controlled local rows, no network/engine.
class _JourneyDownloads extends _StubDownloadsNotifier {
  _JourneyDownloads(super.items, {super.pauseAction});
  int builds = 0;
  @override
  Future<List<DownloadItem>> build() {
    builds++;
    return super.build();
  }

  void failQueue() => state = AsyncError(
    StateError('private://media/offline'),
    StackTrace.current,
  );
}

const _routeFrame = ValueKey('round-two-downloads-frame');
Future<void> _openDownloadJourney(
  WidgetTester t,
  _JourneyDownloads n, {
  Size size = const Size(390, 844),
  double scale = 1.0,
  Map<String, DownloadProgressData> metrics = const {},
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await _prepareArtworkStorage(t);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => n),
        downloadProgressProvider.overrideWith((_) => metrics),
        episodeSortAscendingProvider.overrideWith(
          () => _StubEpisodeSortAscendingNotifier(true, null),
        ),
      ],
      child: RepaintBoundary(
        key: _routeFrame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
          home: Builder(
            builder: (c) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(c).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const DownloadsScreen(),
                    ),
                  ),
                  child: const Text('فتح التنزيلات'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح التنزيلات'));
  await t.pumpAndSettle();
}

Future<void> _journeyShot(WidgetTester t, String name) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  await t.runAsync(() async {
    final layer = t.renderObject<RenderRepaintBoundary>(
      find.byKey(_routeFrame),
    );
    final img = await layer.toImage(pixelRatio: 2);
    try {
      final data = (await img.toByteData(format: ui.ImageByteFormat.png))!;
      File('${dir.path}/$name.png').writeAsBytesSync(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } finally {
      img.dispose();
    }
  });
}

DownloadItem _mangaDownload() => DownloadItem(
  task: _task(taskId: 'ch5', filename: '5'),
  status: TaskStatus.complete,
  progress: 1,
  timestamp: 1,
  item: MultimediaItem(
    title: 'كتاب الظلال',
    url: 'anime://book',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
  ),
  mediaKind: DownloadMediaKind.mangaChapter,
  chapter: const MangaChapter(
    id: 'c5',
    mangaId: 'm1',
    url: 'anime://book/5',
    name: 'الفصل 5',
    number: 5,
  ),
);

void downloadsInteractionCases() {
  group('Local downloads journeys', () {
    setUpAll(() async {
      final readex = FontLoader(AppTheme.appFontFamily);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        readex.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await readex.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    });
    DownloadItem running([String id = 'queue-one']) => _item(
      taskId: id,
      timestamp: 1,
      status: TaskStatus.running,
      logicalId: id,
    );
    testWidgets(
      'UI135 a queue load error explains the local problem without leaking the raw exception',
      (t) async {
        final n = _JourneyDownloads([]);
        await _openDownloadJourney(
          t,
          n,
          size: const Size(360, 780),
          scale: 1.55,
        );
        n.failQueue();
        await t.pumpAndSettle();
        await _journeyShot(t, 'queue-recovery');
        expect(find.textContaining('private://media'), findsNothing);
        expect(find.text('تعذر عرض قائمة التنزيلات'), findsOneWidget);
        // Linux Flutter's raster baseline is host-specific. Every platform still
        // runs the role, geometry and route interaction checks.
        if (Platform.isLinux) {
          await expectLater(
            find.byKey(_routeFrame),
            matchesGoldenFile('goldens/downloads_recovery_ar.png'),
          );
        }
      },
    );
    testWidgets(
      'UI136 retry re-reads queue data once without restarting a transfer',
      (t) async {
        final n = _JourneyDownloads([running()]);
        await _openDownloadJourney(t, n);
        n.failQueue();
        await t.pumpAndSettle();
        final initial = n.builds;
        expect(
          find.byKey(const ValueKey('downloads-delete-all')).hitTestable(),
          findsNothing,
          reason: 'Bulk actions must not affect rows hidden by a queue error.',
        );
        await t.tap(find.text('إعادة المحاولة'));
        await t.pumpAndSettle();
        expect(n.builds, initial + 1);
        expect(
          find.byKey(const ValueKey('queue-one')).hitTestable(),
          findsOneWidget,
        );
        expect(n.retriedIds, isEmpty);
        expect(n.resumedIds, isEmpty);
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'UI137 a short landscape empty pane keeps its message reachable at large type',
      (t) async {
        final n = _JourneyDownloads([]);
        await _openDownloadJourney(t, n, size: const Size(620, 130), scale: 2);
        final error = t.takeException();
        expect(error, isNull);
        final msg = find.text('لا توجد تنزيلات بعد');
        await t.ensureVisible(msg);
        await t.pumpAndSettle();
        expect(msg.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'UI138 an individual delete confirmation identifies both series and episode',
      (t) async {
        final n = _JourneyDownloads([running()]);
        await _openDownloadJourney(
          t,
          n,
          size: const Size(360, 780),
          scale: 1.5,
        );
        await t.tap(find.byTooltip('حذف التنزيل'));
        await t.pumpAndSettle();
        await _journeyShot(t, 'single-delete');
        final modal = find.byType(AlertDialog);
        expect(
          find.descendant(
            of: modal,
            matching: find.textContaining('Black Torch'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: modal, matching: find.textContaining('9')),
          findsOneWidget,
        );
        await t.tap(find.widgetWithText(TextButton, 'إلغاء'));
        await t.pumpAndSettle();
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'UI139 deleting a manga group names chapters instead of episodes',
      (t) async {
        final n = _JourneyDownloads([_mangaDownload()]);
        await _openDownloadJourney(t, n);
        await t.tap(find.text('المكتملة'));
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        await t.tap(find.byTooltip('حذف تنزيلات كتاب الظلال'));
        await t.pumpAndSettle();
        final modal = find.byType(AlertDialog);
        expect(
          find.descendant(of: modal, matching: find.textContaining('الحلقات')),
          findsNothing,
        );
        expect(
          find.descendant(of: modal, matching: find.textContaining('الفصول')),
          findsAtLeastNWidgets(1),
        );
        await t.tap(find.widgetWithText(TextButton, 'إلغاء'));
        await t.pumpAndSettle();
        expect(n.removedBatches, isEmpty);
      },
    );
    testWidgets(
      'UI140 two immediate bulk-delete activations open only one confirmation',
      (t) async {
        final n = _JourneyDownloads([running()]);
        await _openDownloadJourney(t, n);
        final button = t.widget<FilledButton>(
          find.byKey(const ValueKey('downloads-delete-all')),
        );
        // Accessibility and key-repeat can enqueue two activations in one frame.
        button.onPressed!();
        button.onPressed!();
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(TextButton, 'إلغاء').last);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'UI141 back exits a batch selection before leaving the Downloads route',
      (t) async {
        final n = _JourneyDownloads([running()]);
        await _openDownloadJourney(t, n);
        await t.longPress(find.byKey(const ValueKey('queue-one')));
        await t.pumpAndSettle();
        expect(find.text('1 محدد'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.byType(DownloadsScreen), findsOneWidget);
        expect(find.text('1 محدد'), findsNothing);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('فتح التنزيلات'), findsOneWidget);
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'UI142 a row that actually left the queue cannot silently re-enter selection',
      (t) async {
        final a = running();
        final b = _itemTen(
          taskId: 'b',
          timestamp: 2,
          status: TaskStatus.paused,
        );
        final n = _JourneyDownloads([a, b]);
        await _openDownloadJourney(t, n);
        await t.longPress(find.byKey(const ValueKey('queue-one')));
        await t.pumpAndSettle();
        n.publish([b]);
        await t.pumpAndSettle();
        expect(find.text('1 محدد'), findsNothing);
        n.publish([a, b]);
        await t.pumpAndSettle();
        expect(find.text('1 محدد'), findsNothing);
        expect(
          find.byKey(const ValueKey('downloads-delete-all')),
          findsOneWidget,
        );
      },
    );
    testWidgets(
      'UI143 a pending pause still lets the user cancel an intentional deletion safely',
      (t) async {
        final hold = Completer<void>();
        final n = _JourneyDownloads([
          running(),
        ], pauseAction: () => hold.future);
        await _openDownloadJourney(t, n);
        final l = AppLocalizations.of(t.element(find.byType(DownloadsTab)))!;
        await t.tap(find.byTooltip(l.pause));
        await t.pump();
        await t.tap(find.byTooltip(l.deleteDownload));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(TextButton, l.cancel));
        await t.pumpAndSettle();
        hold.complete();
        await t.pumpAndSettle();
        expect(n.pausedIds, ['queue-one']);
        expect(n.removeCalls, 0);
        expect(find.byType(DownloadsScreen), findsOneWidget);
      },
    );
    testWidgets(
      'UI144 saved episode rows announce per-episode selection state',
      (t) async {
        final a = _item(taskId: 'e9', timestamp: 1);
        final b = _itemTen(
          taskId: 'e10',
          timestamp: 2,
          status: TaskStatus.complete,
        );
        final n = _JourneyDownloads([a, b]);
        await _openDownloadJourney(t, n);
        await t.tap(find.text('المكتملة'));
        await t.pumpAndSettle();
        await t.tap(find.text('Black Torch'));
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        Finder row(String key) => find.byKey(ValueKey(key));
        await t.longPress(row('e9'));
        await t.pumpAndSettle();
        Finder target(String key) =>
            find.descendant(of: row(key), matching: find.byType(InkWell)).first;
        expect(
          t.getSemantics(target('e9')).flagsCollection.isSelected,
          ui.Tristate.isTrue,
        );
        expect(
          t.getSemantics(target('e10')).flagsCollection.isSelected,
          ui.Tristate.isFalse,
        );
      },
    );
    testWidgets(
      'UI146 series destructive action has a full touch target without enlarging its glyph',
      (t) async {
        final n = _JourneyDownloads([_item(taskId: 'e9', timestamp: 1)]);
        await _openDownloadJourney(t, n);
        await t.tap(find.text('المكتملة'));
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        final btn = find.byTooltip('حذف تنزيلات Black Torch');
        expect(t.getSize(btn).width, greaterThanOrEqualTo(48));
        expect(t.getSize(btn).height, greaterThanOrEqualTo(48));
        await t.tapAt(t.getCenter(btn) + const Offset(20, 0));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'UI147 a saved series remains expanded after scrolling it off-screen and back',
      (t) async {
        final rows = [
          for (int i = 0; i < 18; i++)
            _item(
              taskId: 'e$i',
              timestamp: 100 - i,
              logicalId: 'l$i',
              media: MultimediaItem(
                title: 'Series $i',
                url: 'local:series/$i',
                posterUrl: '',
              ),
            ),
        ];
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, size: const Size(390, 520));
        await t.tap(find.text('المكتملة'));
        await t.pumpAndSettle();
        final first = find.text('Series 0');
        await t.tap(first);
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        expect(find.byKey(const ValueKey('e0')), findsOneWidget);
        final scroll = find
            .ancestor(of: first, matching: find.byType(Scrollable))
            .first;
        final state = t.state<ScrollableState>(scroll);
        state.position.jumpTo(state.position.maxScrollExtent);
        await t.pumpAndSettle();
        expect(first, findsNothing);
        state.position.jumpTo(0);
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        expect(find.byKey(const ValueKey('e0')), findsOneWidget);
      },
    );
    testWidgets(
      'UI148 a narrow queue card keeps both measured byte amounts readable at 200 percent',
      (t) async {
        final n = _JourneyDownloads([running()]);
        await _openDownloadJourney(
          t,
          n,
          size: const Size(320, 800),
          scale: 2,
          metrics: {
            'queue-one': DownloadProgressData(
              progress: .495,
              status: TaskStatus.running,
              taskId: 'queue-one',
              totalSize: 987670000,
            ),
          },
        );
        final bytes = find.textContaining('987.7 MB');
        expect(bytes, findsOneWidget);
        final p = t.renderObject<RenderParagraph>(bytes);
        await _journeyShot(t, 'large-transfer');
        expect(p.didExceedMaxLines, isFalse);
        for (final box in p.getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: p.text.toPlainText().length,
          ),
        )) {
          expect(box.left, greaterThanOrEqualTo(-1));
          expect(box.right, lessThanOrEqualTo(p.size.width + 1));
        }
        final l10n = AppLocalizations.of(t.element(find.byType(DownloadsTab)))!;
        for (final label in ['Black Torch', l10n.statusDownloading]) {
          expect(
            t.renderObject<RenderParagraph>(find.text(label)).didExceedMaxLines,
            isFalse,
            reason: label,
          );
        }
        expect(find.textContaining('49%'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets(
      'UI149 canceled transfers stay out of the playable archive and failed rows retain retry',
      (t) async {
        final n = _JourneyDownloads([
          _item(taskId: 'failed', timestamp: 1, status: TaskStatus.failed),
          _itemTen(
            taskId: 'canceled',
            timestamp: 2,
            status: TaskStatus.canceled,
          ),
        ]);
        await _openDownloadJourney(t, n);
        expect(
          find.byKey(const ValueKey('canceled')).hitTestable(),
          findsOneWidget,
        );
        final inside = find.byKey(const ValueKey('failed'));
        expect(
          find.descendant(
            of: inside,
            matching: find.byIcon(Icons.error_outline_rounded),
          ),
          findsOneWidget,
        );
        await t.tap(find.byTooltip('إعادة المحاولة'));
        await t.pumpAndSettle();
        expect(n.retriedIds, ['failed']);
        await t.tap(find.text('المكتملة'));
        await t.pumpAndSettle();
        expect(
          find.text('لا توجد تنزيلات مكتملة').hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(ExpansionTile).hitTestable(), findsNothing);
      },
    );
  });
}
