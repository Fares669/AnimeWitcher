part of 'downloads_tab_test.dart';

// Real, navigated DownloadsScreen; controlled local rows, no network/engine.
class _JourneyDownloads extends _StubDownloadsNotifier {
  _JourneyDownloads(
    super.items, {
    super.pauseAction,
    super.resumeError,
    super.retryError,
    super.removeAction,
    super.removeResult,
  });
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

class _ArchiveHoldDownloads extends _JourneyDownloads {
  _ArchiveHoldDownloads(super.items, {required super.removeAction});

  final removedItems = <String>[];

  @override
  Future<void> removeDownload(DownloadItem item) async {
    removedItems.add(item.id);
    await super.removeDownload(item);
  }
}

class _ArchivePlaybackObserver extends PlaybackLauncher {
  _ArchivePlaybackObserver(super.ref, this.opened);

  final List<(String, String?)> opened;

  @override
  Future<void> playDownloaded(
    BuildContext context,
    String url, {
    required MultimediaItem Function() prepareBaseItem,
    required Future<String?> Function() resolveUrl,
    Episode? episode,
    Future<void> Function()? onMissingFile,
    bool Function()? canContinue,
  }) async => opened.add((url, episode?.url));
}

class _ArchiveArtworkPaths extends _ArtworkPaths {
  _ArchiveArtworkPaths(super.root, {this.hold});

  final Future<void>? hold;
  int reads = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    reads++;
    await hold;
    return root;
  }
}

Future<File> _retainJourneyPoster(WidgetTester t, String id) async {
  final dir = Directory(
    p.join(
      _artworkFixtureRoot.path,
      'download_artwork_v2',
      sha256.convert(utf8.encode(id)).toString(),
    ),
  );
  final file = File(p.join(dir.path, 'poster.img'));
  await t.runAsync(() async {
    await dir.create(recursive: true);
    await file.writeAsBytes(await _episodeArtworkPng(const Color(0xff278cee)));
  });
  return file;
}

