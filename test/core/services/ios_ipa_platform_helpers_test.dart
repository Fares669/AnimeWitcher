import 'dart:io';

import 'package:animewitcher/core/data/models/github_release.dart';
import 'package:animewitcher/core/services/external_player_service.dart';
import 'package:animewitcher/core/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UpdateService.findIosAsset', () {
    test('prefers non-debug iOS IPA asset', () {
      final assets = [
        GithubAsset(
          name: 'animewitcher-android-arm64-v8a-v1.6.10.apk',
          browserDownloadUrl: 'https://example.test/android.apk',
          size: 100,
          contentType: 'application/vnd.android.package-archive',
        ),
        GithubAsset(
          name: 'animewitcher-ios-debug-v1.6.10.ipa',
          browserDownloadUrl: 'https://example.test/debug.ipa',
          size: 100,
          contentType: 'application/octet-stream',
        ),
        GithubAsset(
          name: 'animewitcher-ios-unsigned-v1.6.10.ipa',
          browserDownloadUrl: 'https://example.test/release.ipa',
          size: 200,
          contentType: 'application/octet-stream',
        ),
      ];

      final selected = UpdateService.findIosAsset(assets);
      expect(selected?.name, 'animewitcher-ios-unsigned-v1.6.10.ipa');
    });

    test('falls back to any non-debug IPA when name omits ios', () {
      final assets = [
        GithubAsset(
          name: 'AnimeWitcher-v1.6.10.ipa',
          browserDownloadUrl: 'https://example.test/app.ipa',
          size: 150,
          contentType: 'application/octet-stream',
        ),
      ];

      final selected = UpdateService.findIosAsset(assets);
      expect(selected?.name, 'AnimeWitcher-v1.6.10.ipa');
    });

    test('returns null when release has no IPA', () {
      final assets = [
        GithubAsset(
          name: 'animewitcher-macos-arm64-v1.6.10.dmg',
          browserDownloadUrl: 'https://example.test/mac.dmg',
          size: 150,
          contentType: 'application/octet-stream',
        ),
      ];

      expect(UpdateService.findIosAsset(assets), isNull);
    });
  });

  group('ExternalPlayerService.resolveIosLocalFilePath', () {
    test('decodes percent-encoded Arabic and space file URIs', () async {
      final temp = await Directory.systemTemp.createTemp('ios_ext_player_');
      addTearDown(() => temp.delete(recursive: true));
      final video = File('${temp.path}/الحلقة 1.mp4')
        ..writeAsBytesSync([0, 1, 2, 3]);

      final resolved = ExternalPlayerService.resolveIosLocalFilePath(
        video.uri.toString(),
      );
      expect(resolved, video.path);
    });

    test('preserves raw unencoded local file paths with literal # or %', () async {
      final temp = await Directory.systemTemp.createTemp('ios_ext_raw_');
      addTearDown(() => temp.delete(recursive: true));
      final video = File('${temp.path}/100% Real #1.mp4')
        ..writeAsBytesSync([0, 1, 2, 3]);

      final resolved = ExternalPlayerService.resolveIosLocalFilePath(
        'file://${video.path}',
      );
      expect(resolved, video.path);
    });
  });
}
