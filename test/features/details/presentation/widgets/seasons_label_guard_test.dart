import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String name, {String? relation, String? id}) =>
    MultimediaItem(
      title: name,
      url: id ?? name,
      posterUrl: '',
      catalogType: 'مسلسل',
      relationType: relation,
    );

void main() {
  test('an Arabic ordinal identifies the actual extra season even when earlier seasons are missing', () {
    final items = [
      _item('رحلة الربيع'),
      _item('رحلة الربيع: الموسم الرابع'),
      _item('رحلة الربيع الموسم الرابع الجزء الثاني'),
    ];
    expect(seasonsBarLabels(items), [
      'الموسم 1',
      'الموسم 4',
      'الموسم 4 - الجزء 2',
    ]);
    expect(
      seasonsBarLabels([_item('موسم الربيع'), _item('الموسم الثاني عشر')]),
      ['الموسم 1', 'الموسم 12'],
    );
  });
  test('explicit Roman season and cour markers are recognized without guessing from a bare title', () {
    expect(
      seasonsBarLabels([
        _item('Spring V'),
        _item('Spring Season IV'),
        _item('Spring Season IV Cour II'),
      ]),
      ['الموسم 1', 'الموسم 4', 'الموسم 4 - الجزء 2'],
    );
    expect(seasonsBarLabels([_item('Season MIXED'), _item('Season IIII')]), [
      'الموسم 1',
      'الموسم 2',
    ]);
  });
  test(
    'a missing opening cour does not make the next mapped cour repeat part two',
    () {
      final items = [_item('Spring Season 3 Part 2'), _item('Spring Return')];
      expect(
        seasonsBarLabels(
          items,
          aniZipSeasonNumbers: {for (final item in items) item.url: 3},
        ),
        ['الموسم 3 - الجزء 2', 'الموسم 3 - الجزء 3'],
      );
    },
  );
  test('removing the series name never cuts inside a longer spin-off word', () {
    expect(spinOffLabel('Starfish', 'Star'), 'Starfish');
    expect(spinOffLabel('الربيعية', 'الربيع'), 'الربيعية');
    expect(spinOffLabel('Star：Winter', 'Star'), 'Winter');
  });
  test(
    'blank related routes cannot spend the lookup budget for a valid sequel',
    () async {
      final calls = <String>[];
      final items = await walkSeasonsBar(
        current: _item('A'),
        related: [
          _item('bad', id: '  ', relation: 'SEQUEL'),
          _item('B', relation: 'SEQUEL'),
        ],
        maxFetches: 1,
        fetchRelated: (url) async {
          calls.add(url);
          return url == 'B' ? [_item('C', relation: 'SEQUEL')] : [];
        },
      );
      expect(calls, ['B']);
      expect(items.map((entry) => entry.item.url), ['A', 'B', 'C']);
    },
  );
  test('a cyclic spin-off link cannot use up the last lookup rediscovering the root', () async {
    final calls = <String>[];
    final items = await walkSeasonsBar(
      current: _item('A'),
      related: [_item('Side', relation: 'SPIN_OFF')],
      maxFetches: 2,
      fetchRelated: (url) async {
        calls.add(url);
        return switch (url) {
          'Side' => [
            _item('A', relation: 'PREQUEL'),
            _item('Side 2', relation: 'SEQUEL'),
          ],
          'Side 2' => [_item('Side 3', relation: 'SEQUEL')],
          _ => [],
        };
      },
    );
    expect(calls, ['Side', 'Side 2']);
    expect(items.map((entry) => entry.item.url), [
      'A',
      'Side',
      'Side 2',
      'Side 3',
    ]);
  });
}
