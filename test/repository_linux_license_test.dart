import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _workflowJob(String workflow, String job) {
  final entry = RegExp(
    '^  ${RegExp.escape(job)}:\n((?: {4,}[^\n]*\n|\n)*)',
    multiLine: true,
  ).firstMatch(workflow);
  expect(entry, isNotNull, reason: 'Missing workflow job: $job');
  return entry!.group(1)!;
}

void main() {
  test('repository is licensed as GPL-3.0-only', () {
    final license = File('LICENSE');
    expect(license.existsSync(), isTrue);

    final text = license.readAsStringSync();
    expect(text, contains('GNU GENERAL PUBLIC LICENSE'));
    expect(text, contains('Version 3, 29 June 2007'));

    final readme = File('README.md').readAsStringSync();
    expect(readme, contains('[GPL-3.0-only](LICENSE)'));
  });

  test('Linux desktop scaffold uses AnimeWitcher identity', () {
    final cmake = File('linux/CMakeLists.txt');
    final runner = File('linux/runner/my_application.cc');

    expect(cmake.existsSync(), isTrue);
    expect(runner.existsSync(), isTrue);

    final cmakeText = cmake.readAsStringSync();
    expect(cmakeText, contains('set(BINARY_NAME "animewitcher")'));
    expect(cmakeText, contains('set(APPLICATION_ID "com.animewitcher.app")'));

    final runnerText = runner.readAsStringSync();
    expect(runnerText, contains('"AnimeWitcher"'));
  });

  test('release and preview workflows build Linux packages', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    final preview = File('.github/workflows/preview.yml').readAsStringSync();

    for (final workflow in <String>[release, preview]) {
      expect(workflow, contains('build_linux:'));
      expect(workflow, contains('  linux:'));
      expect(workflow, contains('flutter build linux --release'));
      expect(workflow, contains(r'animewitcher-linux-${{ matrix.arch }}'));
      expect(workflow, contains('.deb'));
      expect(workflow, contains('.tar.gz'));
    }

    final publish = _workflowJob(release, 'publish_release');
    final needs = RegExp(
      r'^    needs: \[([^\]]+)\]$',
      multiLine: true,
    ).firstMatch(publish)?.group(1)?.split(',').map((job) => job.trim());
    expect(
      needs,
      unorderedEquals(<String>[
        'version',
        'create_release',
        'android',
        'upload_android',
        'ios',
        'macos',
        'windows',
        'linux',
      ]),
    );
  });

  test('signed Android artifact cannot bypass the release upload gate', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    final preview = File('.github/workflows/preview.yml').readAsStringSync();

    final android = _workflowJob(release, 'android');
    expect(android, contains('environment: android-release-signing'));
    expect(android, contains('contents: read'));
    expect(
      android,
      contains('python3 scripts/android_release_signing.py verify'),
    );
    expect(
      android,
      contains(r'--android-build-tools "$ANDROID_HOME/build-tools/36.0.0"'),
    );
    expect(android, contains('if-no-files-found: error'));
    expect(
      _workflowJob(preview, 'android'),
      isNot(contains('ANDROID_KEYSTORE')),
    );

    final artifactOnlyExclusion = r'if: ${{ !inputs.android_artifact_only }}';
    expect(
      _workflowJob(release, 'create_release'),
      contains(artifactOnlyExclusion),
    );
    final upload = _workflowJob(release, 'upload_android');
    expect(upload, contains(artifactOnlyExclusion));
    expect(upload, contains('needs: [version, create_release, android]'));
    expect(upload, contains('artifactErrorsFailBuild: true'));

    final publish = _workflowJob(
      release,
      'publish_release',
    ).replaceAll(RegExp(r'\s+'), ' ');
    expect(
      publish,
      contains('inputs.publish_after_build && !inputs.android_artifact_only'),
    );
    expect(
      publish,
      contains(
        "&& needs.android.result == 'success' && "
        "needs.upload_android.result == 'success' &&",
      ),
    );
  });

  test('README advertises Linux and AnimeWitcher website', () {
    final readme = File('README.md').readAsStringSync();

    expect(readme, contains('**لينكس**'));
    expect(readme, contains('https://animewitcher.com'));
    expect(readme, isNot(contains('skystream.site')));
  });
}
