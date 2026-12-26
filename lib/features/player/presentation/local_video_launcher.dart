import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/platform/platform_capabilities.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/localized_text.dart';
import 'local_video_file.dart';

typedef PickLocalVideo = Future<Uri?> Function();

final localVideoPickerProvider = Provider<PickLocalVideo>((ref) {
  return () async {
    if (!PlatformCapabilities.current.supportsFilePicker) {
      return null;
    }
    // 'video' opens Photos on iOS; custom types open the Files picker. Do
    // not ask for media bytes, a Dart-side copy, or video transcoding.
    final selected = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const [
        'mp4',
        'mkv',
        'mov',
        'm4v',
        'webm',
        'avi',
        'mpg',
        'mpeg',
        'ts',
        'mts',
        'm2ts',
        'wmv',
        'flv',
        '3gp',
        'ogv',
      ],
    );
    return selected?.uri;
  };
});

final localVideoLauncherProvider = Provider<LocalVideoLauncher>(
  LocalVideoLauncher.new,
);

bool get supportsLocalVideoPlayback =>
    !kIsWeb &&
    PlatformCapabilities.current.supportsFilePicker &&
    (Platform.isAndroid ||
        Platform.isIOS ||
        Platform.isLinux ||
        Platform.isMacOS ||
        Platform.isWindows);

String localVideoActionTitle(BuildContext context) =>
    appText(context, english: 'Play a local video', arabic: 'تشغيل فيديو محلي');

class LocalVideoLauncher {
  LocalVideoLauncher(this._ref);

  final Ref _ref;
  bool _active = false;

  Future<void> open(BuildContext context) async {
    if (!supportsLocalVideoPlayback || _active || !context.mounted) return;
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    final origin = ModalRoute.of(context);
    final location = router.routerDelegate.currentConfiguration.uri;
    bool ownsOrigin() =>
        context.mounted &&
        (origin == null || origin.isCurrent) &&
        router.routerDelegate.currentConfiguration.uri == location;
    if (!ownsOrigin()) return;

    _active = true;
    File? selection;
    var handedToPlayer = false;
    try {
      final picked = await _ref.read(localVideoPickerProvider)();
      if (picked == null) return; // Closing the native picker is not an error.
      if (picked.scheme == 'file' && picked.host.isEmpty) {
        selection = File.fromUri(picked);
      }
      final file = await validatePickedLocalVideo(picked);
      if (!ownsOrigin() || !context.mounted) return;

      await PlayerRoute(
        $extra: PlayerRouteExtra.localVideo(
          title: p.basename(file.path),
          uri: file.uri,
          onMediaReleased: Platform.isAndroid || Platform.isIOS
              ? () => _releaseMobilePickerCopy(file)
              : null,
        ),
      ).push<void>(context);
      // The player's disposal, not the route pop, releases an open file.
      handedToPlayer = true;
    } catch (_) {
      if (ownsOrigin() && context.mounted) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              appText(
                context,
                english:
                    'Could not open this video. Choose a readable video file.',
                arabic: 'تعذّر فتح الفيديو. اختر ملف فيديو يمكن قراءته.',
              ),
            );
      }
    } finally {
      if (!handedToPlayer && selection != null) {
        await _releaseMobilePickerCopy(selection);
      }
      _active = false;
    }
  }

  Future<void> _releaseMobilePickerCopy(File file) async {
    try {
      final String path;
      if (Platform.isIOS) {
        path = p.join(Directory.systemTemp.path, 'flutter_file_picker');
      } else if (Platform.isAndroid) {
        path = p.join((await getTemporaryDirectory()).path, 'file_picker');
      } else {
        return;
      }
      await removePickedLocalVideoCopy(file, Directory(path));
    } catch (_) {
      // If the cache root is unavailable, do not risk deleting another file.
    }
  }
}
