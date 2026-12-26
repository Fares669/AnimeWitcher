import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const extent = <String, Object>{
    'taskId': 'aw_v2_episode.part.1',
    'attemptGeneration': 7,
    'from': 12582912,
    'to': 25165823,
  };
  const request = <String, Object>{
    'id': 'c0ffee00c0ffee00c0ffee00c0ffee00',
    'parentTaskId': 'aw_v2_episode',
    'total': 25165824,
    'directory': 'trusted.parts',
    'range': {
      ...extent,
      'attestWideTransportReceipt': true,
      'requireSnapshotReceipt': true,
      'expectedRetainedPrefix': 2670592,
    },
  };
  const receipt = <Object?, Object?>{
    ...extent,
    'id': 'c0ffee00c0ffee00c0ffee00c0ffee00',
    'parentTaskId': 'aw_v2_episode',
    'total': 25165824,
    'wideTransportReceiptVersion': 1,
    'snapshotReceiptVerified': true,
    'retainedPrefix': 2670592,
  };
  test('typed wide ACK matches the exact receipt, not inferred headers', () {
    expect(nativeWideTransportAttestationMatchesV2(request, receipt), true);
    final withoutObservedSuffix = {
      ...request,
      'range': {
        ...extent,
        'attestWideTransportReceipt': true,
        'requireSnapshotReceipt': true,
      },
    };
    expect(
      nativeWideTransportAttestationMatchesV2(
        withoutObservedSuffix,
        {...receipt, 'retainedPrefix': 0},
      ),
      true,
      reason: 'an authenticated original whole-range 206 is allowed after a lost status',
    );
  });
  for (final mutation in <String, Object>{
    'parentTaskId': 'another_parent',
    'taskId': 'aw_v2_episode.part.0',
    'attemptGeneration': 6,
    'from': 0,
    'to': 25165822,
    'total': 25165825,
    'id': 'different_private_writer',
    'retainedPrefix': 0,
    'wideTransportReceiptVersion': true,
    'snapshotReceiptVerified': false,
    'conflict': true,
    'deferred': true,
    'snapshotPending': true,
    'committedReceiptVerified': true,
  }.entries) {
    test('rejects inexact or ambiguous wide ACK: ${mutation.key}', () {
      expect(nativeWideTransportAttestationMatchesV2(
        request, {...receipt, mutation.key: mutation.value},
      ), false);
    });
  }
}
