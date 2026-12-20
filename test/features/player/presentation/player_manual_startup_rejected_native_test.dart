import 'package:flutter_test/flutter_test.dart';

import 'player_nonblocking_start_test.dart' as fixture;

// Each native route variant has its own test isolate; media_kit's native
// reference holder and renderer lock are global to that isolate.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  fixture.registerNativeManualStartupRouteTest(
    fixture.ManualStartupOutcome.rejected,
  );
}
