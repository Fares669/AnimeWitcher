import 'dart:async';

import 'package:animewitcher/features/manga/presentation/manga_view_all_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Call {
  _Call(this.offset);
  final int offset;
  final future = Completer<MangaViewAllPage<String>>();
}

void main() {
  for (final append in [false, true]) {
    testWidgets('Manga View All keeps failed page explicit (append=$append)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final calls = <_Call>[];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: MangaViewAllScreen<String>(
            title: 'كل المانجا',
            load: (offset) {
              final call = _Call(offset);
              calls.add(call);
              return call.future.future;
            },
            itemKey: (title) => title,
            itemBuilder: (_, title, _) => Text(title),
          ),
        ),
      );
      await tester.pump();
      expect(calls.map((call) => call.offset), [0]);
      if (append) {
        calls.single.future.complete((
          items: ['قديم 1', 'قديم 2'],
          nextOffset: 2,
          hasMore: true,
        ));
        await tester.pump();
        await tester.pump();
        expect(calls.map((call) => call.offset), [0, 2]);
        expect(find.text('قديم 1'), findsOneWidget);
      }
      calls.last.future.completeError(StateError('fixture connection lost'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 35));
      }
      // A server error must not trigger a frame-driven request again. Make
      // any accidental repeat pending so the baseline does not spin forever.
      final failedRequests = calls.where((c) => c.offset == (append ? 2 : 0));
      debugPrint(
        'NAV0744 append=$append failed_offset_attempts=${failedRequests.length}',
      );
      expect(failedRequests, hasLength(1));

      if (append) {
        expect(find.text('قديم 1'), findsOneWidget);
        unawaited(
          tester
              .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
              .show(),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      } else {
        expect(find.text('إعادة المحاولة'), findsOneWidget);
        await tester.tap(find.text('إعادة المحاولة'));
        await tester.pump();
      }
      expect(calls.map((call) => call.offset), [0, if (append) 2, 0]);
      calls.last.future.complete((
        items: ['الجديد بعد المحاولة'],
        nextOffset: 1,
        hasMore: false,
      ));
      await tester.pumpAndSettle();
      expect(find.text('قديم 1'), findsNothing);
      expect(find.text('الجديد بعد المحاولة'), findsOneWidget);
      expect(find.text('إعادة المحاولة'), findsNothing);
      expect(calls, hasLength(append ? 3 : 2));
      expect(tester.takeException(), isNull);
    });
  }
}
