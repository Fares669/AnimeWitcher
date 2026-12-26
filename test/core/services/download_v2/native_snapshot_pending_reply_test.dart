import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/persistent_parallel_download.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const size = 17 * 1024 * 1024;
  final request = <String, Object>{
    'id': 'plan', 'parentTaskId': 'parent', 'directory': '/fixture.parts',
    'total': size,
    'range': <String, Object>{
      'taskId': 'parent.part.0', 'attemptGeneration': 4,
      'from': 0, 'to': size - 1, 'requireSnapshotReceipt': true,
    },
  };
  final valid = <Object?, Object?>{
    'id': 'plan', 'taskId': 'parent.part.0', 'attemptGeneration': 4,
    'from': 0, 'to': size - 1, 'snapshotPending': true,
    'stagedBytes': 8 * 1024 * 1024, 'hashedBytes': 0,
  };
  test('strict progress carries no digest or credit', () {
    final proof = nativeSnapshotPendingReplyV2(request, valid);
    expect(proof.stagedBytes, 8 * 1024 * 1024);
    expect(proof.hashedBytes, 0);
  });
  test('committed read-only recheck can report bounded hash progress', () {
    final proof = nativeSnapshotPendingReplyV2(request, {
      ...valid, 'stagedBytes': size, 'hashedBytes': 8 * 1024 * 1024,
    });
    expect(proof.stagedBytes, size);
    expect(proof.hashedBytes, 8 * 1024 * 1024);
  });
  for (final (field, value) in <(String,Object?)>[
    ('id','foreign'), ('taskId','peer'), ('attemptGeneration',3),
    ('from',1), ('to',size), ('snapshotPending',false),
    ('stagedBytes',-1), ('stagedBytes',size+1), ('stagedBytes','8'),
    ('hashedBytes',-1), ('hashedBytes',1), ('hashedBytes',size+1),
    ('digest','not-a-pending-reply'), ('snapshotReceiptVerified',true),
    ('committedReceiptVerified',true), ('conflict',true), ('deferred',true),
  ]) {
    test('reject contradictory/malformed $field=$value without authority', () {
      expect(() => nativeSnapshotPendingReplyV2(request, {...valid, field:value}),
          throwsA(isA<NativeAssemblyRangeConflict>()));
    });
  }
  test('old normal commit cannot accept snapshot-only progress', () {
    final oldRange = Map<String,Object>.from(request['range'] as Map)
      ..remove('requireSnapshotReceipt');
    expect(() => nativeSnapshotPendingReplyV2({...request, 'range':oldRange},valid),
        throwsA(isA<NativeAssemblyRangeConflict>()));
  });
}
