import 'dart:async';

import 'package:flutter/widgets.dart';

/// iOS can suspend Dart just after backgrounding. The first hidden event
/// therefore requests staging immediately. Flutter synthesizes hidden before
/// paused in a single lifecycle-message dispatch; a second request in that
/// same synchronous turn only repeats the admission pass. A later real pause
/// still stages, even when the previous request is in flight.
AppLifecycleListener createDownloadBackgroundAdmissionListener(
  Future<void> Function() stage,
) {
  var hiddenStagedThisTurn = false;
  return AppLifecycleListener(
    onStateChange: (state) {
      if (state == AppLifecycleState.hidden) {
        hiddenStagedThisTurn = true;
        scheduleMicrotask(() => hiddenStagedThisTurn = false);
        unawaited(stage());
      } else if (state == AppLifecycleState.paused) {
        if (!hiddenStagedThisTurn) unawaited(stage());
        hiddenStagedThisTurn = false;
      } else {
        hiddenStagedThisTurn = false;
      }
    },
  );
}
