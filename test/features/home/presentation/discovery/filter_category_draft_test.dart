import 'dart:ui' show Tristate;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'filter_route_scenario.dart';

const _adventure = 'مغامرات';
const _drama = 'دراما';
const _mangaOnly = 'يوميات';
const _animeOptions = ProviderSearchFilterOptions(
  genres: [_adventure, _drama],
  types: ['مسلسل'],
);
const _mangaOptions = ProviderSearchFilterOptions(
  genres: [_adventure, _drama, _mangaOnly],
  types: ['مانهوا'],
);
const _appliedAnime = ProviderSearchFilters(
  genres: {_drama},
  types: {'مسلسل'},
  sort: 'name_desc',
);

Finder _key(String key) => find.byKey(ValueKey(key));
Finder _chip(String genre) => _key('filterChip-$genre');

class _Sheet {
  final loaded = <String>[];
  final returned = <(String?, ProviderSearchFilters?)>[];

  Future<void> start(
    WidgetTester tester, {
    ProviderSearchFilters initial = const ProviderSearchFilters(),
  }) async {
    tester.view.physicalSize = const Size(390, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await openFilterRoute(
      tester,
      initial: initial,
      options: _animeOptions,
      load: (category) async {
        loaded.add(category);
        return _mangaOptions;
      },
      onReturn: (category, filters) => returned.add((category, filters)),
    );
  }
}

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.tap(target.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String category) =>
    _press(tester, _key('filterCategory-$category'));

Tristate _active(WidgetTester tester, String genre) => tester
    .getSemantics(find.text(genre))
    .getSemanticsData()
    .flagsCollection
    .isSelected;

void main() {
  testWidgets(
    'Filter category drafts: Unsubmitted anime genre cannot apply to manga',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final sheet = _Sheet();
        await sheet.start(tester);
        await _press(tester, _chip(_adventure));
        expect(_active(tester, _adventure), Tristate.isTrue);
        await _choose(tester, 'manga');
        final state = _active(tester, _adventure);
        final countOne = find.text('تطبيق (1)').evaluate().isNotEmpty;
        await _press(tester, _key('filterApply'));
        final (category, filters) = sheet.returned.single;
        debugPrint(
          'Manga shared genre: selected=$state counted=$countOne payload=${filters?.genres}',
        );
        expect(state, Tristate.isFalse);
        expect(countOne, isFalse);
        expect(category, 'manga');
        expect(filters?.genres, isEmpty);
        expect(sheet.loaded, ['manga']);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Filter category drafts: Editing manga does not rewrite the anime draft on return',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final sheet = _Sheet();
        await sheet.start(tester, initial: _appliedAnime);
        await _press(tester, _chip(_adventure));
        await _choose(tester, 'manga');
        // A shared committed choice is available to the category as before.
        expect(_active(tester, _drama), Tristate.isTrue);
        await _press(tester, _chip(_drama));
        await _press(tester, _chip(_mangaOnly));
        await _choose(tester, 'anime');
        debugPrint(
          'Anime after return: committed drama=${_active(tester, _drama)}',
        );
        expect(_active(tester, _drama), Tristate.isTrue);
        expect(_active(tester, _adventure), Tristate.isTrue);
        await _choose(tester, 'manga');
        expect(_active(tester, _drama), Tristate.isFalse);
        expect(_active(tester, _mangaOnly), Tristate.isTrue);
        await _press(tester, _key('filterApply'));
        final (category, filters) = sheet.returned.single;
        expect(category, 'manga');
        expect(filters?.genres, {_mangaOnly});
        expect(filters?.types, isEmpty);
        expect(filters?.sort, 'name_desc');
        expect(sheet.loaded, ['manga']);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Filter category drafts: Reset clears only the visible category',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final sheet = _Sheet();
        await sheet.start(tester, initial: _appliedAnime);
        await _press(tester, _chip(_adventure));
        await _choose(tester, 'manga');
        await _press(tester, _key('filterReset'));
        expect(_active(tester, _drama), Tristate.isFalse);
        await _choose(tester, 'anime');
        expect(_active(tester, _adventure), Tristate.isTrue);
        expect(_active(tester, _drama), Tristate.isTrue);
        expect(sheet.returned, isEmpty);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Filter category drafts: Back and reopening discards unsubmitted choices',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final sheet = _Sheet();
        await sheet.start(tester, initial: _appliedAnime);
        await _press(tester, _chip(_adventure));
        await _choose(tester, 'manga');
        await _press(tester, _chip(_mangaOnly));
        await _press(tester, _key('filterBack'));
        expect(sheet.returned, [(null, null)]);
        await _press(tester, find.text('فتح الفلاتر'));
        expect(_active(tester, _adventure), Tristate.isFalse);
        expect(_active(tester, _drama), Tristate.isTrue);
        expect(sheet.returned, hasLength(1));
      } finally {
        semantics.dispose();
      }
    },
  );
}