const _routeFrame = ValueKey('round-two-downloads-frame');
Future<void> _openDownloadJourney(
  WidgetTester t,
  _JourneyDownloads n, {
  Size size = const Size(390, 844),
  double scale = 1.0,
  bool chapters = false,
  Map<String, DownloadProgressData> metrics = const {},
  NotificationService? notifications,
  Locale locale = const Locale('ar'),
  PlaybackLauncher Function(Ref)? playbackLauncher,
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
        if (playbackLauncher != null)
          playbackLauncherProvider.overrideWith(playbackLauncher),
        if (notifications != null)
          notificationServiceProvider.overrideWithValue(notifications),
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
          locale: locale,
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

List<DownloadItem> _longMangaArchive(int count) {
  final first = _mangaDownload();
  return [
    for (var i = 1; i <= count; i++)
      DownloadItem(
        task: _task(taskId: 'virtual-chapter-$i', filename: '$i'),
        status: TaskStatus.complete,
        progress: 1,
        timestamp: i,
        item: first.item,
        mediaKind: DownloadMediaKind.mangaChapter,
        logicalId: 'virtual-archive-chapter-$i',
        chapter: MangaChapter(
          id: 'virtual-$i',
          mangaId: 'virtual-manga',
          url: 'anime://large-archive/$i',
          name: 'الفصل $i',
          number: i.toDouble(),
        ),
      ),
  ];
}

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

    Future<void> openGroupedChapters(WidgetTester t) async {
      await openArchive(t);
      await t.tap(find.text('كتاب الظلال'));
      await t.pumpAndSettle();
    }

    bool focusedWithin(Element row) {
      var focused = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        if (e == row) focused = true;
        return !focused;
      });
      return focused;
    }

    Future<void> focusChapterByTab(WidgetTester t, Finder chapter) async {
      final row = t.element(chapter.hitTestable());
      for (var i = 0; i < 35 && !focusedWithin(row); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(focusedWithin(row), isTrue, reason: 'Tab reaches the chapter');
    }

    testWidgets(
      'UI633 reordering a small archive keeps focus on its exact chapter',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(3));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final chapter = find.byKey(const ValueKey('virtual-chapter-1'));
        final oldY = t.getTopLeft(chapter).dy;
        await focusChapterByTab(t, chapter);
        final primary = FocusManager.instance.primaryFocus;
        final scope = ProviderScope.containerOf(
          t.element(find.byType(DownloadsTab)),
        );
        scope.read(episodeSortAscendingProvider.notifier).setAscending(false);
        await t.pumpAndSettle();
        expect(t.getTopLeft(chapter).dy, greaterThan(oldY));
        expect(focusedWithin(t.element(chapter)), isTrue);
        expect(FocusManager.instance.primaryFocus, same(primary));
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI634 an unrelated transfer does not steal focus from an archive row',
      (t) async {
        final rows = _longMangaArchive(70);
        final transfer = running('live-near-archive');
        final n = _JourneyDownloads([...rows, transfer]);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final chapter = find.byKey(const ValueKey('virtual-chapter-1'));
        await focusChapterByTab(t, chapter);
        final primary = FocusManager.instance.primaryFocus;
        n.publish([
          ...rows,
          _item(
            taskId: transfer.id,
            timestamp: 2,
            status: TaskStatus.paused,
            logicalId: transfer.logicalId,
          ),
        ]);
        await t.pumpAndSettle();
        expect(chapter.hitTestable(), findsOneWidget);
        expect(focusedWithin(t.element(chapter)), isTrue);
        expect(FocusManager.instance.primaryFocus, same(primary));
      },
    );

    testWidgets(
      'UI635 manual archive selection survives collapsing its virtual group',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(70));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final chapter = find.byKey(const ValueKey('virtual-chapter-1'));
        await t.longPress(chapter.hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(
          find.descendant(of: dock, matching: find.text('1 محدد')),
          findsOneWidget,
        );
        await t.tap(find.text('كتاب الظلال').hitTestable());
        await t.pumpAndSettle();
        expect(chapter, findsNothing);
        expect(
          find.descendant(of: dock, matching: find.text('1 محدد')),
          findsOneWidget,
        );
        await t.tap(find.text('كتاب الظلال').hitTestable());
        await t.pumpAndSettle();
        expect(
          t.widget<CompletedDownloadChapterCard>(chapter).selected,
          isTrue,
        );
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI636 selecting only a group completes its partial selection, not the archive',
      (t) async {
        final rows = _longMangaArchive(3);
        final other = _item(
          taskId: 'independent-completed',
          timestamp: 9,
          logicalId: 'independent-logical',
        );
        final n = _JourneyDownloads([...rows, other]);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final chapter = find.byKey(const ValueKey('virtual-chapter-1'));
        await t.longPress(chapter.hitTestable());
        await t.pumpAndSettle();
        final group = find.ancestor(
          of: chapter,
          matching: find.byType(ExpansionTile),
        );
        final toggle = find.descendant(
          of: group,
          matching: find.byTooltip('تحديد المجموعة'),
        );
        await t.tap(toggle.hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(
          find.descendant(of: dock, matching: find.text('3 محدد')),
          findsOneWidget,
        );
        final clearGroup = find.descendant(
          of: group,
          matching: find.byTooltip('إلغاء تحديد المجموعة'),
        );
        await t.tap(clearGroup.hitTestable());
        await t.pumpAndSettle();
        expect(dock, findsNothing);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI637 an expanded archive stays independent of a second large group',
      (t) async {
        final first = _longMangaArchive(65);
        final second = [
          for (final row in _longMangaArchive(68))
            DownloadItem(
              task: _task(
                taskId: 'other-${row.id}',
                filename: 'other-${row.id}',
              ),
              status: TaskStatus.complete,
              progress: 1,
              timestamp: row.timestamp,
              item: row.item.copyWith(title: 'أرشيف آخر'),
              mediaKind: DownloadMediaKind.mangaChapter,
              logicalId: 'other-${row.logicalId}',
              chapter: row.chapter,
            ),
        ];
        // A different canonical URL, not a title alias of the first archive.
        final bound = [
          for (final row in second)
            DownloadItem(
              task: row.task,
              status: row.status,
              progress: row.progress,
              timestamp: row.timestamp,
              item: MultimediaItem(
                title: row.item.title,
                url: 'anime://another-book',
                posterUrl: '',
                contentType: MultimediaContentType.manga,
              ),
              mediaKind: row.mediaKind,
              logicalId: row.logicalId,
              chapter: row.chapter,
            ),
        ];
        await _openDownloadJourney(
          t,
          _JourneyDownloads([...first, ...bound]),
          chapters: true,
        );
        await openArchive(t);
        await t.tap(find.text('أرشيف آخر').hitTestable());
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('other-virtual-chapter-1')),
          findsOneWidget,
        );
        await t.tap(find.text('كتاب الظلال').hitTestable());
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('virtual-chapter-1')), findsOneWidget);
        expect(
          find.byType(CompletedDownloadChapterCard).evaluate().length,
          lessThan(22),
        );
        await t.tap(find.text('كتاب الظلال').hitTestable());
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('virtual-chapter-1')), findsNothing);
        expect(
          find.byKey(const ValueKey('other-virtual-chapter-1')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'UI638 a fresh Downloads route does not inherit the previous archive selection',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(3));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        await t.longPress(
          find.byKey(const ValueKey('virtual-chapter-1')).hitTestable(),
        );
        await t.pumpAndSettle();
        final route = find.byType(DownloadsScreen);
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsOneWidget,
        );
        Navigator.of(t.element(route)).pop();
        await t.pumpAndSettle();
        expect(route, findsNothing);
        await t.tap(find.text('فتح التنزيلات'));
        await t.pumpAndSettle();
        expect(route, findsOneWidget);
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsNothing,
        );
        await openGroupedChapters(t);
        expect(
          t
              .widget<CompletedDownloadChapterCard>(
                find.byKey(const ValueKey('virtual-chapter-1')),
              )
              .selecting,
          isFalse,
        );
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI639 a new canonical task does not inherit manual archive selection',
      (t) async {
        final old = _item(
          taskId: 'old-duplicate',
          timestamp: 1,
          logicalId: 'one-saved-episode',
        );
        final replacement = _item(
          taskId: 'replacement-duplicate',
          timestamp: 99,
          logicalId: 'one-saved-episode',
        );
        final n = _JourneyDownloads([old]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        await t.tap(find.text('Black Torch').hitTestable());
        await t.pumpAndSettle();
        await t.longPress(find.byKey(ValueKey(old.id)).hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(dock, findsOneWidget);
        n.publish([old, replacement]);
        await t.pumpAndSettle();
        expect(find.byKey(ValueKey(old.id)), findsNothing);
        expect(find.byKey(ValueKey(replacement.id)), findsOneWidget);
        expect(dock, findsNothing);
        n.publish([old]);
        await t.pumpAndSettle();
        expect(
          t
              .widget<CompletedDownloadEpisodeCard>(
                find.byKey(ValueKey(old.id)),
              )
              .selected,
          isFalse,
        );
        expect(dock, findsNothing);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI640 reordering collapsed archive groups keeps keyboard focus on the same work',
      (t) async {
        final first = _mangaDownload();
        final second = _item(
          taskId: 'second-focus-group',
          timestamp: 2,
          logicalId: 'group-focus-second',
        );
        final n = _JourneyDownloads([first, second]);
        await _openDownloadJourney(t, n, chapters: true);
        await openArchive(t);
        final group = find.ancestor(
          of: find.text('كتاب الظلال'),
          matching: find.byType(ExpansionTile),
        );
        final previousY = t.getTopLeft(group).dy;
        await focusChapterByTab(t, group);
        final previousFocus = FocusManager.instance.primaryFocus;
        n.publish([second, first]);
        await t.pumpAndSettle();
        expect(t.getTopLeft(group).dy, greaterThan(previousY));
        expect(focusedWithin(t.element(group)), isTrue);
        expect(FocusManager.instance.primaryFocus, same(previousFocus));
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI641 a vertical drag on an active job does not become a long-press action',
      (t) async {
        final rows = [for (var i = 0; i < 9; i++) running('drag-job-$i')];
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, size: const Size(390, 650));
        final scroll = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .hitTestable()
            .first;
        final position = t.state<ScrollableState>(scroll).position;
        final initial = position.pixels;
        final first = find.byKey(ValueKey(rows.first.id)).hitTestable();
        final gesture = await t.startGesture(t.getCenter(first));
        // First move wins the drag arena; the second actually scrolls.
        await gesture.moveBy(const Offset(0, -26));
        await t.pump();
        await gesture.moveBy(const Offset(0, -158));
        await t.pump(const Duration(milliseconds: 600));
        await gesture.up();
        await t.pumpAndSettle();
        expect(position.pixels, greaterThan(initial));
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsNothing,
        );
        expect(n.removeCalls + n.pauseCalls, 0);
      },
    );

    testWidgets(
      'UI642 an RTL swipe to Completed clears only active-page selection',
      (t) async {
        final transfer = running('rtl-swipe-active');
        final saved = _item(
          taskId: 'rtl-swipe-archive',
          timestamp: 2,
          logicalId: 'rtl-archive-canonical',
        );
        final n = _JourneyDownloads([transfer, saved]);
        await _openDownloadJourney(t, n);
        final row = find.byKey(ValueKey(transfer.id)).hitTestable();
        await t.longPress(row);
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(dock, findsOneWidget);
        final pager = find.byType(PageView);
        expect(pager, findsOneWidget);
        await t.drag(pager, const Offset(310, 0));
        await t.pumpAndSettle();
        expect(find.text('Black Torch').hitTestable(), findsOneWidget);
        expect(row, findsNothing);
        expect(dock, findsNothing);
        expect(n.removeCalls + n.pauseCalls, 0);
      },
    );

    testWidgets(
      'UI643 a failed row action cannot toast over the screen opened after closing Downloads',
      (t) async {
        final hold = Completer<void>();
        final row = running('late-single-pause');
        final n = _JourneyDownloads([row], pauseAction: () => hold.future);
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        await _openDownloadJourney(t, n, notifications: notifications);
        await t.tap(
          find.widgetWithIcon(IconButton, Icons.pause_rounded).hitTestable(),
        );
        await t.pump();
        expect(n.pausedIds, [row.id]);
        final route = find.byType(DownloadsScreen);
        Navigator.of(t.element(route)).pop();
        await t.pumpAndSettle();
        expect(find.text('فتح التنزيلات').hitTestable(), findsOneWidget);
        hold.completeError(StateError('late synthetic pause acknowledgement'));
        await t.pumpAndSettle();
        expect(notifications.toasts, isEmpty);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI644 an archived group failure cannot toast after the Download route leaves',
      (t) async {
        final hold = Completer<void>();
        final group = _item(taskId: 'late-group-delete', timestamp: 1);
        final n = _JourneyDownloads(
          [group],
          removeAction: () => hold.future,
          removeResult: false,
        );
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        await _openDownloadJourney(t, n, notifications: notifications);
        await openArchive(t);
        await t.tap(find.byTooltip('حذف تنزيلات Black Torch').hitTestable());
        await t.pumpAndSettle();
        final copy = AppLocalizations.of(
          t.element(find.byType(DownloadsScreen)),
        )!;
        await t.tap(
          find.widgetWithText(FilledButton, copy.deleteAll).hitTestable(),
        );
        await t.pumpAndSettle();
        expect(n.removedBatches, [
          [group.id],
        ]);
        final route = find.byType(DownloadsScreen);
        Navigator.of(t.element(route)).pop();
        await t.pumpAndSettle();
        hold.complete();
        await t.pumpAndSettle();
        expect(notifications.toasts, isEmpty);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI646 a transient refresh hides unsafe actions without dropping a confirmed surviving selection',
      (t) async {
        final row = running('selection-refresh-survivor');
        final n = _JourneyDownloads([row]);
        await _openDownloadJourney(t, n);
        await t.longPress(find.byKey(ValueKey(row.id)).hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(dock, findsOneWidget);
        n.startRefresh();
        await t.pump();
        expect(dock, findsNothing);
        expect(
          find.byKey(const ValueKey('downloads-delete-all')),
          findsNothing,
        );
        n.publish([row]);
        await t.pumpAndSettle();
        expect(
          find.descendant(of: dock, matching: find.text('1 محدد')),
          findsOneWidget,
        );
        expect(n.removeCalls + n.pauseCalls, 0);
      },
    );

    testWidgets(
      'UI647 clearing after a rotated iOS dock restores ordinary job controls',
      (t) async {
        final row = running('short-dock-rotation-reset');
        final n = _JourneyDownloads([row]);
        await _openDownloadJourney(t, n, size: const Size(390, 720), scale: 2);
        await t.longPress(find.byKey(ValueKey(row.id)).hitTestable());
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(570, 275);
        await t.pumpAndSettle();
        final clear = find.byKey(const ValueKey('downloads-clear-selection'));
        expect(clear.hitTestable(), findsOneWidget);
        t.view.physicalSize = const Size(390, 720);
        await t.pumpAndSettle();
        await t.tap(clear.hitTestable());
        await t.pumpAndSettle();
        expect(clear, findsNothing);
        final pause = find.widgetWithIcon(IconButton, Icons.pause_rounded);
        expect(pause.hitTestable(), findsOneWidget);
        await t.tap(pause);
        await t.pumpAndSettle();
        expect(n.pausedIds, [row.id]);
        expect(n.removeCalls, 0);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );

    testWidgets(
      'UI648 while one bulk command waits a fresh selection stays user-owned',
      (t) async {
        final first = running('batch-waiting-previous');
        final second = running('batch-waiting-new');
        final hold = Completer<void>();
        final n = _JourneyDownloads([
          first,
          second,
        ], pauseAction: () => hold.future);
        await _openDownloadJourney(t, n);
        await t.longPress(find.byKey(ValueKey(first.id)).hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        final pause = find.descendant(
          of: dock,
          matching: find.widgetWithText(FilledButton, 'إيقاف'),
        );
        await t.tap(pause.hitTestable());
        await t.pump();
        expect(n.pausedIds, [first.id]);
        final target = find.byKey(ValueKey(second.id));
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tapAt(
          t.getTopLeft(target.hitTestable()) + const Offset(28, 24),
        );
        await t.pumpAndSettle();
        expect(
          find.descendant(of: dock, matching: find.text('2 محدد')),
          findsOneWidget,
        );
        final disabled = t.widget<FilledButton>(pause);
        expect(disabled.onPressed, isNull);
        hold.complete();
        await t.pumpAndSettle();
        expect(
          find.descendant(of: dock, matching: find.text('2 محدد')),
          findsOneWidget,
        );
        expect(n.pausedIds, [first.id]);
      },
    );

    testWidgets(
      'UI651 a cached virtual archive stays readable while refresh is in flight',
      (t) async {
        final rows = _longMangaArchive(70);
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final chapter = find.byKey(const ValueKey('virtual-chapter-1'));
        expect(chapter.hitTestable(), findsOneWidget);
        n.startRefresh();
        await t.pump();
        expect(chapter.hitTestable(), findsOneWidget);
        expect(
          find.byKey(const ValueKey('downloads-archive-loading')),
          findsNothing,
        );
        n.publish(rows);
        await t.pumpAndSettle();
        expect(chapter.hitTestable(), findsOneWidget);
        expect(
          find.byType(CompletedDownloadChapterCard).evaluate().length,
          lessThan(22),
        );
      },
    );

    testWidgets(
      'UI652 an authoritatively cleared archive starts a later save collapsed',
      (t) async {
        final rows = _longMangaArchive(3);
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final chapter = find.byKey(const ValueKey('virtual-chapter-1'));
        expect(chapter.hitTestable(), findsOneWidget);
        n.publish([]);
        await t.pumpAndSettle();
        expect(find.text('كتاب الظلال'), findsNothing);
        n.publish(rows);
        await t.pumpAndSettle();
        expect(find.text('كتاب الظلال').hitTestable(), findsOneWidget);
        expect(
          chapter,
          findsNothing,
          reason: 'an empty committed archive is not a transient refresh',
        );
        await t.tap(find.text('كتاب الظلال'));
        await t.pumpAndSettle();
        expect(chapter.hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'UI653 removing one selected archive row preserves its still-existing peer selection',
      (t) async {
        final rows = _longMangaArchive(3);
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final first = find.byKey(const ValueKey('virtual-chapter-1'));
        final second = find.byKey(const ValueKey('virtual-chapter-2'));
        await t.longPress(first.hitTestable());
        await t.pumpAndSettle();
        await t.ensureVisible(second);
        await t.tap(second.hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(
          find.descendant(of: dock, matching: find.text('2 محدد')),
          findsOneWidget,
        );
        n.publish(rows.skip(1).toList());
        await t.pumpAndSettle();
        expect(first, findsNothing);
        expect(
          find.descendant(of: dock, matching: find.text('1 محدد')),
          findsOneWidget,
        );
        expect(t.widget<CompletedDownloadChapterCard>(second).selected, isTrue);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI654 canceling an archive confirmation restores the keyboard owner',
      (t) async {
        final n = _JourneyDownloads([
          _item(taskId: 'cancel-dialog-keyboard', timestamp: 1),
        ]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        final control = find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'حذف تنزيلات Black Torch',
        );
        await focusChapterByTab(t, control);
        final origin = FocusManager.instance.primaryFocus;
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.tap(find.text('إلغاء').hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(FocusManager.instance.primaryFocus, same(origin));
        expect(n.removeCalls, 0);
      },
    );

    for (final manga in [false, true]) {
      testWidgets(
        'C20 completed ${manga ? 'chapter' : 'episode'} selection retains keyboard owner after Delete chip disappears',
        (t) async {
          final firstId = manga ? 'virtual-chapter-1' : 'focus-stock-episode-a';
          final secondId = manga
              ? 'virtual-chapter-2'
              : 'focus-stock-episode-b';
          final rows = manga
              ? _longMangaArchive(2)
              : [
                  _item(taskId: firstId, timestamp: 1),
                  _itemTen(
                    taskId: secondId,
                    timestamp: 2,
                    status: TaskStatus.complete,
                  ),
                ];
          final n = _JourneyDownloads(rows);
          await _openDownloadJourney(t, n, chapters: manga, scale: 1.3);
          if (manga) {
            await openGroupedChapters(t);
          } else {
            await openArchive(t);
            await t.tap(find.text('Black Torch').hitTestable());
            await t.pumpAndSettle();
          }
          Finder card(String id) => find.byWidgetPredicate(
            (w) =>
                (manga
                    ? w is CompletedDownloadChapterCard
                    : w is CompletedDownloadEpisodeCard) &&
                w.key == ValueKey(id),
          );
          bool selected(String id) => switch (t.widget(card(id))) {
            CompletedDownloadChapterCard(:final selected) => selected,
            CompletedDownloadEpisodeCard(:final selected) => selected,
            _ => false,
          };
          final a = card(firstId);
          final b = card(secondId);
          final action = find.descendant(
            of: a,
            matching: find.byTooltip(manga ? 'حذف الفصل' : 'حذف الحلقة'),
          );
          final actionNode = t.element(action.hitTestable());
          await focusChapterByTab(t, b);
          for (var i = 0; i < 10 && !focusedWithin(actionNode); i++) {
            await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await t.sendKeyEvent(LogicalKeyboardKey.tab);
            await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await t.pump();
          }
          expect(focusedWithin(actionNode), isTrue);
          await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await t.sendKeyEvent(LogicalKeyboardKey.f10);
          await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await t.pumpAndSettle();

          final aSelected = selected(firstId);
          final bSelected = selected(secondId);
          final stillOnA = focusedWithin(t.element(a));
          debugPrint(
            'C20_SELECTION ${manga ? 'manga' : 'episode'} '
            'selected=($aSelected,$bSelected) focus-on-A=$stillOnA',
          );
          expect(aSelected, isTrue);
          expect(bSelected, isFalse);
          expect(action, findsNothing);
          expect(stillOnA, isTrue);
          final semantics = t.ensureSemantics();
          try {
            await t.pump();
            final selectedA = find
                .ancestor(
                  of: a,
                  matching: find.byWidgetPredicate(
                    (w) => w is Semantics && w.properties.selected != null,
                  ),
                )
                .first;
            expect(
              t.getSemantics(selectedA).flagsCollection.isSelected,
              ui.Tristate.isTrue,
            );
          } finally {
            semantics.dispose();
          }
          expect(find.text('1 محدد'), findsOneWidget);
          await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
          await t.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('downloads-selection-bar')),
            findsNothing,
          );
          expect(focusedWithin(t.element(a)), isTrue);
          expect(find.byType(AlertDialog), findsNothing);
          await focusChapterByTab(t, action);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.byType(DownloadsScreen), findsOneWidget);
          expect(n.removeCalls, 0);
          expect(t.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'C21 changed approval restores the mounted group action without writing',
      (t) async {
        final first = _item(taskId: 'stale-approval-first', timestamp: 1);
        final second = _itemTen(
          taskId: 'stale-approval-second',
          timestamp: 2,
          status: TaskStatus.complete,
        );
        final n = _JourneyDownloads([first, second]);
        final notices = NotificationService();
        addTearDown(() {
          notices.clearToasts();
          notices.dispose();
        });
        await _openDownloadJourney(t, n, notifications: notices, scale: 2);
        await openArchive(t);
        final button = find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'حذف تنزيلات Black Torch',
        );
        await focusChapterByTab(t, button);
        final origin = t.widget<IconButton>(button).focusNode!;
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        final labels = AppLocalizations.of(
          t.element(find.byType(DownloadsScreen)),
        )!;
        final confirm = find.widgetWithText(FilledButton, labels.deleteAll);

        // A refresh removed part of what was approved. This is the actual
        // route guard, before the fake storage operation is called at all.
        n.publish([second]);
        await t.pumpAndSettle();
        expect(t.widget<IconButton>(button).focusNode, same(origin));
        await focusChapterByTab(t, confirm);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(n.removedBatches, isEmpty);
        expect(
          notices.toasts.single.message,
          'تغيّرت قائمة التنزيلات. راجع اختيارك وحاول مجددًا.',
        );
        expect(t.widget<IconButton>(button).onPressed, isNotNull);
        debugPrint(
          'C21_APPROVAL_GUARD restored=${origin.hasPrimaryFocus} writes=${n.removeCalls}',
        );
        expect(origin.hasPrimaryFocus, isTrue);

        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        final dialog = t.widget<AlertDialog>(find.byType(AlertDialog));
        expect(
          (dialog.content as Text).data,
          labels.confirmDeleteAllEpisodes(1, 'Black Torch'),
        );
        await focusChapterByTab(
          t,
          find.widgetWithText(TextButton, labels.cancel),
        );
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(origin.hasPrimaryFocus, isTrue);
        expect(n.removeCalls, 0);
        expect(t.takeException(), isNull);
      },
    );

    for (final (label, failsWithError, movesFocus, disappears, succeeds) in [
      ('a refused batch still mounted', false, false, false, false),
      ('a throwing batch still mounted', true, false, false, false),
      ('a refusal after keyboard movement', false, true, false, false),
      ('an opener that unmounted and returned', false, false, true, false),
      (
        'a failure after optimistic removal and peer focus',
        false,
        true,
        true,
        false,
      ),
      ('a successful removal', false, true, true, true),
      ('a success with an unapproved survivor', false, false, false, true),
    ]) {
      testWidgets('C21 Completed group focus: $label', (t) async {
        final gate = Completer<void>();
        DownloadItem episode(int number) {
          final url = 'https://animewitcher.test/black-torch/$number';
          return _item(
            taskId: 'group-focus-a-$number',
            timestamp: number,
            filename: 'group-focus-$number.mp4',
            metaData: url,
            episode: Episode(name: 'الحلقة $number', url: url, episode: number),
            logicalId: 'group-focus-unit-a-$number',
          );
        }

        final a = episode(9);
        final survivor = episode(10);
        final lateEpisode = episode(11);
        final b = _item(
          taskId: 'group-focus-b-9',
          timestamp: 3,
          logicalId: 'group-focus-unit-b-9',
          media: MultimediaItem(
            title: 'Blue Lantern',
            url: 'fixture:blue-lantern',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
          ),
        );
        late final _JourneyDownloads n;
        n = _JourneyDownloads(
          [a, survivor, b],
          removeAction: () async {
            // Mirror the real notifier: hide only the exact approved
            // entries during the write. A newly finished, unapproved
            // episode can keep this same logical group alive.
            n.publish([if (!disappears) lateEpisode, b]);
            await gate.future;
            if (!succeeds) {
              n.publish([
                if (failsWithError) a,
                survivor,
                if (!disappears) lateEpisode,
                b,
              ]);
            }
            if (failsWithError) throw StateError('File still in use');
          },
          removeResult: succeeds,
        );
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        try {
          await _openDownloadJourney(t, n, notifications: notifications);
          await openArchive(t);
          Finder control(String title) => find.byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == 'حذف تنزيلات $title',
          );
          final aButton = control('Black Torch');
          final bButton = control('Blue Lantern');
          await focusChapterByTab(t, aButton);
          final origin = t.widget<IconButton>(aButton).focusNode!;
          expect(origin.hasPrimaryFocus, isTrue);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          final labels = AppLocalizations.of(
            t.element(find.byType(DownloadsScreen)),
          )!;
          final confirm = find.widgetWithText(FilledButton, labels.deleteAll);
          expect(confirm.hitTestable(), findsOneWidget);
          if (!disappears) {
            n.publish([a, survivor, b, lateEpisode]);
            await t.pumpAndSettle();
          }
          await focusChapterByTab(t, confirm);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(n.removedBatches.single, unorderedEquals([a.id, survivor.id]));
          if (disappears) {
            expect(aButton, findsNothing);
          } else {
            expect(t.widget<IconButton>(aButton).onPressed, isNull);
            expect(t.widget<IconButton>(aButton).focusNode, same(origin));
          }
          FocusNode? peerFocus;
          if (movesFocus) {
            await focusChapterByTab(t, bButton);
            peerFocus = t.widget<IconButton>(bButton).focusNode;
            expect(peerFocus?.hasPrimaryFocus, isTrue);
          }
          gate.complete();
          await t.pumpAndSettle();
          expect(n.removeCalls, 1);
          expect(find.byType(AlertDialog), findsNothing);
          if (succeeds) {
            expect(aButton, disappears ? findsNothing : findsOneWidget);
            if (!disappears) expect(origin.hasPrimaryFocus, isFalse);
            expect(notifications.toasts, isEmpty);
          } else {
            final aAction = t.widget<IconButton>(aButton);
            expect(aAction.onPressed, isNotNull);
            expect(
              notifications.toasts.single.message,
              failsWithError
                  ? 'File still in use'
                  : 'لم يكتمل حذف التنزيلات. حاول مجددًا.',
            );
            final restored = aAction.focusNode!.hasPrimaryFocus;
            debugPrint('C21_GROUP $label restored=$restored');
            expect(restored, !movesFocus && !disappears);
            if (!disappears) expect(aAction.focusNode, same(origin));
            if (!movesFocus && !disappears) {
              await t.sendKeyEvent(LogicalKeyboardKey.enter);
              await t.pumpAndSettle();
              final dialog = t.widget<AlertDialog>(find.byType(AlertDialog));
              expect(
                (dialog.content as Text).data,
                labels.confirmDeleteAllEpisodes(
                  failsWithError ? 3 : 2,
                  'Black Torch',
                ),
              );
              await focusChapterByTab(
                t,
                find.widgetWithText(TextButton, labels.cancel),
              );
              await t.sendKeyEvent(LogicalKeyboardKey.enter);
              await t.pumpAndSettle();
              expect(find.byType(AlertDialog), findsNothing);
              expect(origin.hasPrimaryFocus, isTrue);
            }
          }
          if (peerFocus != null) {
            expect(FocusManager.instance.primaryFocus, same(peerFocus));
          }
          expect(n.removeCalls, 1);
          expect(t.takeException(), isNull);
        } finally {
          if (!gate.isCompleted) gate.complete();
        }
      });
    }

    for (final (label, locale, manga, damaged) in [
      ('Arabic episode', const Locale('ar'), false, false),
      ('English chapter', const Locale('en'), true, false),
      ('Arabic missing chapter', const Locale('ar'), true, true),
    ]) {
      testWidgets('C23 $label only disables busy archive Delete', (t) async {
        final loading = Completer<void>();
        final chapters = _longMangaArchive(2);
        final first = manga
            ? chapters.first
            : _item(taskId: 'busy-episode-1', timestamp: 2);
        final second = manga
            ? !damaged
                  ? chapters.last
                  : DownloadItem(
                      task: chapters.last.task,
                      status: TaskStatus.complete,
                      progress: 1,
                      timestamp: 2,
                      logicalId: chapters.last.logicalId,
                      item: chapters.last.item,
                      mediaKind: DownloadMediaKind.mangaChapter,
                    )
            : _itemTen(
                taskId: 'busy-episode-2',
                timestamp: 3,
                status: TaskStatus.complete,
              );
        final other = _item(
          taskId: 'independent-archive',
          timestamp: 0,
          media: _blackTorch().copyWith(
            title: 'Separate saved work',
            url: 'https://animewitcher.test/another-work',
          ),
          episode: Episode(
            name: 'Separate episode',
            url: 'https://animewitcher.test/another-work/1',
            episode: 1,
          ),
          logicalId: 'independent-archive-key',
        );
        final all = [first, second, other];
        final n = _ArchiveHoldDownloads(
          all,
          removeAction: () => loading.future,
        );
        final played = <(String, String?)>[];
        final messages = NotificationService();
        addTearDown(() {
          messages.clearToasts();
          messages.dispose();
        });
        await _openDownloadJourney(
          t,
          n,
          locale: locale,
          chapters: manga,
          size: const Size(840, 960),
          scale: 2,
          notifications: messages,
          playbackLauncher: (ref) => _ArchivePlaybackObserver(ref, played),
        );
        final screen = find.byType(DownloadsScreen);
        final l10n = AppLocalizations.of(t.element(screen))!;
        await t.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
        await t.pumpAndSettle();
        await t.tap(find.text(first.item.title).hitTestable());
        await t.pumpAndSettle();
        final episodeDelete = locale.languageCode == 'en'
            ? 'Delete episode'
            : 'حذف الحلقة';
        final deleteLabel = manga ? l10n.mangaDeleteChapter : episodeDelete;
        Finder row(DownloadItem item) => find.byKey(ValueKey(item.id));
        Finder remove(DownloadItem item, [String? tooltip]) => find.descendant(
          of: row(item),
          matching: find.byTooltip(tooltip ?? deleteLabel),
        );
        final firstDelete = remove(first);
        final secondDelete = remove(second);
        final otherGroupDelete = find.byTooltip(
          locale.languageCode == 'en'
              ? 'Delete downloads for ${other.item.title}'
              : 'حذف تنزيلات ${other.item.title}',
        );
        final dialog = find.byType(AlertDialog);
        final semantics = t.ensureSemantics();
        try {
          await focusChapterByTab(t, firstDelete);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          final confirm = find.widgetWithText(FilledButton, l10n.delete);
          await focusChapterByTab(t, confirm);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(dialog, findsNothing);
          expect(n.removedItems, [first.id]);
          // Real deletion optimistically hides the approved row. Its sibling
          // and the independent group survive on their original keys.
          n.publish([second, other]);
          await t.pumpAndSettle();
          expect(row(first), findsNothing);
          expect(row(second).hitTestable(), findsOneWidget);
          final actionElement = t.element(secondDelete.hitTestable());
          final data = t.semantics
              .simulatedAccessibilityTraversal()
              .map((node) => node.getSemanticsData())
              .singleWhere(
                (node) =>
                    node.flagsCollection.isButton &&
                    (node.label == deleteLabel || node.tooltip == deleteLabel),
              );
          final hasTap = data.hasAction(ui.SemanticsAction.tap);
          var deleteWasTabbed = false;
          var separateWasTabbed = false;
          final visited = <FocusNode>{};
          for (var i = 0; i < 35; i++) {
            await t.sendKeyEvent(LogicalKeyboardKey.tab);
            await t.pump();
            deleteWasTabbed |= focusedWithin(actionElement);
            separateWasTabbed |= focusedWithin(t.element(otherGroupDelete));
            final focus = FocusManager.instance.primaryFocus;
            if (focus != null && !visited.add(focus)) break;
          }
          if (deleteWasTabbed) {
            await focusChapterByTab(t, secondDelete);
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
            await t.pumpAndSettle();
            expect(
              dialog,
              findsNothing,
              reason: 'busy delete silently refused',
            );
          }
          // A disabled nested glyph must not activate the outer play/reader.
          await t.tap(secondDelete.hitTestable());
          await t.pumpAndSettle();
          expect(played, isEmpty);
          expect(t.takeException(), isNull);
          expect(n.removedItems, [first.id]);
          expect(messages.toasts, isEmpty);
          debugPrint(
            'C23_BUSY $label tap=$hasTap tab=$deleteWasTabbed '
            'enabled=${data.flagsCollection.isEnabled} '
            'other=$separateWasTabbed label=${data.label} tooltip=${data.tooltip}',
          );
          if (!manga) await _journeyShot(t, 'c23-archive-busy-episode');
          expect([data.label, data.tooltip], contains(deleteLabel));
          expect(hasTap, isFalse);
          expect(data.flagsCollection.isEnabled, ui.Tristate.isFalse);
          expect(deleteWasTabbed, isFalse);
          expect(separateWasTabbed, isTrue);

          if (!manga) {
            await focusChapterByTab(t, row(second));
            expect(
              t
                  .widget<CompletedDownloadEpisodeCard>(row(second))
                  .focusNode!
                  .hasPrimaryFocus,
              isTrue,
            );
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
            await t.pumpAndSettle();
            expect(played, [(second.trackingUrl, second.episode!.url)]);
          }
          final dock = find.byKey(const ValueKey('downloads-selection-bar'));
          final rowSurface = t.getRect(row(second).hitTestable());
          await t.longPressAt(rowSurface.center);
          await t.pumpAndSettle();
          expect(dock, findsOneWidget);
          if (damaged) {
            await t.tap(remove(second, 'تبديل التحديد').hitTestable());
          } else {
            await t.tapAt(rowSurface.center);
          }
          await t.pumpAndSettle();
          expect(dock, findsNothing);

          final cancel = find.widgetWithText(TextButton, l10n.cancel);
          await focusChapterByTab(t, otherGroupDelete);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(dialog, findsOneWidget);
          expect(
            find.descendant(
              of: dialog,
              matching: find.textContaining(other.item.title),
            ),
            findsOneWidget,
          );
          await focusChapterByTab(t, cancel);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(dialog, findsNothing);
          expect(n.removedItems, [first.id]);
          await focusChapterByTab(t, otherGroupDelete);
          final peerFocus = FocusManager.instance.primaryFocus;
          if (manga) {
            n.publish(all);
            loading.completeError(StateError('File still in use'));
          } else {
            loading.complete();
          }
          await t.pumpAndSettle();
          expect(FocusManager.instance.primaryFocus, same(peerFocus));
          expect(
            messages.toasts.map((toast) => toast.message),
            manga ? ['File still in use'] : isEmpty,
          );
          await focusChapterByTab(t, secondDelete);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(dialog, findsOneWidget);
          expect(
            find.descendant(
              of: dialog,
              matching: find.textContaining(second.item.title),
            ),
            findsOneWidget,
          );
          await focusChapterByTab(t, cancel);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(dialog, findsNothing);
          expect(n.removedItems, [first.id]);
          expect(screen, findsOneWidget);
          expect(t.takeException(), isNull);
        } finally {
          semantics.dispose();
          if (!loading.isCompleted) loading.complete();
        }
      });
    }

    testWidgets(
      'UI655 a late failure of one archived file does not reach the next route',
      (t) async {
        final saved = _item(taskId: 'file-feedback-late', timestamp: 1);
        final hold = Completer<void>();
        final n = _JourneyDownloads([saved], removeAction: () => hold.future);
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        await _openDownloadJourney(t, n, notifications: notifications);
        await openArchive(t);
        await t.tap(find.text('Black Torch'));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('حذف الحلقة').hitTestable());
        await t.pumpAndSettle();
        final route = find.byType(DownloadsScreen);
        final labels = AppLocalizations.of(t.element(route))!;
        await t.tap(
          find.widgetWithText(FilledButton, labels.delete).hitTestable(),
        );
        await t.pumpAndSettle();
        expect(n.removeCalls, 1);
        Navigator.of(t.element(route)).pop();
        await t.pumpAndSettle();
        hold.completeError(StateError('archived file remains open'));
        await t.pumpAndSettle();
        expect(notifications.toasts, isEmpty);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI656 returning from a cached archive refresh preserves its deep reading position',
      (t) async {
        final rows = _longMangaArchive(78);
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final target = find.byKey(const ValueKey('virtual-chapter-40'));
        Finder scroller() => find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .hitTestable()
            .first;
        await t.scrollUntilVisible(target, 300, scrollable: scroller());
        await Scrollable.ensureVisible(t.element(target), alignment: .35);
        await t.pumpAndSettle();
        final previous = t.state<ScrollableState>(scroller()).position.pixels;
        expect(previous, greaterThan(900));
        n.startRefresh();
        await t.pump();
        n.publish(rows);
        await t.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget);
        expect(
          t.state<ScrollableState>(scroller()).position.pixels,
          closeTo(previous, 64),
        );
      },
    );

    testWidgets(
      'UI657 a cached archive error does not reopen a manually collapsed group',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(70));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        await t.tap(find.text('كتاب الظلال').hitTestable());
        await t.pumpAndSettle();
        n.failQueue();
        await t.pumpAndSettle();
        expect(find.text('تعذر عرض التنزيلات المكتملة'), findsNothing);
        expect(find.text('إعادة المحاولة').hitTestable(), findsNothing);
        expect(find.text('كتاب الظلال').hitTestable(), findsOneWidget);
        expect(find.byType(CompletedDownloadChapterCard), findsNothing);
        expect(n.retriedIds, isEmpty);
      },
    );

    testWidgets(
      'UI665 a single archive removal still explains a failure while that route is visible',
      (t) async {
        final saved = _item(taskId: 'foreground-remove-feedback', timestamp: 1);
        final n = _JourneyDownloads([
          saved,
        ], removeAction: () async => throw StateError('File still in use'));
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        await _openDownloadJourney(t, n, notifications: notifications);
        await openArchive(t);
        await t.tap(find.text('Black Torch').hitTestable());
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('حذف الحلقة').hitTestable());
        await t.pumpAndSettle();
        final route = find.byType(DownloadsScreen);
        final labels = AppLocalizations.of(t.element(route))!;
        await t.tap(
          find.widgetWithText(FilledButton, labels.delete).hitTestable(),
        );
        await t.pumpAndSettle();
        expect(n.removeCalls, 1);
        expect(notifications.toasts.single.message, 'File still in use');
        expect(find.byTooltip('حذف الحلقة').hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'UI666 keyboard selection still addresses the exact deep archive row after a virtual sort',
      (t) async {
        final rows = _longMangaArchive(65);
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(
          t,
          n,
          chapters: true,
          size: const Size(390, 650),
        );
        await openGroupedChapters(t);
        final target = find.byKey(const ValueKey('virtual-chapter-33'));
        final scroll = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .hitTestable()
            .first;
        await t.scrollUntilVisible(target, 300, scrollable: scroll);
        await Scrollable.ensureVisible(t.element(target), alignment: .45);
        await t.pumpAndSettle();
        await focusChapterByTab(t, target);
        final before = FocusManager.instance.primaryFocus;
        final scope = ProviderScope.containerOf(
          t.element(find.byType(DownloadsTab)),
        );
        scope.read(episodeSortAscendingProvider.notifier).setAscending(false);
        await t.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget);
        expect(FocusManager.instance.primaryFocus, same(before));
        await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await t.pumpAndSettle();
        expect(t.widget<CompletedDownloadChapterCard>(target).selected, isTrue);
        expect(
          t
              .widget<CompletedDownloadChapterCard>(
                find.byKey(const ValueKey('virtual-chapter-34')),
              )
              .selected,
          isFalse,
        );
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI667 Escape cancels a single archived file dialog and returns to the same keyboard row',
      (t) async {
        final n = _JourneyDownloads([
          _item(taskId: 'key-file-cancel', timestamp: 1),
        ]);
        await _openDownloadJourney(t, n);
        await openArchive(t);
        await t.tap(find.text('Black Torch').hitTestable());
        await t.pumpAndSettle();
        final row = find.byKey(const ValueKey('key-file-cancel'));
        final action = find.descendant(
          of: row,
          matching: find.byTooltip('حذف الحلقة'),
        );
        await focusChapterByTab(t, action);
        final before = FocusManager.instance.primaryFocus;
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(FocusManager.instance.primaryFocus, same(before));
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI668 archive multi-selection count changes are announced as a polite live region',
      (t) async {
        await _openDownloadJourney(
          t,
          _JourneyDownloads(_longMangaArchive(3)),
          chapters: true,
        );
        final handle = t.ensureSemantics();
        try {
          await openGroupedChapters(t);
          final first = find.byKey(const ValueKey('virtual-chapter-1'));
          final second = find.byKey(const ValueKey('virtual-chapter-2'));
          await t.longPress(first.hitTestable());
          await t.pumpAndSettle();
          final dock = find.byKey(const ValueKey('downloads-selection-bar'));
          final one = find.descendant(of: dock, matching: find.text('1 محدد'));
          expect(t.getSemantics(one).flagsCollection.isLiveRegion, isTrue);
          await t.ensureVisible(second);
          await t.tap(second.hitTestable());
          await t.pumpAndSettle();
          final two = find.descendant(of: dock, matching: find.text('2 محدد'));
          expect(t.getSemantics(two).flagsCollection.isLiveRegion, isTrue);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'UI669 retrying an active failed item never resumes or removes its archived peer',
      (t) async {
        final failed = _item(
          taskId: 'failed-retry-exact',
          timestamp: 1,
          status: TaskStatus.failed,
          logicalId: 'working-failed-id',
        );
        final saved = _item(
          taskId: 'not-a-retry-peer',
          timestamp: 2,
          logicalId: 'peer-id',
        );
        final n = _JourneyDownloads([failed, saved]);
        await _openDownloadJourney(t, n);
        final tile = find.byKey(ValueKey(failed.id));
        final retry = find.descendant(
          of: tile,
          matching: find.widgetWithIcon(IconButton, Icons.refresh_rounded),
        );
        expect(retry.hitTestable(), findsOneWidget);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(n.retriedIds, [failed.id]);
        expect(n.resumedIds, isEmpty);
        expect(n.pausedIds, isEmpty);
        expect(n.removeCalls, 0);
        await openArchive(t);
        expect(find.text('Black Torch').hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'UI673 canceling batch removal does not discard the archive selection',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(3));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final row = find.byKey(const ValueKey('virtual-chapter-1'));
        await t.longPress(row.hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        final button = find.descendant(
          of: dock,
          matching: find.widgetWithText(FilledButton, 'حذف'),
        );
        await t.tap(button.hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.tap(find.text('إلغاء').hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(dock, findsOneWidget);
        expect(t.widget<CompletedDownloadChapterCard>(row).selected, isTrue);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI693 removing the last selected archive row returns keyboard control to the surviving row',
      (t) async {
        final rows = _longMangaArchive(2);
        final n = _JourneyDownloads(rows);
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final lost = find.byKey(const ValueKey('virtual-chapter-1'));
        final remaining = find.byKey(const ValueKey('virtual-chapter-2'));
        await focusChapterByTab(t, lost);
        await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(dock, findsOneWidget);
        n.publish([rows.last]);
        await t.pumpAndSettle();
        expect(lost, findsNothing);
        expect(dock, findsNothing);
        await focusChapterByTab(t, remaining);
        await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await t.pumpAndSettle();
        expect(
          t.widget<CompletedDownloadChapterCard>(remaining).selected,
          isTrue,
        );
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI694 a canceled transfer remains removable but cannot be resumed or retried',
      (t) async {
        final canceled = _item(
          taskId: 'canceled-uncommitted-transfer',
          timestamp: 1,
          status: TaskStatus.canceled,
          logicalId: 'canceled-logical',
        );
        final n = _JourneyDownloads([canceled]);
        await _openDownloadJourney(t, n);
        final row = find.byKey(ValueKey(canceled.id));
        expect(row.hitTestable(), findsOneWidget);
        expect(
          find.descendant(
            of: row,
            matching: find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.widgetWithIcon(IconButton, Icons.refresh_rounded),
          ),
          findsNothing,
        );
        final remove = find.descendant(
          of: row,
          matching: find.widgetWithIcon(
            IconButton,
            Icons.delete_outline_rounded,
          ),
        );
        await t.tap(remove.hitTestable());
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.tap(find.text('إلغاء').hitTestable());
        await t.pumpAndSettle();
        expect(n.removeCalls + n.pauseCalls, 0);
        expect(n.resumedIds, isEmpty);
        expect(n.retriedIds, isEmpty);
      },
    );

    testWidgets(
      'UI614 expanding a long archive mounts only the nearby chapter cards',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(180));
        await _openDownloadJourney(
          t,
          n,
          chapters: true,
          size: const Size(390, 650),
        );
        await openGroupedChapters(t);
        final cards = find.byType(CompletedDownloadChapterCard);
        final count = cards.evaluate().length;
        debugPrint('UI614_ARCHIVE_ROWS total=180 mounted=$count');
        expect(
          find.byKey(const ValueKey('virtual-chapter-1')).hitTestable(),
          findsOneWidget,
        );
        expect(count, inInclusiveRange(1, 24));
      },
    );

    testWidgets(
      'UI615 a deep archive chapter selects and deletes only its exact item',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(82));
        await _openDownloadJourney(
          t,
          n,
          chapters: true,
          size: const Size(390, 650),
        );
        await openGroupedChapters(t);
        final target = find.byKey(const ValueKey('virtual-chapter-79'));
        final scroll = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .hitTestable()
            .first;
        await t.scrollUntilVisible(
          target,
          330,
          scrollable: scroll,
          maxScrolls: 85,
        );
        await Scrollable.ensureVisible(t.element(target), alignment: .35);
        await t.pumpAndSettle();
        await t.longPress(target.hitTestable());
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        final button = find.descendant(
          of: dock,
          matching: find.widgetWithText(FilledButton, 'حذف'),
        );
        expect(button.hitTestable(), findsOneWidget);
        await t.tap(button);
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'حذف').last);
        await t.pumpAndSettle();
        expect(n.removedBatches, [
          ['virtual-chapter-79'],
        ]);
      },
    );

    testWidgets(
      'UI616 changing archive sort does not instantiate the entire reordered group',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(112));
        await _openDownloadJourney(
          t,
          n,
          chapters: true,
          size: const Size(390, 650),
        );
        await openGroupedChapters(t);
        final scope = ProviderScope.containerOf(
          t.element(find.byType(DownloadsTab)),
        );
        scope.read(episodeSortAscendingProvider.notifier).setAscending(false);
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('virtual-chapter-112')).hitTestable(),
          findsOneWidget,
        );
        final count = find
            .byType(CompletedDownloadChapterCard)
            .evaluate()
            .length;
        debugPrint('UI616_ARCHIVE_SORT_ROWS total=112 mounted=$count');
        expect(count, inInclusiveRange(1, 24));
      },
    );

    testWidgets(
      'UI617 an expanded archive stays open when crossing the lazy threshold',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(64));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final first = find
            .byKey(const ValueKey('virtual-chapter-1'))
            .hitTestable();
        expect(first, findsOneWidget);
        n.publish(_longMangaArchive(65));
        await t.pumpAndSettle();
        expect(first, findsOneWidget);
        n.publish(_longMangaArchive(64));
        await t.pumpAndSettle();
        expect(first, findsOneWidget);
      },
    );

    testWidgets(
      'UI618 archive row selection is available to a focused keyboard user',
      (t) async {
        final n = _JourneyDownloads(_longMangaArchive(3));
        await _openDownloadJourney(t, n, chapters: true);
        await openGroupedChapters(t);
        final target = t.element(
          find.byKey(const ValueKey('virtual-chapter-1')),
        );
        bool inRow() {
          var matches = false;
          FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
            e,
          ) {
            if (e == target) matches = true;
            return !matches;
          });
          return matches;
        }

        for (var i = 0; i < 30 && !inRow(); i++) {
          await t.sendKeyEvent(LogicalKeyboardKey.tab);
          await t.pump();
        }
        expect(inRow(), isTrue);
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        try {
          await t.sendKeyEvent(LogicalKeyboardKey.f10);
        } finally {
          await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsOneWidget,
        );
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI627 selection controls share one row in high-text short landscape',
      (t) async {
        t.view.padding = const FakeViewPadding(top: 18, bottom: 13, right: 22);
        final row = running('compact-dock-selection');
        await _openDownloadJourney(
          t,
          _JourneyDownloads([row]),
          size: const Size(568, 510),
          scale: 2,
        );
        await t.longPress(find.byKey(ValueKey(row.id)).hitTestable());
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(568, 260);
        await t.pumpAndSettle();
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        final clear = find.byKey(const ValueKey('downloads-clear-selection'));
        final selectAll = find.byKey(const ValueKey('downloads-select-all'));
        expect(t.getSize(dock).height, lessThan(95));
        expect(t.getCenter(clear).dy, closeTo(t.getCenter(selectAll).dy, 4));
        expect(t.getSize(clear).height, greaterThanOrEqualTo(48));
        expect(t.getSize(selectAll).height, greaterThanOrEqualTo(48));
        expect(t.getRect(selectAll).right, lessThan(568 - 22));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI628 short landscape still has a reachable second job while the dock is visible',
      (t) async {
        t.view.padding = const FakeViewPadding(top: 18, bottom: 14, left: 18);
        final rows = [running('compact-first'), running('compact-second')];
        await _openDownloadJourney(
          t,
          _JourneyDownloads(rows),
          size: const Size(568, 510),
          scale: 1.75,
        );
        await t.longPress(find.byKey(ValueKey(rows.first.id)).hitTestable());
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(568, 260);
        await t.pumpAndSettle();
        final queue = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .hitTestable()
            .first;
        final scroll = t.state<ScrollableState>(queue).position;
        expect(scroll.viewportDimension, greaterThanOrEqualTo(52));
        final peer = find.byKey(ValueKey(rows.last.id));
        await t.scrollUntilVisible(peer, 45, scrollable: queue);
        await Scrollable.ensureVisible(t.element(peer), alignment: .45);
        await t.pumpAndSettle();
        final peerTile = find
            .descendant(of: peer, matching: find.byType(InkWell))
            .first;
        final dock = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(peerTile.hitTestable(), findsOneWidget);
        await t.tap(peerTile);
        await t.pumpAndSettle();
        expect(
          find.descendant(of: dock, matching: find.text('2 محدد')),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI586 a previous task snapshot cannot control a replacement row',
      (t) async {
        final row = running('replacement');
        await _openDownloadJourney(
          t,
          _JourneyDownloads([row]),
          metrics: const {
            'replacement': DownloadProgressData(
              taskId: 'earlier-transport',
              progress: .87,
              status: TaskStatus.paused,
            ),
          },
        );
        expect(find.text('0×  40%'), findsOneWidget);
        expect(find.text('0×  87%'), findsNothing);
        expect(
          find.widgetWithIcon(IconButton, Icons.pause_rounded),
          findsOneWidget,
        );
        expect(
          find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
          findsNothing,
        );
      },
    );

    testWidgets(
      'UI587 a row with persisted bytes displays its size before telemetry',
      (t) async {
        final row = DownloadItem(
          task: _task(taskId: 'size-row', filename: 's.mp4'),
          status: TaskStatus.paused,
          progress: .30,
          totalBytes: 120000000,
          transferredBytes: 36000000,
          item: _blackTorch(),
          timestamp: 7,
        );
        await _openDownloadJourney(t, _JourneyDownloads([row]));
        expect(find.text('36.0 MB / 120.0 MB'), findsOneWidget);
        expect(find.text('-- / -- MB'), findsNothing);
      },
    );

    testWidgets('UI588 invalid source progress cannot become a full transfer', (
      t,
    ) async {
      final row = DownloadItem(
        task: _task(taskId: 'bad-progress', filename: 'bad.mp4'),
        status: TaskStatus.running,
        progress: double.nan,
        totalBytes: 80000000,
        item: _blackTorch(),
        timestamp: 8,
        logicalId: 'bad-progress',
      );
      await _openDownloadJourney(
        t,
        _JourneyDownloads([row]),
        metrics: {row.logicalId!: row.progressViewFor(null)},
      );
      expect(find.textContaining('100%'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('-- / 80.0 MB'), findsOneWidget);
    });

    testWidgets(
      'cold paused right total does not revive a rejected byte proof in the queue row',
      (t) async {
        final row = DownloadItem(
          task: _task(taskId: 'cold-rejected', filename: 'cold.mp4'),
          status: TaskStatus.paused,
          progress: 393216 / 16777216,
          totalBytes: 16777216,
          item: _blackTorch(),
          timestamp: 8,
          logicalId: 'cold-rejected',
        );
        final rejected = DownloadTransportSnapshot(
          taskId: row.id,
          status: DownloadTransportStatus.paused,
          progress: row.progress,
        );
        await _openDownloadJourney(
          t,
          _JourneyDownloads([row]),
          metrics: {row.logicalId!: row.progressViewFor(rejected)},
        );
        expect(find.text('-- / 16.8 MB'), findsOneWidget);
        expect(find.text('0.4 MB / 16.8 MB'), findsNothing);
        expect(find.text('0×  2%'), findsNothing);
        expect(find.widgetWithIcon(IconButton, Icons.play_arrow_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'unknown live sample keeps existing running row fallback',
      (t) async {
        final row = running('live-unknown');
        await _openDownloadJourney(
          t,
          _JourneyDownloads([row]),
          metrics: {
            'live-unknown': DownloadProgressData(
              taskId: row.id,
              progress: -1,
              status: TaskStatus.running,
            ),
          },
        );
        expect(find.text('0×  40%'), findsOneWidget);
        expect(find.widgetWithIcon(IconButton, Icons.pause_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'UI589 manga with an unread page total keeps the count without invented percent',
      (t) async {
        final item = _mangaDownload();
        final reading = DownloadItem(
          task: item.task,
          status: TaskStatus.running,
          progress: .30,
          item: item.item,
          chapter: item.chapter,
          mediaKind: item.mediaKind,
          completedPages: 7,
          timestamp: 9,
        );
        await _openDownloadJourney(t, _JourneyDownloads([reading]));
        expect(find.text('7/? صفحة'), findsOneWidget);
        expect(find.text('30%'), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
      },
    );

    final bulkControl = find.byKey(
      const ValueKey('downloads-pause-resume-all'),
    );
    testWidgets(
      'UI590 bulk pause rechecks a peer that was paused concurrently',
      (t) async {
        final started = Completer<void>();
        final first = running('pause-first');
        final peer = running('pause-peer');
        final n = _JourneyDownloads([
          first,
          peer,
        ], pauseAction: () => started.future);
        await _openDownloadJourney(t, n);
        await t.tap(bulkControl);
        await t.pump();
        expect(n.pausedIds, [first.id]);
        n.publish([
          first,
          _item(
            taskId: peer.id,
            timestamp: 2,
            logicalId: peer.logicalId,
            status: TaskStatus.paused,
          ),
        ]);
        await t.pump();
        started.complete();
        await t.pumpAndSettle();
        expect(n.pausedIds, [first.id]);
      },
    );

    testWidgets(
      'UI591 an already deleted peer is not addressed by a queued bulk action',
      (t) async {
        final started = Completer<void>();
        final first = running('queue-first');
        final removed = running('queue-removed');
        final third = running('queue-third');
        final n = _JourneyDownloads([
          first,
          removed,
          third,
        ], pauseAction: () => started.future);
        await _openDownloadJourney(t, n);
        await t.tap(bulkControl);
        await t.pump();
        expect(n.pausedIds, [first.id]);
        n.publish([first, third]);
        await t.pump();
        started.complete();
        await t.pumpAndSettle();
        expect(n.pausedIds, [first.id, third.id]);
      },
    );

    testWidgets(
      'a user-initiated bulk pause finishes after leaving Downloads',
      (t) async {
        final started = Completer<void>();
        final items = [running('background-first'), running('background-peer')];
        final n = _JourneyDownloads(items, pauseAction: () => started.future);
        await _openDownloadJourney(t, n);
        await t.tap(bulkControl);
        await t.pump();
        expect(n.pausedIds, [items.first.id]);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('فتح التنزيلات'), findsOneWidget);
        started.complete();
        await t.pumpAndSettle();
        expect(n.pausedIds, items.map((item) => item.id));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI592 completing a failed bulk removal does not toast over a different screen',
      (t) async {
        final hold = Completer<void>();
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        final n = _JourneyDownloads(
          [running()],
          removeAction: () => hold.future,
          removeResult: false,
        );
        await _openDownloadJourney(t, n, notifications: notifications);
        await t.tap(find.byKey(const ValueKey('downloads-delete-all')));
        await t.pumpAndSettle();
        await t.tap(find.text('حذف').hitTestable());
        await t.pumpAndSettle();
        expect(n.removeCalls, 1);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('فتح التنزيلات'), findsOneWidget);
        hold.complete();
        await t.pump();
        expect(notifications.toasts, isEmpty);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI593 movie and series archives keep independent TMDB namespaces',
      (t) async {
        DownloadItem saved(
          String id,
          String title,
          MultimediaContentType type,
        ) => _item(
          taskId: id,
          timestamp: 1,
          logicalId: id,
          media: MultimediaItem(
            title: title,
            url: 'https://animewitcher.test/$id',
            posterUrl: '',
            contentType: type,
            provider: 'shared-library-provider',
            tmdbId: 23,
          ),
        );
        await _openDownloadJourney(
          t,
          _JourneyDownloads([
            saved('movie23', 'فيلم بنفس الرقم', MultimediaContentType.movie),
            saved('series23', 'مسلسل بنفس الرقم', MultimediaContentType.series),
          ]),
        );
        await openArchive(t);
        expect(find.text('فيلم بنفس الرقم'), findsOneWidget);
        expect(find.text('مسلسل بنفس الرقم'), findsOneWidget);
      },
    );

    testWidgets(
      'UI594 an archived folder with missing chapter metadata stays manageable',
      (t) async {
        final valid = _mangaDownload();
        final missing = DownloadItem(
          task: valid.task,
          status: valid.status,
          progress: valid.progress,
          item: valid.item,
          mediaKind: DownloadMediaKind.mangaChapter,
          timestamp: valid.timestamp,
        );
        final n = _JourneyDownloads([missing]);
        await _openDownloadJourney(t, n, chapters: true);
        await openArchive(t);
        await t.tap(find.text(valid.item.title));
        await t.pumpAndSettle();
        expect(find.text('بيانات الفصل غير متوفرة'), findsOneWidget);
        await t.tap(find.text('بيانات الفصل غير متوفرة'));
        await t.pumpAndSettle();
        expect(find.byType(DownloadsScreen), findsOneWidget);
        expect(find.byTooltip('حذف الفصل'), findsOneWidget);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI603 Escape clears the download dock without leaving the route',
      (t) async {
        final row = running();
        await _openDownloadJourney(t, _JourneyDownloads([row]));
        await t.longPress(find.byKey(ValueKey(row.id)));
        await t.pumpAndSettle();
        final selection = find.byKey(const ValueKey('downloads-selection-bar'));
        expect(selection, findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(selection, findsNothing);
        expect(find.byType(DownloadsScreen), findsOneWidget);
        expect(find.byKey(ValueKey(row.id)), findsOneWidget);
      },
    );

    testWidgets(
      'UI604 Shift-F10 selects the focused download without a pointer',
      (t) async {
        final row = running();
        final n = _JourneyDownloads([row]);
        await _openDownloadJourney(t, n);
        final target = t.element(find.byKey(ValueKey(row.id)));
        bool focusedRow() {
          var matches = false;
          FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
            e,
          ) {
            if (e == target) matches = true;
            return !matches;
          });
          return matches;
        }

        for (var i = 0; i < 20 && !focusedRow(); i++) {
          await t.sendKeyEvent(LogicalKeyboardKey.tab);
          await t.pump();
        }
        expect(focusedRow(), isTrue);
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        try {
          await t.sendKeyEvent(LogicalKeyboardKey.f10);
        } finally {
          await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsOneWidget,
        );
        expect(n.pausedIds, isEmpty);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'UI609 interrupted bulk control reports indeterminate remaining jobs',
      (t) async {
        final hold = Completer<void>();
        final first = running('verified-first');
        final peer = running('unverified-peer');
        final notifications = NotificationService();
        addTearDown(() {
          notifications.clearToasts();
          notifications.dispose();
        });
        final n = _JourneyDownloads([
          first,
          peer,
        ], pauseAction: () => hold.future);
        await _openDownloadJourney(t, n, notifications: notifications);
        await t.tap(bulkControl);
        await t.pump();
        expect(n.pausedIds, [first.id]);
        n.failQueue();
        await t.pump();
        hold.complete();
        await t.pumpAndSettle();
        expect(n.pausedIds, [first.id]);
        expect(
          notifications.toasts.single.message,
          'تعذّر التحقق من حالة 1 من التنزيلات. افتح القائمة وحاول مجددًا.',
        );
        expect(find.text('تعذر عرض قائمة التنزيلات'), findsOneWidget);
      },
    );

    testWidgets(
      'UI610 a large archived group finds the retained last poster with one path read',
      (t) async {
        final oldPaths = PathProviderPlatform.instance;
        final observed = _ArchiveArtworkPaths(_artworkFixtureRoot.path);
        PathProviderPlatform.instance = observed;
        addTearDown(() => PathProviderPlatform.instance = oldPaths);
        const count = 35;
        const last = 'large-owned-34';
        final expected = await _retainJourneyPoster(t, last);
        await t.pumpWidget(
          _downloadsApp([
            for (var i = 0; i < count; i++)
              _item(
                taskId: 'large-task-$i',
                timestamp: i,
                logicalId: 'large-owned-$i',
              ),
          ], progressData: const {}),
        );
        await t.pumpAndSettle();
        await openArchive(t);
        await _awaitArtworkLookups(t);
        final owned = find.byWidgetPredicate(
          (w) =>
              w is Image &&
              (w.image is FileImage ||
                  (w.image is ResizeImage &&
                      (w.image as ResizeImage).imageProvider is FileImage)),
        );
        final image = t.widget<Image>(owned).image;
        final url = image is FileImage
            ? image.file.path
            : ((image as ResizeImage).imageProvider as FileImage).file.path;
        expect(url, expected.path);
        debugPrint(
          'UI610_ARCHIVE_ART members=$count support_reads=${observed.reads}',
        );
        expect(observed.reads, 1);
      },
    );

    testWidgets(
      'UI611 verified sibling artwork can cover the group during a slow retained read',
      (t) async {
        final hold = Completer<void>();
        final oldPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _ArchiveArtworkPaths(
          _artworkFixtureRoot.path,
          hold: hold.future,
        );
        addTearDown(() {
          if (!hold.isCompleted) hold.complete();
          PathProviderPlatform.instance = oldPaths;
        });
        const siblingId = 'slower-poster-sibling';
        const siblingPoster = 'https://archive.invalid/verified-sibling.png';
        await _retainJourneyPoster(t, siblingId);
        final sibling = DownloadItem(
          task: _task(taskId: 'slow-sibling-task', filename: '2.mp4'),
          status: TaskStatus.complete,
          progress: 1,
          item: _blackTorch().copyWith(posterUrl: siblingPoster),
          logicalId: siblingId,
          artworkMetadataVerified: true,
          timestamp: 2,
        );
        await t.pumpWidget(
          _downloadsApp([
            _item(
              taskId: 'first-no-poster',
              timestamp: 1,
              logicalId: 'first-no-poster',
            ),
            sibling,
          ], progressData: const {}),
        );
        await t.pumpAndSettle();
        await openArchive(t, settle: false);
        await t.pump(const Duration(milliseconds: 75));
        expect(
          find.byWidgetPredicate(
            (w) => w is CachedNetworkImage && w.imageUrl == siblingPoster,
          ),
          findsOneWidget,
        );
        hold.complete();
        await _awaitArtworkLookups(t);
        expect(
          find.byWidgetPredicate(
            (w) => w is CachedNetworkImage && w.imageUrl == siblingPoster,
          ),
          findsNothing,
        );
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'UI612 leaving a pending archive lookup does not start a later repair',
      (t) async {
        final hold = Completer<void>();
        final oldPaths = PathProviderPlatform.instance;
        final observed = _ArchiveArtworkPaths(
          _artworkFixtureRoot.path,
          hold: hold.future,
        );
        PathProviderPlatform.instance = observed;
        addTearDown(() {
          if (!hold.isCompleted) hold.complete();
          PathProviderPlatform.instance = oldPaths;
        });
        final row = DownloadItem(
          task: _task(taskId: 'abandoned-read', filename: 'late.mp4'),
          status: TaskStatus.complete,
          progress: 1,
          item: _blackTorch(),
          timestamp: 1,
          logicalId: 'abandoned-read',
          artworkMetadataVerified: true,
        );
        await t.pumpWidget(_downloadsApp([row], progressData: const {}));
        await t.pumpAndSettle();
        await openArchive(t);
        final pending = t
            .widget<FutureBuilder<File?>>(
              find.byWidgetPredicate((w) => w is FutureBuilder<File?>),
            )
            .future!;
        expect(observed.reads, 1);
        await t.pumpWidget(const SizedBox.shrink());
        hold.complete();
        await pumpUntilFuture(t, pending, 'abandoned archive lookup');
        expect(observed.reads, 1);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'UI613 a retained poster that cannot decode uses its normal fallback',
      (t) async {
        await _prepareArtworkStorage(t);
        const id = 'truncated-owned-group-poster';
        const url = 'https://archive.invalid/decode-fallback.png';
        final damaged = await _retainJourneyPoster(t, id);
        final bytes = await t.runAsync(() async {
          final original = await damaged.readAsBytes();
          await damaged.writeAsBytes(original.sublist(0, 35));
          return damaged.length();
        });
        expect(bytes, 35);
        final row = _item(
          taskId: id,
          timestamp: 1,
          logicalId: id,
          media: _blackTorch().copyWith(posterUrl: url),
        );
        await t.pumpWidget(_downloadsApp([row], progressData: const {}));
        await t.pumpAndSettle();
        await openArchive(t);
        await _awaitArtworkLookups(t);
        final normalFallback = find.byWidgetPredicate(
          (w) => w is CachedNetworkImage && w.imageUrl == url,
        );
        await _pumpEpisodeArtRealTime(
          t,
          () =>
              normalFallback.evaluate().isNotEmpty ||
              find.byIcon(Icons.movie_outlined).evaluate().isNotEmpty,
        );
        expect(normalFallback, findsOneWidget);
        expect(await t.runAsync(damaged.length), 35);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(seconds: 11));
      },
    );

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
        expect(find.text('0×  40%'), findsOneWidget);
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
