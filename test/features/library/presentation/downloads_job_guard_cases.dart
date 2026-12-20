part of 'downloads_tab_test.dart';

class _HeldQueueRetryDownloads extends _JourneyDownloads {
  _HeldQueueRetryDownloads(super.items);

  final firstRetry = Completer<void>();

  @override
  Future<void> retryDownload(String taskId) {
    retriedIds.add(taskId);
    return retriedIds.length == 1 ? firstRetry.future : Future<void>.value();
  }
}

// Use the same navigated, local-only queue as the archive interaction tests.
// These checks use synthetic items and errors; no download or playback starts.
void downloadsJobGuardCases() {
  group('Download feedback', () {
    setUpAll(() async {
      await TestFonts.loadFamily(AppTheme.appFontFamily, [
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
          'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
      ]);
    });
    const jobId = 'running-fixture';
    DownloadItem job([
      TaskStatus status = TaskStatus.running,
      String logicalId = jobId,
    ]) => _item(
      taskId: jobId,
      timestamp: 1,
      status: status,
      logicalId: logicalId,
    );
    final pause = find.widgetWithIcon(IconButton, Icons.pause_rounded);
    final remove = find.widgetWithIcon(
      IconButton,
      Icons.delete_outline_rounded,
    );
    NotificationService messages() {
      final sink = NotificationService();
      addTearDown(() {
        sink.clearToasts();
        sink.dispose();
      });
      return sink;
    }

    Future<void> startDelete(WidgetTester t) async {
      await t.tap(remove.hitTestable());
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'حذف').hitTestable());
      await t.pumpAndSettle();
    }

    Future<void> cover(WidgetTester t) async {
      unawaited(
        Navigator.of(t.element(find.byType(DownloadsScreen))).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    testWidgets(
      'a failed delete never interrupts the screen opened over the queue',
      (t) async {
        final finish = Completer<void>();
        final sink = messages();
        final n = _JourneyDownloads([job()], removeAction: () => finish.future);
        await _openDownloadJourney(t, n, notifications: sink);
        await startDelete(t);
        expect(n.removeCalls, 1);
        await cover(t);
        finish.completeError(StateError('File still in use'));
        await t.pumpAndSettle();
        expect(find.text('صفحة أخرى'), findsOneWidget);
        expect(sink.toasts, isEmpty);
        Navigator.of(t.element(find.text('صفحة أخرى'))).pop();
        await t.pumpAndSettle();
        expect(t.widget<IconButton>(remove.hitTestable()).onPressed, isNotNull);
      },
    );
    testWidgets(
      'a failed delete from the inactive queue stays off the archive',
      (t) async {
        final finish = Completer<void>();
        final sink = messages();
        final n = _JourneyDownloads([
          job(),
          _item(taskId: 'saved', timestamp: 0, logicalId: 'saved'),
        ], removeAction: () => finish.future);
        await _openDownloadJourney(t, n, notifications: sink);
        await startDelete(t);
        await t.tap(find.text('المكتملة'));
        await t.pumpAndSettle();
        expect(find.text('Black Torch').hitTestable(), findsOneWidget);
        finish.completeError(StateError('File still in use'));
        await t.pumpAndSettle();
        expect(sink.toasts, isEmpty);
      },
    );
    testWidgets(
      'file removal failures explain the action, not the storage directory',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads(
          [job()],
          removeAction: () async => throw const FileSystemException(
            'not writable',
            '/test-fixture/owner/episode.mp4',
          ),
        );
        await _openDownloadJourney(t, n, notifications: sink);
        await startDelete(t);
        expect(sink.toasts.single.message, 'تعذّر حذف التنزيل. حاول مرة أخرى.');
        expect(n.removeCalls, 1);
        expect(t.widget<IconButton>(pause).onPressed, isNotNull);
      },
    );
    testWidgets('pause errors never surface a signed media URL', (t) async {
      final sink = messages();
      final n = _JourneyDownloads(
        [job()],
        pauseAction: () async => throw StateError(
          'request https://media.invalid/fixture?signature=test rejected',
        ),
      );
      await _openDownloadJourney(t, n, notifications: sink);
      await t.tap(pause);
      await t.pumpAndSettle();
      expect(
        sink.toasts.single.message,
        'تعذّر إيقاف التنزيل مؤقتًا. حاول مرة أخرى.',
      );
      expect(n.pausedIds, [jobId]);
    });
    testWidgets(
      'retry suppresses a native multi-line response and remains available',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads([
          job(TaskStatus.failed),
        ], retryError: StateError('Request failed\nNative trace fixture'));
        await _openDownloadJourney(t, n, notifications: sink);
        final retry = find.byTooltip('إعادة المحاولة');
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(n.retriedIds, [jobId]);
        expect(
          sink.toasts.single.message,
          'تعذّرت إعادة التنزيل. حاول مرة أخرى.',
        );
        expect(
          t
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.refresh_rounded),
              )
              .onPressed,
          isNotNull,
        );
      },
    );
    testWidgets(
      'pending row Retry stays owned and reports its failure after a tab round trip',
      (t) async {
        const failedId = 'held-failed-episode';
        const peerId = 'other-paused-episode';
        final failed = _item(
          taskId: failedId,
          timestamp: 1,
          status: TaskStatus.failed,
          logicalId: 'held-failed-episode-v2',
        );
        final peer = _itemTen(
          taskId: peerId,
          timestamp: 2,
          status: TaskStatus.paused,
        );
        final saved = _item(
          taskId: 'already-saved-episode',
          timestamp: 3,
          status: TaskStatus.complete,
          logicalId: 'already-saved-episode-v2',
          metaData: 'episode://already-saved',
          episode: Episode(
            name: 'الحلقة 11',
            url: 'episode://already-saved',
            episode: 11,
            season: 1,
          ),
        );
        final n = _HeldQueueRetryDownloads([failed, peer, saved]);
        final sink = messages();
        await _openDownloadJourney(t, n, notifications: sink);
        final l10n = AppLocalizations.of(
          t.element(find.byType(DownloadsScreen)),
        )!;
        Finder inRow(String id, Finder action) => find
            .descendant(of: find.byKey(ValueKey(id)), matching: action)
            .hitTestable();
        final retry = inRow(
          failedId,
          find.widgetWithIcon(IconButton, Icons.refresh_rounded),
        );
        final resume = inRow(
          peerId,
          find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
        );
        final pending = n.firstRetry;
        try {
          expect(retry, findsOneWidget);
          await t.tap(retry);
          await t.pumpAndSettle();
          expect(n.retriedIds, [failedId]);
          expect(t.widget<IconButton>(retry).onPressed, isNull);

          await t.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
          await t.pumpAndSettle();
          expect(retry, findsNothing);
          await t.tap(find.text(saved.item.title).hitTestable());
          await t.pumpAndSettle();
          expect(find.byKey(ValueKey(saved.id)).hitTestable(), findsOneWidget);

          await t.tap(find.text(l10n.downloads).hitTestable());
          await t.pumpAndSettle();
          expect(retry, findsOneWidget);
          expect(resume, findsOneWidget);
          expect(pending.isCompleted, isFalse);
          final reenabled = t.widget<IconButton>(retry).onPressed != null;
          await _journeyShot(t, 'queue-retry-returned-pending');

          await t.tap(retry);
          await t.pumpAndSettle();
          final callsWhilePending = List<String>.of(n.retriedIds);
          await t.tap(resume);
          await t.pumpAndSettle();
          expect(n.resumedIds, [peerId]);
          expect(n.removeCalls, 0);

          pending.completeError(
            StateError('Request failed\nNative trace fixture'),
          );
          await t.pumpAndSettle();
          final feedback = sink.toasts.map((toast) => toast.message).toList();
          final reactivated = t.widget<IconButton>(retry).onPressed != null;
          debugPrint(
            'QUEUE_RETRY_TAB reenabled=$reenabled calls=$callsWhilePending '
            'feedback=$feedback restored=$reactivated',
          );
          expect(t.widget<IconButton>(retry).onPressed, isNotNull);
          expect(
            reenabled,
            isFalse,
            reason: 'Retry still owns the same active task',
          );
          expect(callsWhilePending, [failedId]);
          expect(feedback, ['تعذّرت إعادة التنزيل. حاول مرة أخرى.']);
          await t.tap(retry);
          await t.pumpAndSettle();
          expect(n.retriedIds, [failedId, failedId]);
          expect(t.takeException(), isNull);
        } finally {
          if (!pending.isCompleted) pending.complete();
        }
      },
    );
    testWidgets('a queue Retry fails silently while Completed is current', (
      t,
    ) async {
      final n = _HeldQueueRetryDownloads([
        job(TaskStatus.failed),
        _item(taskId: 'already-saved', timestamp: 2, logicalId: 'saved-v2'),
      ]);
      final sink = messages();
      await _openDownloadJourney(
        t,
        n,
        notifications: sink,
        locale: const Locale('en'),
      );
      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadsScreen)),
      )!;
      final retry = find
          .widgetWithIcon(IconButton, Icons.refresh_rounded)
          .hitTestable();
      final pending = n.firstRetry;
      try {
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(n.retriedIds, [jobId]);

        await t.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
        await t.pump(const Duration(milliseconds: 16));
        pending.completeError(StateError('Offline\nTransport fixture'));
        await t.pumpAndSettle();

        expect(find.text('Black Torch').hitTestable(), findsOneWidget);
        expect(retry, findsNothing);
        expect(sink.toasts, isEmpty);
        expect(n.removeCalls, 0);
        await t.tap(find.text(l10n.downloads).hitTestable());
        await t.pumpAndSettle();
        expect(t.widget<IconButton>(retry).onPressed, isNotNull);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(n.retriedIds, [jobId, jobId]);
        expect(t.takeException(), isNull);
      } finally {
        if (!pending.isCompleted) pending.complete();
      }
    });
    testWidgets(
      'a new queue task generation does not inherit the previous Retry',
      (t) async {
        final failed = job(TaskStatus.failed);
        final replacement = _item(
          taskId: 'new-generation',
          status: TaskStatus.failed,
          timestamp: failed.timestamp,
          logicalId: failed.logicalId,
        );
        final n = _HeldQueueRetryDownloads([failed]);
        final sink = messages();
        await _openDownloadJourney(t, n, notifications: sink);
        final retry = find
            .widgetWithIcon(IconButton, Icons.refresh_rounded)
            .hitTestable();
        final pending = n.firstRetry;
        try {
          await t.tap(retry);
          await t.pumpAndSettle();
          expect(n.retriedIds, [failed.id]);
          n.publish([replacement]);
          await t.pumpAndSettle();

          expect(find.byKey(ValueKey(failed.id)), findsNothing);
          expect(
            find.byKey(ValueKey(replacement.id)).hitTestable(),
            findsOneWidget,
          );
          expect(t.widget<IconButton>(retry).onPressed, isNotNull);
          await t.tap(retry);
          await t.pumpAndSettle();

          pending.completeError(StateError('Old command\nTransport fixture'));
          await t.pumpAndSettle();
          expect(n.retriedIds, [failed.id, replacement.id]);
          expect(sink.toasts, isEmpty);
          expect(n.removeCalls, 0);
          expect(t.takeException(), isNull);
        } finally {
          if (!pending.isCompleted) pending.complete();
        }
      },
    );
    testWidgets(
      'resume replaces a blank service error with the localized action',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads([
          job(TaskStatus.paused),
        ], resumeError: StateError('  '));
        await _openDownloadJourney(t, n, notifications: sink);
        await t.tap(find.widgetWithIcon(IconButton, Icons.play_arrow_rounded));
        await t.pumpAndSettle();
        expect(n.resumedIds, [jobId]);
        expect(
          sink.toasts.single.message,
          'تعذّر استئناف التنزيل. حاول مرة أخرى.',
        );
      },
    );
    testWidgets(
      'an ordinary Arabic status remains more useful than generic feedback',
      (t) async {
        const reason = 'المساحة المتاحة غير كافية.';
        final sink = messages();
        final n = _JourneyDownloads([
          job(),
        ], removeAction: () async => throw StateError(reason));
        await _openDownloadJourney(t, n, notifications: sink);
        await startDelete(t);
        expect(sink.toasts.single.message, reason);
      },
    );
    testWidgets(
      'a delayed pause cannot control a transfer which is already paused',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        final stale = t.widget<IconButton>(pause).onPressed!;
        n.publish([job(TaskStatus.paused)]);
        await t.pumpAndSettle();
        expect(
          find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
          findsOneWidget,
        );
        stale();
        await t.pumpAndSettle();
        expect(n.pausedIds, isEmpty);
        await t.tap(find.widgetWithIcon(IconButton, Icons.play_arrow_rounded));
        await t.pumpAndSettle();
        expect(n.resumedIds, [jobId]);
      },
    );
    testWidgets(
      'a queued key action cannot mutate the list after selection starts',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        final stale = t.widget<IconButton>(pause).onPressed!;
        await t.longPress(find.text('Black Torch'));
        await t.pumpAndSettle();
        expect(pause, findsNothing);
        stale();
        await t.pumpAndSettle();
        expect(n.pausedIds, isEmpty);
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'a covered queue cannot place its deletion dialog on another route',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        final stale = t.widget<IconButton>(remove).onPressed!;
        await cover(t);
        stale();
        await t.pumpAndSettle();
        expect(find.widgetWithText(FilledButton, 'حذف'), findsNothing);
        expect(n.removeCalls, 0);
      },
    );
    testWidgets(
      'a confirmed deletion does not target a replacement logical download',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        await t.tap(remove);
        await t.pumpAndSettle();
        n.publish([job(TaskStatus.running, 'different-media')]);
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'حذف'));
        await t.pumpAndSettle();
        expect(n.removeCalls, 0);
        await startDelete(t);
        expect(n.removeCalls, 1);
      },
    );
    testWidgets(
      'a progress update must not invalidate an ordinary active confirmation',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        await t.tap(remove);
        await t.pumpAndSettle();
        n.publish([job(TaskStatus.paused)]);
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'حذف'));
        await t.pumpAndSettle();
        expect(n.removeCalls, 1);
        expect(n.pauseCalls, 0);
      },
    );
    testWidgets(
      'a restored optimistic deletion is explained on the original foreground tab',
      (t) async {
        final finish = Completer<void>();
        final sink = messages();
        final row = job();
        final n = _JourneyDownloads([row], removeAction: () => finish.future);
        await _openDownloadJourney(t, n, notifications: sink);
        await startDelete(t);
        n.publish([]);
        await t.pumpAndSettle();
        expect(pause, findsNothing);
        n.publish([row]);
        await t.pumpAndSettle();
        finish.completeError(StateError('File still in use'));
        await t.pumpAndSettle();
        expect(sink.toasts.single.message, 'File still in use');
        expect(remove.hitTestable(), findsOneWidget);
      },
    );
    testWidgets(
      'an outgoing row can no longer invoke a pending keyboard command',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        final stale = t.widget<IconButton>(pause).onPressed!;
        n.publish([]);
        await t.pumpAndSettle();
        expect(pause, findsNothing);
        stale();
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(n.pausedIds, isEmpty);
      },
    );
    testWidgets(
      'an outgoing row cannot reopen a deletion prompt after its transfer was removed',
      (t) async {
        final n = _JourneyDownloads([job()]);
        await _openDownloadJourney(t, n);
        final stale = t.widget<IconButton>(remove).onPressed!;
        n.publish([]);
        await t.pumpAndSettle();
        expect(remove, findsNothing);
        stale();
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.widgetWithText(FilledButton, 'حذف'), findsNothing);
        expect(n.removeCalls, 0);
      },
    );
  });
}
