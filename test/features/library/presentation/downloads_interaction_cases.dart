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

  void startRefresh() => state = const AsyncLoading();
  void retainError() => state = AsyncError<List<DownloadItem>>(
    StateError('private://media/offline'),
    StackTrace.current,
    // Mimic the Riverpod refresh transition without polling a real service.
    // ignore: invalid_use_of_internal_member
  ).copyWithPrevious(state);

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
  bool chapters = false,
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
        if (chapters)
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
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
    Future<void> openArchive(WidgetTester t, {bool settle = true}) async {
      await t.tap(find.text('المكتملة'));
      if (settle) {
        await t.pumpAndSettle();
      } else {
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
      }
    }

    testWidgets('UI535 archive read failure is not a genuinely empty archive', (
      t,
    ) async {
      final n = _JourneyDownloads([]);
      await _openDownloadJourney(t, n, size: const Size(360, 780), scale: 1.55);
      await openArchive(t);
      n.failQueue();
      await t.pumpAndSettle();
      await _journeyShot(t, 'ui535-archive-read-failure');
      expect(find.text('تعذر عرض التنزيلات المكتملة'), findsOneWidget);
      expect(find.text('لا توجد تنزيلات مكتملة'), findsNothing);
      expect(find.textContaining('private://media'), findsNothing);
    });

    testWidgets(
      'UI536 archive can retry the failed read without controlling saved jobs',
      (t) async {
        final n = _JourneyDownloads([]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        n.failQueue();
        await t.pumpAndSettle();
        final retry = find.text('إعادة المحاولة').hitTestable();
        expect(retry, findsOneWidget);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(n.builds, 2);
        expect(n.retriedIds, isEmpty);
        expect(n.resumedIds, isEmpty);
        expect(n.removeCalls, 0);
        expect(find.text('لا توجد تنزيلات مكتملة'), findsOneWidget);
      },
    );

    testWidgets(
      'UI537 pending archive read does not momentarily claim zero files',
      (t) async {
        final n = _JourneyDownloads([]);
        await _openDownloadJourney(t, n);
        n.startRefresh();
        await t.pump();
        await openArchive(t, settle: false);
        expect(
          find.byKey(const ValueKey('downloads-archive-loading')),
          findsOneWidget,
        );
        expect(find.text('لا توجد تنزيلات مكتملة'), findsNothing);
        n.publish([]);
        await t.pumpAndSettle();
        expect(find.text('لا توجد تنزيلات مكتملة'), findsOneWidget);
      },
    );

    testWidgets(
      'UI538 cached archive remains expanded and usable after a failed refresh',
      (t) async {
        final n = _JourneyDownloads([_item(taskId: 'offline-9', timestamp: 1)]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        await t.tap(find.text('Black Torch'));
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        n.retainError();
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('offline-9')).hitTestable(),
          findsOneWidget,
        );
        expect(find.text('تعذر عرض التنزيلات المكتملة'), findsNothing);
        await t.tap(find.byTooltip('حذف الحلقة'));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI539 double invocation of an archived episode action presents one dialog',
      (t) async {
        final n = _JourneyDownloads([_item(taskId: 'offline-9', timestamp: 1)]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        await t.tap(find.text('Black Torch'));
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        final card = t.widget<CompletedDownloadEpisodeCard>(
          find.byKey(const ValueKey('offline-9')),
        );
        card.onDelete();
        card.onDelete();
        await t.pumpAndSettle();
        await t.tap(find.text('إلغاء').hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI540 an archive group action cannot stack over an in-flight child confirmation',
      (t) async {
        final n = _JourneyDownloads([_item(taskId: 'offline-9', timestamp: 1)]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        await t.tap(find.text('Black Torch'));
        await t.pumpAndSettle();
        await _awaitArtworkLookups(t);
        final card = t.widget<CompletedDownloadEpisodeCard>(
          find.byKey(const ValueKey('offline-9')),
        );
        final groupDelete = t.widget<IconButton>(
          find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == 'حذف تنزيلات Black Torch',
          ),
        );
        card.onDelete();
        groupDelete.onPressed!();
        await t.pumpAndSettle();
        await t.tap(find.text('إلغاء').hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets('UI541 pending manga shows page progress, not video sockets', (
      t,
    ) async {
      final downloaded = _mangaDownload();
      final runningChapter = DownloadItem(
        task: downloaded.task,
        status: TaskStatus.running,
        progress: .5,
        timestamp: 1,
        item: downloaded.item,
        mediaKind: DownloadMediaKind.mangaChapter,
        chapter: downloaded.chapter,
        completedPages: 12,
        totalPages: 24,
      );
      final n = _JourneyDownloads([runningChapter]);
      await _openDownloadJourney(t, n);
      expect(find.textContaining('12/24'), findsOneWidget);
      expect(find.textContaining('0×'), findsNothing);
      expect(find.text('50%'), findsOneWidget);
      expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
    });

    testWidgets(
      'UI542 nonfinite progress is not displayed as finished transfer work',
      (t) async {
        final n = _JourneyDownloads([running()]);
        await _openDownloadJourney(
          t,
          n,
          metrics: {
            'queue-one': DownloadProgressData(
              progress: double.nan,
              status: TaskStatus.running,
              taskId: 'queue-one',
              totalSize: 987670000,
            ),
          },
        );
        expect(find.textContaining('0%'), findsOneWidget);
        expect(find.textContaining('100%'), findsNothing);
        expect(find.textContaining('987.7 MB'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI543 the active tab restores the transfer being viewed after browsing the archive',
      (t) async {
        final n = _JourneyDownloads([
          for (var i = 0; i < 16; i++) running('control-$i'),
        ]);
        await _openDownloadJourney(t, n, size: const Size(390, 540));
        // Find the actual vertical queue, not the horizontal two-tab pager.
        final queue = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .hitTestable()
            .first;
        final position = t.state<ScrollableState>(queue).position;
        position.jumpTo(820);
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('control-0')).hitTestable(),
          findsNothing,
        );
        await openArchive(t);
        final l10n = AppLocalizations.of(t.element(find.byType(DownloadsTab)))!;
        await t.tap(find.text(l10n.downloads).hitTestable());
        await t.pumpAndSettle();
        expect(
          t.state<ScrollableState>(queue).position.pixels,
          closeTo(820, 1),
        );
        expect(
          find.byKey(const ValueKey('control-0')).hitTestable(),
          findsNothing,
        );
      },
    );

    DownloadItem savedChapter(String key, String name, double? number) {
      final item = _mangaDownload().item;
      final url = '${item.url}/$key';
      return DownloadItem(
        task: _task(taskId: key, filename: key, metaData: url),
        status: TaskStatus.complete,
        progress: 1,
        timestamp: 1,
        item: item,
        logicalId: 'chapter-sort-$key',
        mediaKind: DownloadMediaKind.mangaChapter,
        chapter: MangaChapter(
          id: key,
          mangaId: 'm1',
          url: url,
          name: name,
          number: number,
        ),
      );
    }

    testWidgets(
      'UI575 a bonus chapter does not scramble ascending downloaded chapters',
      (t) async {
        final n = _JourneyDownloads([
          savedChapter('extra', 'M Bonus', null),
          savedChapter('two', 'Z numbered', 2),
          savedChapter('twelve', 'A numbered', 12),
        ]);
        await _openDownloadJourney(t, n, chapters: true);
        await openArchive(t);
        await t.tap(find.text('كتاب الظلال'));
        await t.pumpAndSettle();
        final two = t.getTopLeft(find.byKey(const ValueKey('two'))).dy;
        final twelve = t.getTopLeft(find.byKey(const ValueKey('twelve'))).dy;
        final extra = t.getTopLeft(find.byKey(const ValueKey('extra'))).dy;
        expect(two, lessThan(twelve));
        expect(twelve, lessThan(extra));
      },
    );

    testWidgets(
      'UI576 descending archive order does not promote a nonfinite chapter number',
      (t) async {
        final n = _JourneyDownloads([
          savedChapter('extra', 'M Bonus', double.nan),
          savedChapter('two', 'Z numbered', 2),
          savedChapter('twelve', 'A numbered', 12),
        ]);
        await _openDownloadJourney(t, n, chapters: true);
        await openArchive(t);
        await t.tap(find.text('كتاب الظلال'));
        await t.pumpAndSettle();
        final container = ProviderScope.containerOf(
          t.element(find.byType(DownloadsTab)),
        );
        container
            .read(episodeSortAscendingProvider.notifier)
            .setAscending(false);
        await t.pumpAndSettle();
        final two = t.getTopLeft(find.byKey(const ValueKey('two'))).dy;
        final twelve = t.getTopLeft(find.byKey(const ValueKey('twelve'))).dy;
        final extra = t.getTopLeft(find.byKey(const ValueKey('extra'))).dy;
        expect(twelve, lessThan(two));
        expect(two, lessThan(extra));
      },
    );

    testWidgets(
      'UI577 a partial bulk delete does not report an invented count of one failed row',
      (t) async {
        final rows = [
          running('delete-1'),
          running('delete-2'),
          running('delete-3'),
        ];
        final notifier = _StubDownloadsNotifier(
          rows,
          removeResult: false,
          remainingIdsAfterRemove: {'delete-1', 'delete-2'},
        );
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        await t.pumpWidget(
          _downloadsApp(
            [],
            notifier: notifier,
            notificationService: notifications,
            progressData: const {},
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('downloads-delete-all')));
        await t.pumpAndSettle();
        final l10n = AppLocalizations.of(t.element(find.byType(DownloadsTab)))!;
        await t.tap(find.widgetWithText(FilledButton, l10n.delete));
        await t.pump();
        expect(notifier.removedBatches.single, [
          'delete-1',
          'delete-2',
          'delete-3',
        ]);
        expect(find.byKey(const ValueKey('delete-1')), findsOneWidget);
        expect(find.byKey(const ValueKey('delete-2')), findsOneWidget);
        expect(find.byKey(const ValueKey('delete-3')), findsNothing);
        expect(
          notifications.toasts.single.message,
          'لم يكتمل حذف التنزيلات. حاول مجددًا.',
        );
        notifications.clearToasts();
      },
    );

    testWidgets(
      'UI578 failing multiple pauses yields one actionable summary, not one toast per row',
      (t) async {
        final rows = [running('pause-1'), running('pause-2')];
        final notifier = _StubDownloadsNotifier(
          rows,
          pauseAction: () async {
            throw StateError('transport://private-wire-code');
          },
        );
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        await t.pumpWidget(
          _downloadsApp(
            [],
            notifier: notifier,
            notificationService: notifications,
            progressData: const {},
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('downloads-pause-resume-all')));
        await t.pump();
        expect(notifier.pausedIds, ['pause-1', 'pause-2']);
        expect(notifications.toasts.single.message, contains('تعذّر إيقاف 2'));
        expect(
          notifications.toasts.single.message,
          isNot(contains('private-wire-code')),
        );
        notifications.clearToasts();
      },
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
