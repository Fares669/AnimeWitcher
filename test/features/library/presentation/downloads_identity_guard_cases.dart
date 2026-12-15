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
    group('Command ownership', () {
      final clear = find.byKey(const ValueKey('downloads-clear-selection'));
      final selectAll = find.byKey(const ValueKey('downloads-select-all'));
      final singlePause = find.widgetWithIcon(IconButton, Icons.pause_rounded);
      final groupDelete = find.byTooltip('حذف تنزيلات Black Torch');
      Finder selectedAction(String label) => find.descendant(
        of: dock,
        matching: find.widgetWithText(FilledButton, label),
      );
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

      Future<void> startSeriesDelete(WidgetTester t) async {
        await tap(t, groupDelete);
        await confirm(t, 'حذف الكل');
      }

      IconButton header(WidgetTester t) => t.widget<IconButton>(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'حذف تنزيلات Black Torch',
        ),
      );
      testWidgets('A covered queue cannot start a background Pause All', (
        t,
      ) async {
        final n = _JourneyDownloads([job('first')]);
        await _openDownloadJourney(t, n);
        final old = t.widget<FilledButton>(bulkPause).onPressed!;
        await cover(t);
        old();
        await t.pumpAndSettle();
        expect(n.pausedIds, isEmpty);
        expect(find.text('صفحة أخرى'), findsOneWidget);
      });
      testWidgets(
        'An outgoing Delete All cannot reopen the queue or update disposed state',
        (t) async {
          final n = _JourneyDownloads([job('first')]);
          await _openDownloadJourney(t, n);
          final old = t.widget<FilledButton>(deleteAll).onPressed!;
          Navigator.of(t.element(find.byType(DownloadsScreen))).pop();
          await t.pumpAndSettle();
          old();
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          expect(find.byType(AlertDialog), findsNothing);
          expect(n.removeCalls, 0);
        },
      );
      testWidgets(
        'Queue-wide commands expire as soon as manual selection takes over',
        (t) async {
          final n = _JourneyDownloads([job('a'), job('b')]);
          await _openDownloadJourney(t, n);
          final old = t.widget<FilledButton>(bulkPause).onPressed!;
          await select(t, 'a');
          old();
          await t.pumpAndSettle();
          expect(n.pausedIds, isEmpty);
          await tap(t, selectedAction('إيقاف'));
          expect(n.pausedIds, ['a']);
        },
      );
      testWidgets(
        'An old selection cannot pause just one job after a second is checked',
        (t) async {
          final n = _JourneyDownloads([job('a'), job('b')]);
          await _openDownloadJourney(t, n);
          await select(t, 'a');
          final old = t
              .widget<FilledButton>(selectedAction('إيقاف'))
              .onPressed!;
          await tap(t, selectAll);
          old();
          await t.pumpAndSettle();
          expect(n.pausedIds, isEmpty);
          await tap(t, selectedAction('إيقاف'));
          expect(n.pausedIds, ['a', 'b']);
        },
      );
      testWidgets('Clearing a dock revokes its pending delete command', (
        t,
      ) async {
        final n = _JourneyDownloads([job('a')]);
        await _openDownloadJourney(t, n);
        await select(t, 'a');
        final old = t.widget<FilledButton>(selectedAction('حذف')).onPressed!;
        await tap(t, clear);
        old();
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(n.removeCalls, 0);
      });
      testWidgets(
        'Switching panes cannot leave an invisible queue action on the archive',
        (t) async {
          final n = _JourneyDownloads([job('a'), saved()]);
          await _openDownloadJourney(t, n);
          final old = t.widget<FilledButton>(bulkPause).onPressed!;
          await tap(t, find.text('المكتملة'));
          old();
          await t.pumpAndSettle();
          expect(n.pausedIds, isEmpty);
          expect(groupDelete, findsOneWidget);
        },
      );
      testWidgets(
        'A delayed Select All does not revive a dismissed selection dock',
        (t) async {
          final n = _JourneyDownloads([job('a'), job('b')]);
          await _openDownloadJourney(t, n);
          await select(t, 'a');
          final old = t.widget<IconButton>(selectAll).onPressed!;
          await tap(t, clear);
          old();
          await t.pumpAndSettle();
          expect(dock, findsNothing);
          expect(bulkPause.hitTestable(), findsOneWidget);
        },
      );
      testWidgets(
        'Delayed Clear cannot discard a new selection with the same count',
        (t) async {
          final n = _JourneyDownloads([job('a'), job('b')]);
          await _openDownloadJourney(t, n);
          await select(t, 'a');
          final old = t.widget<IconButton>(clear).onPressed!;
          await tap(t, clear);
          await select(t, 'b');
          old();
          await t.pumpAndSettle();
          expect(dock, findsOneWidget);
          await tap(t, selectedAction('إيقاف'));
          expect(n.pausedIds, ['b']);
        },
      );
      // These simulate a provider microtask before the next Flutter frame.
      testWidgets(
        'A pause reaching a recycled transfer before repaint is discarded',
        (t) async {
          final n = _JourneyDownloads([job('slot')]);
          await _openDownloadJourney(t, n);
          final old = t.widget<IconButton>(singlePause).onPressed!;
          n.publish([job('slot', logical: 'new')]);
          old();
          await t.pumpAndSettle();
          expect(n.pausedIds, isEmpty);
          await tap(t, singlePause);
          expect(n.pausedIds, ['slot']);
        },
      );
      testWidgets(
        'A pre-frame service status change cancels the obsolete Resume',
        (t) async {
          final n = _JourneyDownloads([
            job('owned', status: TaskStatus.paused),
          ]);
          await _openDownloadJourney(t, n);
          final old = t
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
              )
              .onPressed!;
          n.publish([job('owned')]);
          old();
          await t.pumpAndSettle();
          expect(n.resumedIds, isEmpty);
          expect(singlePause.hitTestable(), findsOneWidget);
        },
      );
      testWidgets(
        'A retained refresh error blocks retry before the recovery pane paints',
        (t) async {
          final n = _JourneyDownloads([
            job('retry', status: TaskStatus.failed),
          ]);
          await _openDownloadJourney(t, n);
          final old = t
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.refresh_rounded),
              )
              .onPressed!;
          n.retainError();
          old();
          await t.pumpAndSettle();
          expect(n.retriedIds, isEmpty);
        },
      );
      testWidgets(
        'Live progress may still supply a newer status for the current transport',
        (t) async {
          final n = _JourneyDownloads([job('current')]);
          await _openDownloadJourney(
            t,
            n,
            metrics: const {
              'current': DownloadProgressData(
                taskId: 'current',
                progress: .33,
                status: TaskStatus.paused,
              ),
            },
          );
          await tap(
            t,
            find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
          );
          expect(n.resumedIds, ['current']);
          expect(n.pausedIds, isEmpty);
        },
      );
      testWidgets(
        'A restored series gets one error even when its old header unmounted',
        (t) async {
          final sink = messages();
          final gate = Completer<void>();
          final n = _JourneyDownloads([
            saved(),
          ], removeAction: () => gate.future);
          await archive(t, n, sink: sink);
          await startSeriesDelete(t);
          expect(n.removedBatches, [
            ['archive-slot'],
          ]);
          n.publish([]);
          await t.pumpAndSettle();
          n.publish([saved()]);
          await t.pumpAndSettle();
          gate.completeError(StateError('Storage busy'));
          await t.pumpAndSettle();
          expect(sink.toasts.single.message, 'Storage busy');
          expect(groupDelete.hitTestable(), findsOneWidget);
        },
      );
      testWidgets(
        'An incomplete series result offers a retry without inventing a filesystem cause',
        (t) async {
          final sink = messages();
          final n = _JourneyDownloads([saved()], removeResult: false);
          await archive(t, n, sink: sink);
          await startSeriesDelete(t);
          expect(
            sink.toasts.single.message,
            'لم يكتمل حذف التنزيلات. حاول مجددًا.',
          );
          expect(header(t).onPressed, isNotNull);
        },
      );
      testWidgets(
        'An in-flight episode removal disables the competing series action',
        (t) async {
          final gate = Completer<void>();
          final n = _JourneyDownloads([
            saved(),
          ], removeAction: () => gate.future);
          await archive(t, n);
          await tap(t, find.byTooltip('حذف الحلقة'));
          await confirm(t);
          expect(n.removeCalls, 1);
          final disabled = header(t).onPressed == null;
          gate.complete();
          await t.pumpAndSettle();
          expect(disabled, isTrue);
          expect(header(t).onPressed, isNotNull);
        },
      );
      testWidgets(
        'A header rebuilt mid-removal re-enables after the episode finishes',
        (t) async {
          final gate = Completer<void>();
          final n = _JourneyDownloads([
            saved(),
          ], removeAction: () => gate.future);
          await archive(t, n);
          await tap(t, find.byTooltip('حذف الحلقة'));
          await confirm(t);
          n.publish([saved()]);
          await t.pumpAndSettle();
          expect(header(t).onPressed, isNull);
          gate.complete();
          await t.pumpAndSettle();
          expect(header(t).onPressed, isNotNull);
          await tap(t, groupDelete);
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(n.removeCalls, 1);
        },
      );
      testWidgets(
        'An archived episode must not open a confirmation over a different screen',
        (t) async {
          final n = _JourneyDownloads([saved()]);
          await archive(t, n);
          final old = t
              .widget<CompletedDownloadEpisodeCard>(
                find.byKey(const ValueKey('archive-slot')),
              )
              .onDelete;
          await cover(t);
          old();
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(n.removeCalls, 0);
        },
      );
      testWidgets(
        'An old group trash command cannot override a new episode selection',
        (t) async {
          final n = _JourneyDownloads([saved()]);
          await archive(t, n);
          final old = header(t).onPressed!;
          await select(t, 'archive-slot');
          old();
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(dock, findsOneWidget);
          expect(n.removeCalls, 0);
        },
      );
    });
  });
}
