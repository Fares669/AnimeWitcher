import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter_test/flutter_test.dart';

/// Waits for finite layout/navigation work while a fixture intentionally
/// holds its response. Only the known shared shimmer callback is ignored.
Future<void> settleLoadingLayout(
  WidgetTester tester, [
  Duration interval = const Duration(milliseconds: 100),
  EnginePhase phase = EnginePhase.sendSemanticsUpdate,
  Duration timeout = const Duration(seconds: 4),
]) async {
  final binding = tester.binding;
  final deadline = binding.clock.fromNowBy(timeout);
  var shimmerOnlyFrames = 0;
  do {
    if (binding.clock.now().isAfter(deadline)) {
      throw TestFailure('Layout did not settle with only loading shimmer.');
    }
    await tester.pump(interval, phase);
    if (ShimmerSweep.debugHasFrameCallback &&
        binding.transientCallbackCount == 1) {
      shimmerOnlyFrames++;
    } else {
      shimmerOnlyFrames = 0;
    }
  } while (binding.hasScheduledFrame && shimmerOnlyFrames < 2);
}
