import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('V2 native refill never owns multipart retry', () {
    final nativeQueue = File('ios/Runner/DownloadNativeWaitingQueue.swift')
        .readAsStringSync();
    final compact = nativeQueue.replaceAll(RegExp(r'\s+'), ' ');

    expect(compact, contains('private static func isPromotableMultipartPart('));
    expect(
      compact,
      contains('if isDownloadPart(task) { return false }'),
      reason:
          'Multipart Range failures must return to the V2 coordinator; native '
          'may only refill persisted zero-byte candidates while Dart sleeps.',
    );
    expect(
      compact,
      contains(
        'if isPromotableMultipartPart(task) { promoteMultipartIfPossible(',
      ),
    );
  });

  test('delegate hooks remain fenced behind native capability', () {
    final compatibility = File('ios/Runner/DownloadCallbackCompatibility.swift')
        .readAsStringSync();
    final nativeQueue = File('ios/Runner/DownloadNativeWaitingQueue.swift')
        .readAsStringSync();
    final compactCompatibility = compatibility.replaceAll(RegExp(r'\s+'), ' ');
    final compactQueue = nativeQueue.replaceAll(RegExp(r'\s+'), ' ');

    expect(
      compactCompatibility,
      contains('private let transportOwnershipEnabled: Bool'),
    );
    expect(
      compactCompatibility,
      contains('init(transportOwnershipEnabled: Bool = false)'),
    );
    expect(
      compactCompatibility,
      contains('if isInstalled { return transportOwnershipEnabled }'),
    );
    expect(compactCompatibility, contains('return transportOwnershipEnabled'));

    // Capability preflight must not wait behind a native claim holding the
    // ownership lock across a URLSession daemon request.
    final ownerQueue = compactQueue.substring(
      compactQueue.indexOf('enum DownloadNativeWaitingQueue {'),
    );
    expect(ownerQueue, contains('private static let lock = NSLock()'));
    expect(
      ownerQueue,
      contains('private static let hookInstallationLock = NSLock()'),
    );
    expect(
      ownerQueue,
      contains(
        'static var nativePromotionAvailable: Bool { '
        'hookInstallationLock.lock() '
        'defer { hookInstallationLock.unlock() } return hookInstalled }',
      ),
    );
    final installStart = ownerQueue.indexOf(
      'static func installUrlSessionHook() {',
    );
    final install = ownerQueue.substring(
      installStart,
      ownerQueue.indexOf('static func persist(from arguments:', installStart),
    );
    expect(
      install,
      startsWith(
        'static func installUrlSessionHook() { hookInstallationLock.lock() '
        'defer { hookInstallationLock.unlock() } '
        'guard !hookInstalled else { return }',
      ),
    );
    expect(
      install,
      contains('hookInstalled = DownloadUrlSessionHook.install() }'),
    );
    expect(install, isNot(contains(' lock.lock()')));
    expect(
      RegExp(r'\bhookInstallationLock\.unlock\(\)').allMatches(install),
      hasLength(1),
      reason: 'Installation must retain the same lock until publication.',
    );
    expect(
      compactCompatibility,
      contains('private(set) var rangePromotionAvailable = false'),
    );
    expect(compactCompatibility, contains('rangePromotionAvailable = true'));
    expect(
      compactCompatibility,
      contains(
        '["9.6.1", "9.6.2", "9.6.4", "9.6.5", "9.6.6", "9.6.8", "9.8.1"].contains(version ?? "")',
      ),
    );
    expect(
      compactQueue,
      contains('let installed = installation.rangePromotionAvailable'),
    );
    expect(
      compactQueue,
      contains('private static let legacyTransportOwnershipEnabled = false'),
    );
    expect(
      compactQueue,
      contains('guard legacyTransportOwnershipEnabled else { return false }'),
    );
    expect(
      compactQueue,
      contains('guard legacyTransportOwnershipEnabled else { return }'),
    );
    expect(compactQueue, contains('guard nativePromotionAvailable else'));
    expect(
      compactQueue,
      contains(
        'observeRangeCompletion(on: session, task: task, identity: identity)',
      ),
    );
    expect(compactQueue, contains('refillAfterBackgroundEvents(on: session)'));
    expect(
      compactQueue,
      isNot(
        contains(
          'let ownsCompletion = DownloadNativeWaitingQueue.nativePromotionAvailable',
        ),
      ),
    );
  });
}
