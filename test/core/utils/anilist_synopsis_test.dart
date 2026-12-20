import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/anilist_synopsis.dart';
import 'package:animewitcher/core/utils/native_anime_catalogue_ids.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(
  Map<String, String> values, {
  MultimediaContentType type = MultimediaContentType.anime,
  String provider = animeWitcherNativeProviderId,
  bool verified = true,
}) => MultimediaItem(
  title: 'Identical titles are not IDs',
  url: 'https://catalog.example.invalid/anime',
  posterUrl: '',
  catalogType: 'مسلسل',
  contentType: type,
  provider: provider,
  year: 2024,
  syncData: values,
  nativeCatalogueIds: verified
      ? verifyNativeAnimeCatalogueIds(values, const {})
      : null,
);

Object _reply(
  Object? description, {
  int id = 14,
  int mal = 91,
  int year = 2024,
  String type = 'ANIME',
  String format = 'TV',
}) => {
  'data': {
    'Media': {
      'id': id,
      'idMal': mal,
      'type': type,
      'format': format,
      'startDate': {'year': year},
      'description': description,
    },
  },
};

void main() {
  test(
    'only exact explicit anime mappings can request an AniList synopsis',
    () {
      final item = _item({
        'aniList_id': ' 14 ',
        'anilistId': '14',
        'mal_id': '91',
      });
      expect(aniListSynopsisLookup(item), (
        aniListId: 14,
        malId: 91,
        releaseYear: 2024,
        format: 'TV',
      ));
      expect(aniListSynopsisLookup(_item({'malId': '91'}))?.malId, 91);
      expect(
        aniListSynopsisLookup(_item({'englishTitle': 'A real title'})),
        isNull,
      );
      expect(
        aniListSynopsisLookup(_item({'anilistId': '14', 'anilist_id': '15'})),
        isNull,
      );
      expect(
        aniListSynopsisLookup(_item({'malId': '91', 'mal_id': '92'})),
        isNull,
      );
      expect(aniListSynopsisLookup(_item({'malId': '2147483648'})), isNull);
      expect(aniListSynopsisLookup(_item({'malId': '0x14'})), isNull);
      expect(
        aniListSynopsisLookup(
          _item({'malId': '91'}, type: MultimediaContentType.manga),
        ),
        isNull,
      );
      expect(
        aniListSynopsisLookup(_item({'malId': '91'}, provider: 'Local')),
        isNull,
      );
      expect(
        aniListSynopsisLookup(_item({'malId': '91'}, provider: 'anime3rb')),
        isNull,
      );
      expect(
        aniListSynopsisLookup(_item({'malId': '91'}, verified: false)),
        isNull,
      );
    },
  );

  test('the response must match both known IDs and the same anime', () {
    final lookup = aniListSynopsisLookup(
      _item({'anilistId': '14', 'malId': '91'}),
    )!;
    expect(anilistSynopsisFromGraphQl(_reply('Run!'), lookup), 'Run!');
    for (final mismatch in [
      _reply('Different story', id: 15),
      _reply('Different story', mal: 92),
      _reply('Different story', year: 2025),
      _reply('Different story', type: 'MANGA'),
      _reply('Different story', format: 'MOVIE'),
      {
        'data': {'Media': null},
      },
      {
        'errors': [
          {'message': 'Rate limited'},
        ],
        ...(_reply('Do not trust partial errors') as Map),
      },
    ]) {
      expect(anilistSynopsisFromGraphQl(mismatch, lookup), isNull);
    }
    final malOnly = aniListSynopsisLookup(_item({'malId': '91'}))!;
    expect(
      anilistSynopsisFromGraphQl(_reply('MAL match', id: 15), malOnly),
      'MAL match',
    );
    expect(
      anilistSynopsisFromGraphQl(_reply('Other story', mal: 999), malOnly),
      isNull,
    );
  });

  test('AniList markup becomes paragraphs of inert plain text', () {
    final lookup = aniListSynopsisLookup(_item({'anilistId': '14'}))!;
    const body = '''
<p>Rin &amp; Léa <b>begin.</b><br>Then they leave.</p>
<script>bad script text</script><style>css text</style>
<iframe>unrelated frame</iframe><img src="https://invalid.example/track">
<p><a href="https://invalid.example/elsewhere">The last scene</a>
ends. https://invalid.example/elsewhere</p>''';
    expect(
      anilistSynopsisFromGraphQl(_reply(body), lookup),
      'Rin & Léa begin.\nThen they leave.\n\nThe last scene\nends.',
    );
    for (final unusable in [
      null,
      '',
      '<br><img alt="decorative">',
      '<script>script body</script>',
      'No description available.',
      'N/A',
      'https://example.invalid/story',
      '日本語の文章です',
      'لأنه وصف باللغة العربية Anime',
      '&lt;script&gt;bad text&lt;/script&gt;',
    ]) {
      expect(anilistSynopsisFromGraphQl(_reply(unusable), lookup), isNull);
    }
  });
}
