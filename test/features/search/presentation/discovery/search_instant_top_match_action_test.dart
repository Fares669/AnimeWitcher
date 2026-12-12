import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _first = MultimediaItem(
  title: 'قصة الغروب',
  url: '/local/top-match',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
final _next = MultimediaItem(
  title: 'مغامرة في البحر',
  url: '/local/other-result',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);
final _top = find.byKey(const ValueKey('search-instant-top'));
final _open = find.byKey(const ValueKey('search-instant-open'));
final _all = find.byKey(const ValueKey('search-instant-see-all'));

class _OfflineWideResults {
  final firstResult = FocusNode(debugLabel: 'synthetic best match');
  final opened = <MultimediaItem>[];
  int seeAll = 0;
  int closed = 0;
}

Future<_OfflineWideResults> _show(WidgetTester tester) async {
  final beforeArtwork = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  tester.view.physicalSize = const Size(1024, 650);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    artworkFallbackEnabled.value = beforeArtwork;
    tester.view.reset();
  });
  final fixture = _OfflineWideResults();
  addTearDown(fixture.firstResult.dispose);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SearchInstantResults(
            items: [_first, _next],
            loading: false,
            firstFocusNode: fixture.firstResult,
            onOpen: fixture.opened.add,
            onSeeAll: () => fixture.seeAll++,
            onClose: () => fixture.closed++,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fixture;
}

List<SemanticsNode> _tapNodes(SemanticsNode root) {
  final result = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    if (node.getSemanticsData().hasAction(SemanticsAction.tap))
      result.add(node);
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root);
  return result;
}

void main() {
  testWidgets('Search best match: One Tab advances to the next distinct result', (
    tester,
  ) async {
    final fixture = await _show(tester);
    fixture.firstResult.requestFocus();
    await tester.pumpAndSettle();
    expect(fixture.firstResult.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(fixture.opened, [_first]);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    debugPrint(
      'Best match keyboard openings: ${fixture.opened.map((item) => item.title).toList()}',
    );
    expect(fixture.opened, [_first, _next]);
    expect(fixture.seeAll, 0);
  });

  testWidgets('Search best match: There is one named accessible open action', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _show(tester);
      final outerCard = find
          .descendant(of: _top, matching: find.byType(InkWell))
          .first;
      final taps = _tapNodes(tester.getSemantics(outerCard));
      debugPrint(
        'Best match accessible taps: ${taps.map((node) => node.label).toList()}',
      );
      expect(taps, hasLength(1));
      final action = taps.single;
      expect(action.label, contains(_first.title));
      expect(action.getSemanticsData().flagsCollection.isButton, isTrue);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'Search best match: Both visible pointer targets still open once',
    (tester) async {
      final fixture = await _show(tester);
      expect(_open.hitTestable(), findsOneWidget);
      await tester.tap(_open);
      await tester.pumpAndSettle();
      expect(fixture.opened, [_first]);

      final title = find.descendant(
        of: _top,
        matching: find.text(_first.title),
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(fixture.opened, [_first, _first]);
    },
  );

  testWidgets('Search best match: Full results is an independent action', (
    tester,
  ) async {
    final fixture = await _show(tester);
    await tester.tap(_all);
    await tester.pumpAndSettle();
    expect(fixture.seeAll, 1);
    expect(fixture.opened, isEmpty);
    expect(fixture.closed, 0);
  });
}
