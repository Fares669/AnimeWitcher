part of 'downloads_tab_test.dart';

// The navigated screen receives synthetic replacement rows. Selection and
// commands stop at the fake notifier: no transfer, playback, or file removal.
void downloadsIdentityGuardCases() {
  group('Download identity', () {
    final dock = find.byKey(const ValueKey('downloads-selection-bar'));
    final bulkPause = find.byKey(const ValueKey('downloads-pause-resume-all'));
    final deleteAll = find.byKey(const ValueKey('downloads-delete-all'));
    DownloadItem job(
      String id, {
      String? logical,
      int clock = 1,
      TaskStatus status = TaskStatus.running,
    }) => _item(
      taskId: id,
      timestamp: clock,
      logicalId: logical ?? id,
      status: status,
    );
    DownloadItem saved([String logical = 'original']) =>
        job('archive-slot', logical: logical, status: TaskStatus.complete);
    DownloadItem legacy(String path) => DownloadItem(
      task: _task(taskId: 'legacy-slot', filename: 'legacy.mp4'),
      status: TaskStatus.complete,
      progress: 1,
      timestamp: 1,
      item: _blackTorch(),
      episode: _episode9(),
      destinationPath: path,
    );
    NotificationService messages() {
      final sink = NotificationService();
      addTearDown(() {
        sink.clearToasts();
        sink.dispose();
      });
      return sink;
    }

    Future<void> tap(WidgetTester t, Finder target) async {
      await t.tap(target.hitTestable());
      await t.pumpAndSettle();
    }

    Future<void> select(WidgetTester t, String id) async {
      await t.longPress(find.byKey(ValueKey(id)).hitTestable());
      await t.pumpAndSettle();
      expect(dock, findsOneWidget);
    }

    Future<void> archive(
      WidgetTester t,
      _JourneyDownloads n, {
      NotificationService? sink,
    }) async {
      await _openDownloadJourney(t, n, notifications: sink);
      await tap(t, find.text('المكتملة'));
      await tap(t, find.text('Black Torch'));
    }

    Future<void> confirm(WidgetTester t, [String label = 'حذف']) async {
      await tap(
        t,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, label),
        ),
      );
    }

    testWidgets(
      'A reused queue slot cannot inherit a different job selection',
      (t) async {
        final n = _JourneyDownloads([job('slot')]);
        await _openDownloadJourney(t, n);
        await select(t, 'slot');
        n.publish([job('slot', logical: 'different-work')]);
        await t.pumpAndSettle();
        expect(dock, findsNothing);
        expect(
          find.byKey(const ValueKey('slot')).hitTestable(),
          findsOneWidget,
        );
        n.publish([job('slot')]);
        await t.pumpAndSettle();
        expect(dock, findsNothing);
        expect(n.removeCalls, 0);
      },
    );

    testWidgets(
      'Reusing the archive task key does not select a replacement episode',
      (t) async {
        final n = _JourneyDownloads([saved()]);
        await archive(t, n);
        await select(t, 'archive-slot');
        n.publish([saved('replacement')]);
        await t.pumpAndSettle();
        final row = t.widget<CompletedDownloadEpisodeCard>(
          find.byKey(const ValueKey('archive-slot')),
        );
        expect(row.selected, isFalse);
        expect(dock, findsNothing);
      },
    );

    testWidgets(
      'A legacy archive relocation requires a fresh selection even without a logical ID',
      (t) async {
        final n = _JourneyDownloads([legacy('/fixture/first.mp4')]);
        await archive(t, n);
        await select(t, 'legacy-slot');
        n.publish([legacy('/fixture/other.mp4')]);
        await t.pumpAndSettle();
        expect(dock, findsNothing);
        expect(find.byTooltip('حذف الحلقة').hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'Replacing only one of two selected jobs leaves the unaffected action available',
      (t) async {
        final peer = job('stable');
        final n = _JourneyDownloads([job('slot'), peer]);
        await _openDownloadJourney(t, n);
        await select(t, 'slot');
        final row = find.byKey(const ValueKey('stable'));
        await t.tapAt(t.getTopLeft(row.hitTestable()) + const Offset(28, 24));
        await t.pumpAndSettle();
        expect(
          find.descendant(of: dock, matching: find.text('2 محدد')),
          findsOneWidget,
        );
        n.publish([job('slot', logical: 'other'), peer]);
        await t.pumpAndSettle();
        await tap(
          t,
          find.descendant(
            of: dock,
            matching: find.widgetWithText(FilledButton, 'إيقاف'),
          ),
        );
        expect(n.pausedIds, ['stable']);
      },
    );

    testWidgets(
      'A fresh progress projection and a status change preserve the selected transfer',
      (t) async {
        final n = _JourneyDownloads([job('slot')]);
        await _openDownloadJourney(t, n);
        await select(t, 'slot');
        n.publish([job('slot', clock: 42, status: TaskStatus.paused)]);
        await t.pumpAndSettle();
        await tap(
          t,
          find.descendant(
            of: dock,
            matching: find.widgetWithText(FilledButton, 'إكمال'),
          ),
        );
        expect(n.resumedIds, ['slot']);
        expect(n.pausedIds, isEmpty);
      },
    );

    testWidgets(
      'A queued Pause All cannot target a replacement after the position cache goes stale',
      (t) async {
        final gate = Completer<void>();
        final first = job('first');
        final last = job('last');
        final n = _JourneyDownloads([
          first,
          job('slot'),
          last,
        ], pauseAction: () => gate.future);
        await _openDownloadJourney(t, n);
        await t.tap(bulkPause.hitTestable());
        await t.pump();
        expect(n.pausedIds, ['first']);
        n.publish([last, first, job('slot', logical: 'replacement')]);
        await t.pump();
        gate.complete();
        await t.pumpAndSettle();
        expect(n.pausedIds, ['first', 'last']);
      },
    );

    testWidgets(
      'A delayed Resume All command cannot start a replacement that reused the same index',
      (t) async {
        final n = _JourneyDownloads([job('slot', status: TaskStatus.paused)]);
        await _openDownloadJourney(t, n);
        final resume = t.widget<FilledButton>(bulkPause).onPressed!;
        n.publish([
          job('slot', logical: 'replacement', status: TaskStatus.paused),
        ]);
        await t.pumpAndSettle();
        resume();
        await t.pumpAndSettle();
        expect(n.resumedIds, isEmpty);
      },
    );

    testWidgets(
      'A pending bulk delete cannot submit an obsolete replacement snapshot',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads([job('slot')]);
        await _openDownloadJourney(t, n, notifications: sink);
        await tap(t, deleteAll);
        n.publish([job('slot', logical: 'another-season')]);
        await t.pumpAndSettle();
        await confirm(t);
        expect(n.removeCalls, 0);
        expect(
          sink.toasts.single.message,
          'تغيّرت قائمة التنزيلات. راجع اختيارك وحاول مجددًا.',
        );
        expect(
          find.byKey(const ValueKey('slot')).hitTestable(),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'No destructive command is dispatched if recovery replaces the active list before confirmation',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads([job('slot')]);
        await _openDownloadJourney(t, n, notifications: sink);
        await tap(t, deleteAll);
        n.retainError();
        await t.pumpAndSettle();
        await confirm(t);
        expect(n.removeCalls, 0);
        expect(sink.toasts, hasLength(1));
      },
    );

    testWidgets(
      'The archived row checks its identity again when a delete prompt returns',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads([saved()]);
        await archive(t, n, sink: sink);
        await tap(t, find.byTooltip('حذف الحلقة'));
        n.publish([saved('replacement')]);
        await t.pumpAndSettle();
        await confirm(t);
        expect(n.removeCalls, 0);
        expect(sink.toasts, hasLength(1));
        expect(find.byKey(const ValueKey('archive-slot')), findsOneWidget);
      },
    );

    testWidgets(
      'Series delete refuses a legacy path replacement while confirmation is open',
      (t) async {
        final sink = messages();
        final n = _JourneyDownloads([legacy('/fixture/old.mp4')]);
        await archive(t, n, sink: sink);
        await tap(t, find.byTooltip('حذف تنزيلات Black Torch'));
        n.publish([legacy('/fixture/new.mp4')]);
        await t.pumpAndSettle();
        await confirm(t, 'حذف الكل');
        expect(n.removedBatches, isEmpty);
        expect(sink.toasts, hasLength(1));
      },
    );

    testWidgets(
      'An extra episode arriving during confirmation is not part of the approved deletion',
      (t) async {
        final original = saved();
        final n = _JourneyDownloads([original]);
        await archive(t, n);
        await tap(t, find.byTooltip('حذف تنزيلات Black Torch'));
        n.publish([
          original,
          _itemTen(
            taskId: 'incoming',
            timestamp: 2,
            status: TaskStatus.complete,
          ),
        ]);
        await t.pumpAndSettle();
        await confirm(t, 'حذف الكل');
        expect(n.removedBatches, [
          ['archive-slot'],
        ]);
      },
    );

    testWidgets(
      'An optimistic archive-row removal rollback is explained on the still-visible archive',
      (t) async {
        final sink = messages();
        final gate = Completer<void>();
        final n = _JourneyDownloads([saved()], removeAction: () => gate.future);
        await archive(t, n, sink: sink);
        await tap(t, find.byTooltip('حذف الحلقة'));
        await confirm(t);
        expect(n.removeCalls, 1);
        n.publish([]);
        await t.pumpAndSettle();
        n.publish([saved()]);
        await t.pumpAndSettle();
        gate.completeError(StateError('File still in use'));
        await t.pumpAndSettle();
        expect(sink.toasts.single.message, 'File still in use');
      },
    );
  });
}
