import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'manga_reader_settled_pages.dart';

List<List<int>> mangaReaderOrderedPreloadBatches({
  required int pageCount,
  required int initialPage,
  required int batchSize,
}) {
  if (pageCount <= 0) return const <List<int>>[];
  final safeStart = initialPage.clamp(0, pageCount - 1).toInt();
  final width = batchSize.clamp(1, 20).toInt();
  final batches = <List<int>>[];
  // Forward from the page reading starts at: those pages matter first.
  for (var start = safeStart; start < pageCount; start += width) {
    final end = (start + width).clamp(0, pageCount).toInt();
    batches.add(<int>[for (var index = start; index < end; index++) index]);
  }
  // Then the pages before it, nearest first. A resumed chapter — or the
  // previous chapter of a connected chapter stream — is read by scrolling
  // back, and those pages must be loadable too, not placeholder forever.
  for (var end = safeStart; end > 0; end -= width) {
    final start = (end - width).clamp(0, safeStart).toInt();
    batches.add(<int>[for (var index = start; index < end; index++) index]);
  }
  return batches;
}

class MangaReaderLoadBatchController extends ChangeNotifier {
  MangaReaderLoadBatchController({
    required int pageCount,
    required int initialPage,
    required int batchSize,
    MangaReaderSettledPages? settledHistory,
  }) : _pageCount = pageCount,
       _width = batchSize.clamp(1, 20).toInt() {
    if (_pageCount <= 0) return;

    final start = initialPage.clamp(0, _pageCount - 1).toInt();
    _forwardStart = start;
    _backwardEnd = start;
    _initialPage = start;
    _unlockedStart = _backwardRangeStart(start);
    _unlockedEnd = _forwardRangeEnd(start);
    if (settledHistory != null) {
      // Ascending history visits complete all earlier pages before any
      // forward page. Loading the same bits into a fresh scheduler and
      // advancing backward first preserves the exact admission journal.
      settledHistory.copyInto(_settled);
      final tailBits = _pageCount & 7;
      if (tailBits != 0) {
        _settled[_settled.length - 1] &= (1 << tailBits) - 1;
      }
      _advanceBackward();
      _advanceForward();
    }
  }

  final int _pageCount;
  final int _width;
  int _initialPage = 0;
  int _unlockedStart = 0;
  int _unlockedEnd = 0;

  // Admission grows contiguously from the resume point, so canLoad only
  // needs the interval. A compact direction journal preserves admission
  // order for the testing snapshot without retaining one hash entry per page.
  late final _admissionDirections = Uint8List(
    ((_initialPage + _width - 1) ~/ _width +
            (_pageCount - _initialPage + _width - 1) ~/ _width +
            7) ~/
        8,
  );
  int _admissionSteps = 0;
  late final _settled = Uint8List((_pageCount + 7) ~/ 8);

  // The active batches are contiguous ranges. Keep only their frontiers
  // instead of materializing every batch in the chapter when the reader opens.
  int _forwardStart = 0;
  int _backwardEnd = 0;

  int get admittedPageCount => _unlockedEnd - _unlockedStart;

  int get initialAdmittedPageCount => _pageCount <= 0
      ? 0
      : _forwardRangeEnd(_initialPage) - _backwardRangeStart(_initialPage);

  bool canLoad(int pageIndex) =>
      pageIndex >= _unlockedStart && pageIndex < _unlockedEnd;

  Iterable<int> _admissionsInOrder() sync* {
    if (_pageCount <= 0) return;
    var start = _backwardRangeStart(_initialPage);
    var end = _forwardRangeEnd(_initialPage);
    for (var page = _initialPage; page < end; page++) {
      yield page;
    }
    for (var page = start; page < _initialPage; page++) {
      yield page;
    }
    for (var step = 0; step < _admissionSteps; step++) {
      if (_admissionDirections[step >> 3] & (1 << (step & 7)) != 0) {
        final next = _backwardRangeStart(start);
        for (var page = next; page < start; page++) {
          yield page;
        }
        start = next;
      } else {
        final next = _forwardRangeEnd(end);
        for (var page = end; page < next; page++) {
          yield page;
        }
        end = next;
      }
    }
  }

  @visibleForTesting
  Set<int> get unlockedPages => Set<int>.unmodifiable(_admissionsInOrder());

  void markSettled(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= _pageCount) return;
    final byte = pageIndex ~/ 8;
    final bit = 1 << (pageIndex & 7);
    if (_settled[byte] & bit != 0) return;
    _settled[byte] |= bit;
    final previousCount = admittedPageCount;
    // A single new bit can only open the active batch containing it.
    // Previously completed future batches are still replayed when their
    // frontier arrives; unrelated completions do not need to rescan it.
    if (pageIndex >= _forwardStart && pageIndex < _unlockedEnd) {
      _advanceForward();
    } else if (pageIndex >= _unlockedStart && pageIndex < _backwardEnd) {
      _advanceBackward();
    }
    if (admittedPageCount != previousCount) notifyListeners();
  }

  int _forwardRangeEnd(int start) =>
      _pageCount - start < _width ? _pageCount : start + _width;

  int _backwardRangeStart(int end) => end < _width ? 0 : end - _width;

  bool _isRangeSettled(int start, int end) {
    // Check whole bytes instead of visiting the same byte for every page.
    final bits = _settled;
    while (start < end) {
      final offset = start & 7;
      final count = end - start < 8 - offset ? end - start : 8 - offset;
      final needed = ((1 << count) - 1) << offset;
      if (bits[start >> 3] & needed != needed) return false;
      start += count;
    }
    return true;
  }

  void _recordAdmission({required bool backward}) {
    final step = _admissionSteps++;
    if (backward) _admissionDirections[step >> 3] |= 1 << (step & 7);
  }

  void _advanceForward() {
    while (_forwardStart < _pageCount) {
      final end = _forwardRangeEnd(_forwardStart);
      if (!_isRangeSettled(_forwardStart, end)) return;
      _forwardStart = end;
      if (end < _pageCount) {
        _unlockedEnd = _forwardRangeEnd(end);
        _recordAdmission(backward: false);
      }
    }
  }

  void _advanceBackward() {
    while (_backwardEnd > 0) {
      final start = _backwardRangeStart(_backwardEnd);
      if (!_isRangeSettled(start, _backwardEnd)) return;
      _backwardEnd = start;
      if (start > 0) {
        _unlockedStart = _backwardRangeStart(start);
        _recordAdmission(backward: true);
      }
    }
  }
}
