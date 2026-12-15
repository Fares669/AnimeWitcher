import 'dart:async';

import 'package:animewitcher/core/utils/catalog_request_window.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Catalog window: A synchronous read exception leaves no timer', (
    t,
  ) async {
    final window = CatalogRequestWindow();
    await expectLater(
      window.run<int>(() => throw const FormatException('bad payload')),
      throwsFormatException,
    );
    await expectLater(window.run(() async => 42), completion(42));
  });

  testWidgets(
    'Catalog window: Reentrant replacement cannot cancel its successor',
    (t) async {
      final window = CatalogRequestWindow();
      final old = Completer<int>();
      final current = Completer<int>();
      late final Future<int> replacement;
      final stale = window.run(() {
        replacement = window.run(() => current.future);
        return old.future;
      });
      await expectLater(stale, throwsStateError);
      final checked = expectLater(replacement, throwsStateError);
      window.cancel();
      window.cancel();
      await checked;
      old.completeError(const FormatException('late'));
      current.complete(99);
      await t.pump();
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Catalog window: Thirty seconds is the hard wait boundary', (
    t,
  ) async {
    final window = CatalogRequestWindow();
    final response = Completer<int>();
    bool done = false;
    final checked = expectLater(
      window.run(() => response.future),
      throwsA(isA<TimeoutException>()),
    ).then((_) => done = true);
    await t.pump(const Duration(milliseconds: 29999));
    expect(done, isFalse);
    await t.pump(const Duration(milliseconds: 1));
    await checked;
    response.completeError(const FormatException('late'));
    await t.pump();
    expect(t.takeException(), isNull);
  });
}
