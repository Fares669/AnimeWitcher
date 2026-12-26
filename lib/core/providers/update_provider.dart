import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:open_file/open_file.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/models/github_release.dart';
import '../platform/platform_capabilities.dart';
import '../services/update_service.dart';

part 'update_provider.g.dart';

abstract class UpdateState {}

class UpdateInitial extends UpdateState {}

class UpdateChecking extends UpdateState {}

class UpdateAvailable extends UpdateState {
  final GithubRelease release;
  UpdateAvailable(this.release);
}

class UpdateDownloading extends UpdateState {
  final double progress;
  UpdateDownloading(this.progress);
}

class UpdateDownloaded extends UpdateState {
  final File file;
  UpdateDownloaded(this.file);
}

enum UpdateFailure {
  checkFailed,
  installPermissionDenied,
  installFailed,
  assetUnavailable,
  downloadFailed,
}

class UpdateError extends UpdateState {
  final String message;
  final UpdateFailure? failure;

  UpdateError(this.message, {this.failure});
}

@Riverpod(keepAlive: true)
class UpdateController extends _$UpdateController {
  late final UpdateService _service;

  @override
  UpdateState build() {
    _service = ref.read(updateServiceProvider);
    return UpdateInitial();
  }

  Future<void> checkForUpdates() async {
    if (PlatformCapabilities.current.isTizen) {
      state = UpdateInitial();
      return;
    }
    if (kDebugMode) debugPrint('[UpdateController] Starting update check...');
    state = UpdateChecking();
    try {
      final release = await _service.checkForUpdate();
      // Removed ref.mounted guard to prevent silent exits; keepAlive ensures state safety.

      if (release != null) {
        if (kDebugMode) {
          debugPrint('[UpdateController] Update AVAILABLE: ${release.tagName}');
        }
        state = UpdateAvailable(release);
      } else {
        if (kDebugMode) {
          debugPrint('[UpdateController] No update found (status: Initial)');
        }
        state = UpdateInitial();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[UpdateController] Update check FAILED: $e');
      state = UpdateError(e.toString(), failure: UpdateFailure.checkFailed);
    }
  }

  Future<void> downloadAndInstall(GithubRelease release) async {
    if (PlatformCapabilities.current.isTizen) {
      state = UpdateInitial();
      return;
    }
    // For iOS, just open the release URL
    // For iOS and Desktop platforms, use browser-managed downloads
    if (Platform.isIOS ||
        Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isLinux) {
      final asset = await _service.findPlatformAsset(release);
      // Removed ref.mounted guard

      final url = asset?.browserDownloadUrl ?? release.htmlUrl;

      if (await canLaunchUrl(Uri.parse(url))) {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      }
      state = UpdateInitial();
      return;
    }

    state = UpdateDownloading(0.0);
    try {
      final file = await _service.downloadUpdateAsset(release, (progress) {
        // Safe check for progress update
        try {
          if (ref.mounted) state = UpdateDownloading(progress);
        } catch (_) {}
      });

      // Removed ref.mounted guard

      if (file != null) {
        state = UpdateDownloaded(file);

        // Android requires explicit permission to install packages
        if (Platform.isAndroid) {
          final status = await Permission.requestInstallPackages.request();
          if (!status.isGranted) {
            state = UpdateError(
              'تم رفض إذن التثبيت. اسمح بتثبيت التطبيقات من مصادر غير معروفة.',
              failure: UpdateFailure.installPermissionDenied,
            );
            return;
          }
        }

        // Trigger installation
        final result = await OpenFile.open(file.path);
        if (result.type != ResultType.done) {
          state = UpdateError(
            'فشل التثبيت: ${result.message}',
            failure: UpdateFailure.installFailed,
          );
        }
      } else {
        state = UpdateError(
          'تعذر العثور على ملف مناسب لهذا النظام.',
          failure: UpdateFailure.assetUnavailable,
        );
      }
    } catch (e) {
      state = UpdateError(
        'فشل التنزيل: $e',
        failure: UpdateFailure.downloadFailed,
      );
    }
  }
}
