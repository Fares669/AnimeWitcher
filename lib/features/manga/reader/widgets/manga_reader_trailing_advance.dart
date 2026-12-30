// Shared by readers adapted from Mangayomi (Apache-2.0).
// See docs/third_party/MANGAYOMI_READER_NOTICE.md.
import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'manga_chapter_transition_page.dart';

/// Chapter-end navigation shared by the continuous and Webtoon readers.
mixin MangaReaderTrailingAdvance<T extends StatefulWidget> on State<T> {
  @protected
  ScrollController get trailingScrollController;

  @protected
  bool get hasTrailingChapterPage;

  @protected
  VoidCallback? get trailingAdvanceCallback;

  bool _trailingAdvanceRequested = false;
  int _queuedTrailingChecks = 0;
  bool _postFrameCheckRequested = false;

  void _requestTrailingAdvance() {
    final callback = trailingAdvanceCallback;
    if (_trailingAdvanceRequested ||
        !hasTrailingChapterPage ||
        callback == null) {
      return;
    }
    _trailingAdvanceRequested = true;
    callback();
  }

  bool _handleOverscroll(OverscrollNotification notification) {
    if (!mangaReaderShouldAdvancePastTransition(
      extentAfter: notification.metrics.extentAfter,
      overscroll: notification.overscroll,
    )) {
      return false;
    }
    _requestTrailingAdvance();
    return true;
  }

  @protected
  bool handleTrailingScrollNotification(ScrollNotification notification) {
    if (notification is OverscrollNotification) {
      return _handleOverscroll(notification);
    }
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification) {
      checkTrailingProximity(notification.metrics);
    }
    return false;
  }

  /// The trailing divider is the end of the chapter: once less than a
  /// quarter of the viewport is left below the fold, the reader moves on
  /// by itself — no tap, no extra fling, and no dependence on a visibility
  /// report for the divider. Scrolling clearly away from the end re-arms
  /// the advance, so one that was dropped (a chapter navigation already
  /// in flight, a chapter list not ready yet) is retried on the next
  /// approach instead of never.
  @protected
  void checkTrailingProximity(ScrollMetrics metrics) {
    if (!hasTrailingChapterPage || trailingAdvanceCallback == null) {
      return;
    }
    final threshold = metrics.viewportDimension * 0.25;
    if (metrics.extentAfter <= threshold) {
      _requestTrailingAdvance();
    } else if (metrics.extentAfter > threshold * 2) {
      _trailingAdvanceRequested = false;
    }
  }

  @protected
  void checkTrailingProximitySoon() {
    // Several page batches may settle before the next layout. They all
    // need the same final scroll metrics, not a separate tail callback.
    if (!mounted) return;
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      // Post-frame callbacks added now belong to the *next* frame. A
      // check already in this frame's dispatch cannot see an image batch
      // that just settled and still needs layout. Batch only the requests
      // made during the same synchronous post-frame dispatch.
      if (_postFrameCheckRequested) return;
      _postFrameCheckRequested = true;
      scheduleMicrotask(() => _postFrameCheckRequested = false);
    } else if (_queuedTrailingChecks > 0) {
      return;
    }
    _queuedTrailingChecks++;
    binding.addPostFrameCallback((_) {
      _queuedTrailingChecks--;
      if (!mounted) return;
      final controller = trailingScrollController;
      if (!controller.hasClients) return;
      checkTrailingProximity(controller.position);
    }, debugLabel: 'mangaTrailingProximity');
  }
}
