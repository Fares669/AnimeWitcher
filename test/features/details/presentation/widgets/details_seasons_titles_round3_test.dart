import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String title, {String type = 'مسلسل', String? id}) =>
    MultimediaItem(
      title: title,
      url: id ?? title,
      posterUrl: '',
      catalogType: type,
    );

void main() {
  test(
    'C425 an empty optional franchise has no labels instead of crashing',
    () {
      expect(seasonsBarLabels([]), isEmpty);
    },
  );

  test(
    'C426 explicit Arabic season with a gap preserves its actual number',
    () {
      expect(seasonsBarLabels([_item('شتاء'), _item('شتاء الموسم 4')]), [
        'الموسم 1',
        'الموسم 4',
      ]);
    },
  );

  test('C427 Arabic cour label belongs to the existing season', () {
    expect(
      seasonsBarLabels([
        _item('حكاية'),
        _item('حكاية الموسم ٢'),
        _item('حكاية الجزء ٢'),
      ]),
      ['الموسم 1', 'الموسم 2', 'الموسم 2 - الجزء 2'],
    );
  });

  test('C428 English season marker supports catalogue titles with Persian numerals', () {
    expect(seasonsBarLabels([_item('Franchise Season ۳')]), ['الموسم 3']);
  });

  test(
    'C429 leading Japanese full-width season digits preserve season identity',
    () {
      expect(seasonsBarLabels([_item('Series Season ４')]), ['الموسم 4']);
    },
  );

  test(
    'C430 English season word embedded in an unrelated title is not a marker',
    () {
      expect(seasonsBarLabels([_item('Offseason 13')]), ['الموسم 1']);
    },
  );

  test('C431 explicit season zero remains identifiable for specials', () {
    expect(seasonsBarLabels([_item('Anime Season 0')]), ['الموسم 0']);
  });

  test('C432 catalog film with a season in the name remains a film', () {
    expect(
      seasonsBarLabels([
        _item('Story'),
        _item('فيلم مستقل الموسم 9', type: 'فيلم'),
        _item('Story Season 2'),
      ]),
      ['الموسم 1', 'فيلم', 'الموسم 2'],
    );
  });

  test('C433 authoritative episode-provider season number overrides catalogue title', () {
    expect(
      seasonsBarLabels(
        [_item('Story Season 7', id: 'key')],
        aniZipSeasonNumbers: {'key': 3},
      ),
      ['الموسم 3'],
    );
  });

  test('C434 one Arabic title may name its season and cour together', () {
    expect(seasonsBarLabels([_item('موسم ٤، جزء ٣')]), ['الموسم 4 - الجزء 3']);
  });
}
