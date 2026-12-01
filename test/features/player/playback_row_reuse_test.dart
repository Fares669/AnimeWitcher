import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/episode_navigation.dart';
import 'package:animewitcher/features/player/presentation/player_episode_rows.dart';
import 'package:flutter_test/flutter_test.dart';

Episode _record(int number, {int season = 1}) => Episode(
  name: 'Local $season $number',
  url: 'local:$season:$number',
  season: season,
  episode: number,
);

class _Catalogue extends ListBase<Episode> {
  _Catalogue(this.rows);
  final List<Episode> rows;
  int reads = 0;
  @override
  int get length => rows.length;
  @override
  set length(int _) => throw UnsupportedError('Catalogue snapshot');
  @override
  Episode operator [](int index) {
    reads++;
    return rows[index];
  }

  @override
  void operator []=(int index, Episode row) =>
      throw UnsupportedError('Catalogue snapshot');
}

void main() {
  test('completion lookup reuses the same catalogue only', () {
    final rows = [for (var index = 0; index < 1200; index++) _record(index)];
    final data = _Catalogue(rows);
    final lookup = CompletedEpisodeLookup();
    final active = rows[1198];
    expect(lookup.next(data, active), same(rows.last));
    data.reads = 0;
    for (var i = 0; i < 9; i++) {
      expect(lookup.next(data, active), same(rows.last));
    }
    expect(data.reads, 0);
    expect(lookup.next(data, rows.last), isNull);
    data.reads = 0;
    expect(lookup.next(data, rows.last), isNull);
    expect(data.reads, 0);
    expect(
      lookup.next(_Catalogue([rows.last, rows.first]), rows.last),
      same(rows.first),
    );
    lookup.clear();
    expect(lookup.next(data, active), same(rows.last));
    expect(data.reads, 1200);
  });

  test('single season reuses ordered episodes and multiple seasons keep their old hierarchy', () {
    final one = [_record(9), _record(1)];
    expect(buildPlayerEpisodeRows(one), same(one));
    expect(buildPlayerEpisodeRows(const <Episode>[]), isEmpty);
    final a = _record(3, season: 2), b = _record(1), c = _record(2, season: 2);
    expect(buildPlayerEpisodeRows([a, b, c]), [1, b, 2, a, c]);
  });
}
