import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/services/app_diagnostics.dart';

/// App-level diagnostic flush, before presenting/exporting the shared folder.
/// Keeping I/O behind a provider lets the dialog be exercised without touching
/// platform log files or a process-wide logger from a widget test.
final downloadLogAppFlushProvider = Provider<Future<void> Function()>(
  (ref) => appDiagnostics.flush,
);
