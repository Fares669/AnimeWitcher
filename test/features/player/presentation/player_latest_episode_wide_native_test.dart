import 'package:flutter_test/flutter_test.dart';

import 'player_nonblocking_start_test.dart' as fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  fixture.registerNativeManualStartupRouteTest(
    fixture.ManualStartupOutcome.episodeReplacesFailedServer,
  );
}
