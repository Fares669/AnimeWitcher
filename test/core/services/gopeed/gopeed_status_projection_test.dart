import 'dart:collection';

import 'package:animewitcher/core/services/gopeed/gopeed_models.dart';
import 'package:flutter_test/flutter_test.dart';

class _ObservedFields extends MapBase<String, dynamic> {
  _ObservedFields(
    this.name,
    this._data,
    this.reads, {
    this.failureKey,
    this.failure,
  });

  final String name;
  final Map<String, dynamic> _data;
  final List<String> reads;
  final String? failureKey;
  final Object? failure;

  @override
  dynamic operator [](Object? key) {
    reads.add('$name:$key');
    if (key == failureKey && failure != null) throw failure!;
    return _data[key];
  }

  @override
  Iterable<String> get keys => _data.keys;

  @override
  void operator []=(String key, dynamic value) => throw UnsupportedError('fixture');

  @override
  void clear() => throw UnsupportedError('fixture');

  @override
  dynamic remove(Object? key) => throw UnsupportedError('fixture');
}

List<Object> _aggregate(GopeedTaskRuntimeStatus status) => [
  status.status,
  status.used,
  status.speed,
  status.downloaded,
  status.total,
  status.uploadSpeed,
  status.uploaded,
  status.extractStatus,
  status.extractProgress,
];

List<(int, int, int)> _files(GopeedTaskRuntimeStatus status) => [
  for (final file in status.files) (file.index, file.size, file.downloaded),
];

void main() {
  test('aggregate opt-out validates exactly the same fields as full status', () {
    const expectedReads = [
      'status:files',
      'a:index', 'a:size', 'a:downloaded',
      'b:index', 'b:size', 'b:downloaded',
      'status:status',
      'status:used',
      'status:speed',
      'status:downloaded',
      'status:total',
      'status:uploadSpeed',
      'status:uploaded',
      'status:extractStatus',
      'status:extractProgress',
    ];

    GopeedTaskRuntimeStatus parse({required bool includeFiles, bool defaultFull = false}) {
      final reads = <String>[];
      final a = _ObservedFields('a', {
        'index': 2.9,
        'size': 100.5,
        'downloaded': 'invalid',
      }, reads);
      final b = _ObservedFields('b', {
        'index': -1,
        'size': 80,
        'downloaded': 20.9,
      }, reads);
      final fields = _ObservedFields('status', {
        'files': [null, a, 123, 'ignored', b],
        'status': 'running',
        'used': 8.9,
        'speed': 2048,
        'downloaded': 20,
        'total': 180,
        'uploadSpeed': 5,
        'uploaded': 1,
        'extractStatus': 'unpacking',
        'extractProgress': 90.9,
      }, reads);
      final value = defaultFull
          ? GopeedTaskRuntimeStatus.fromJson(fields)
          : GopeedTaskRuntimeStatus.fromJson(fields, includeFiles: includeFiles);
      expect(reads, expectedReads);
      return value;
    }

    final full = parse(includeFiles: true, defaultFull: true);
    final explicit = parse(includeFiles: true);
    final summary = parse(includeFiles: false);
    expect(_aggregate(full), [
      GopeedTaskStatus.running, 8, 2048, 20, 180, 5, 1, 'unpacking', 90,
    ]);
    expect(_aggregate(summary), _aggregate(full));
    expect(_aggregate(explicit), _aggregate(full));
    expect(_files(full), [(2, 100, 0), (-1, 80, 20)]);
    expect(_files(explicit), _files(full));
    expect(summary.files, isEmpty);
    expect(identical(full.files, explicit.files), isFalse);
    expect(identical(full.files.first, explicit.files.first), isFalse);
    expect(() => full.files.clear(), throwsUnsupportedError);
    expect(() => summary.files.add(full.files.first), throwsUnsupportedError);
    expect(
      GopeedFileRuntimeStatus.fromJson({
        'index': 7,
        'size': 16.5,
        'downloaded': 6.5,
      }).downloaded,
      6,
    );
  });

  test('missing and non-list files keep full public/default status behavior', () {
    for (final rawFiles in [null, 7, 'ignored', <Object?>[], [null, true]]) {
      final fields = <String, dynamic>{
        'status': 'future-status',
        'files': rawFiles,
      };
      final full = GopeedTaskRuntimeStatus.fromJson(fields);
      final again = GopeedTaskRuntimeStatus.fromJson(fields);
      final aggregate = GopeedTaskRuntimeStatus.fromJson(
        fields,
        includeFiles: false,
      );
      expect(_aggregate(full), [GopeedTaskStatus.ready, 0, 0, 0, 0, 0, 0, '', 0]);
      expect(_aggregate(aggregate), _aggregate(full));
      expect(full.files, isEmpty);
      expect(again.files, isEmpty);
      expect(aggregate.files, isEmpty);
      expect(() => full.files.add(const GopeedFileRuntimeStatus(
        index: 0, size: 0, downloaded: 0,
      )), throwsUnsupportedError);
    }
  });

  test('nonfinite file conversions fail in wire order before aggregate fields', () {
    for (final (key, value, prefix) in [
      ('index', double.infinity, ['file:index']),
      ('size', double.nan, ['file:index', 'file:size']),
      ('downloaded', -double.infinity, [
        'file:index', 'file:size', 'file:downloaded',
      ]),
    ]) {
      for (final includeFiles in [true, false]) {
        final reads = <String>[];
        final file = _ObservedFields('file', {
          'index': 0,
          'size': 12,
          'downloaded': 3,
          key: value,
        }, reads);
        final fields = _ObservedFields('status', {
          'files': [file],
          // The original file conversion fails before this malformed cast.
          'status': 42,
        }, reads);
        expect(
          () => GopeedTaskRuntimeStatus.fromJson(
            fields,
            includeFiles: includeFiles,
          ),
          throwsUnsupportedError,
        );
        expect(reads, ['status:files', ...prefix]);
      }
    }
  });

  test('file access errors and subsequent aggregate casts keep original order', () {
    for (final includeFiles in [true, false]) {
      final reads = <String>[];
      final failure = StateError('fixture file field failed');
      final first = _ObservedFields('first', {
        'index': 0, 'size': 50, 'downloaded': 20,
      }, reads);
      final second = _ObservedFields(
        'second', {'index': 1, 'size': 25, 'downloaded': 10}, reads,
        failureKey: 'size',
        failure: failure,
      );
      final fields = _ObservedFields('status', {
        'files': [first, null, second],
        'status': 42,
      }, reads);
      expect(
        () => GopeedTaskRuntimeStatus.fromJson(
          fields,
          includeFiles: includeFiles,
        ),
        throwsA(same(failure)),
      );
      expect(reads, [
        'status:files',
        'first:index', 'first:size', 'first:downloaded',
        'second:index', 'second:size',
      ]);

      reads.clear();
      final malformedAggregate = _ObservedFields('status', {
        'files': [first],
        'status': 42,
      }, reads);
      expect(
        () => GopeedTaskRuntimeStatus.fromJson(
          malformedAggregate,
          includeFiles: includeFiles,
        ),
        throwsA(isA<TypeError>()),
      );
      expect(reads, [
        'status:files',
        'first:index', 'first:size', 'first:downloaded',
        'status:status',
      ]);
    }
  });
}
