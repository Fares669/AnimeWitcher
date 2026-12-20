import 'dart:io';

import 'package:path_provider/path_provider.dart';

Directory? _sessionSupport;

/// Storage startup resolves the current container before network work begins.
/// Refresh it on every initialization (iOS may relocate it between launches).
Future<Directory> initializeApplicationSupport() async {
  final directory = await getApplicationSupportDirectory();
  _sessionSupport = directory;
  return directory;
}

/// On Apple platforms path_provider recreates the directory asynchronously on
/// every call. That extra I/O can queue behind stalled DNS even on a cache hit.
/// Background isolates without storage initialization use the plugin as usual.
Future<Directory> localApplicationSupport() async =>
    _sessionSupport ?? await getApplicationSupportDirectory();
