import 'package:flutter_test/flutter_test.dart';

import 'player_nonblocking_start_test.dart' as fixture;

// A real mpv instance and an intentionally unresponsive loopback socket must
// not share the global native lock with the controller suite's fake players.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  fixture.registerNativeSilentStartupRouteTests();
}
