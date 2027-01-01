import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/utils/anizip_episode_titles.dart';
import 'package:animewitcher/core/utils/episode_label.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('AW_ANIZIP_TITLE_LABEL_STOCK');

// Temporary paired CI connects actual scoped production guard counters.
// Normal regression has no production debug hook.
typedef _Work = ({int checks, int normalizations});
_Work? _counts() => null;

// This candidate helper parity call is replaced ONLY in the pinned old
// test copy (where the helper did not yet exist) with the original OR.
// Actual old production AniZip guard is measured separately.
bool _combinedForTest(String? value) =>
    isGenericOrStandaloneEpisodeLabel(value);

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

void _report(
  String phase,
  Object output,
  _Work? before, {
  required int checks,
  required int stockNormalizations,
}) {
  final after = _counts();
  if (before != null && after != null) {
    final actualChecks = after.checks - before.checks;
    final actualNormalizations = after.normalizations - before.normalizations;
    expect(actualChecks, checks, reason: phase);
    expect(actualNormalizations, _stock ? stockNormalizations : checks,
        reason: phase);
    debugPrintSynchronously(
      'ANIZIP_TITLE_LABEL_COUNT stock=$_stock phase=$phase '
      'guard_checks=$actualChecks normalization_calls=$actualNormalizations',
    );
  }
  debugPrintSynchronously(
    'ANIZIP_TITLE_LABEL_RESULT stock=$_stock phase=$phase '
    'result_sha=${_digest(output)}',
  );
}

Map<String, Object?> _row(
  int key, {
  Object? english,
  String? alternate,
  Map<String, Object?>? titles,
  int season = 1,
  int? episode,
  Object? absolute,
  Object? declared,
}) => {
  'seasonNumber': season,
  'episodeNumber': episode ?? key,
  'absoluteEpisodeNumber': absolute ?? key,
  'episode': declared ?? '$key',
  'title': titles ?? <String, Object?>{
    'en': english,
    if (alternate != null) 'x-jat': alternate,
  },
};

class _ObservedTitles extends MapBase<String, Object?> {
  _ObservedTitles(this._entries);

  final Map<String, Object?> _entries;
  final reads = <Object?>[];
  int englishReads = 0;
  int? failAt;
  Object? failure;

  @override
  Object? operator [](Object? key) {
    reads.add(key);
    if (key == 'en') {
      englishReads++;
      final error = failure;
      if (englishReads == failAt && error != null) throw error;
    }
    return _entries[key];
  }

  @override
  void operator []=(String key, Object? value) {
    _entries[key] = value;
  }

  @override
  void clear() => _entries.clear();

  @override
  Iterable<String> get keys => _entries.keys;

  @override
  Object? remove(Object? key) => _entries.remove(key);
}

const _fullReads = [
  'en', 'en', 'x-jat', 'ja-Latn', 'romaji', 'romanized', 'ja',
];

void main() {
  test('combined predicate exactly equals prior generic-first OR for every label kind', () {
    final values = <String?>[
      null, '', ' ', '\t\n', '\u00a0', '\u2003',
      'Episode 1', 'episode ٣٫٥ final', 'EP. ۰۲,۵ Last',
      'episode\t12\nlast', 'الحلقة ١٢', 'حلقه ۲٫۵',
      'حلقة 3 والأخيرة', 'الحلقة ٤ والاخيرة',
      'Episode 12 (Final)', 'ep. 1 special', 'Episode 12: The End',
      '1', '001', '٣', '۰۳٫۵', '-2', '1.25', '1,25',
      'sub', 'SUBBED', 'Dub', 'DUBBED', 'مترجم', 'مدبلج',
      'مترجمة', 'مدبلجة', ' sub title ', 'dubious story',
      'الحلقة الأولى', 'حلقة أولى',
      'A story 2027', 'Episode One', 'A new beginning',
      'n/a', 'unknown title', 'Subbed!', 'An Episode 3',
      ' \u00a0EP. ٢\tLAST\u2003', 'EP. 1\u2028final',
      '\u200bSubbed', 'DUB \u200b', 'Emoji 🧙 22',
      '日本語 Story', 'مرحبًا', 'Title & punctuation',
    ];
    final output = <Map<String, Object?>>[];
    for (final value in values) {
      final expected =
          isGenericEpisodeTitle(value) || isStandaloneEpisodeLabel(value);
      final actual = _combinedForTest(value);
      expect(actual, expected, reason: '$value');
      output.add({'value': value, 'result': actual});
    }
    debugPrintSynchronously(
      'ANIZIP_TITLE_LABEL_PREDICATE stock=$_stock '
      'cases=${values.length} result_sha=${_digest(output)}',
    );
  });

  test('actual title index keeps mixed guard precedence and accepted exact source text', () {
    const cases = <({
      Object? english,
      String? alternate,
      String? expected,
    })>[
      (english: ' Across the Water ', alternate: null, expected: 'Across the Water'),
      (english: 'Subbed', alternate: null, expected: null),
      (english: 'DUB', alternate: null, expected: null),
      (english: 'Episode 4 final', alternate: null, expected: null),
      (english: 'Episode 5', alternate: null, expected: null),
      (english: 'Ep. 6 (special)', alternate: null, expected: null),
      (english: 'Yuki-san', alternate: null, expected: null),
      (english: '日本語 A story', alternate: null, expected: null),
      (english: 'عنوان English', alternate: null, expected: null),
      (english: 'No title', alternate: null, expected: null),
      (english: '  Across\t the   sky!  ', alternate: null, expected: 'Across\t the   sky!'),
      (english: 'Same Story', alternate: 'same-story', expected: null),
      (english: 'Final Countdown', alternate: null, expected: 'Final Countdown'),
      (english: 'EP 14\tlast', alternate: null, expected: null),
      (english: '  Dubbed  ', alternate: null, expected: null),
      (english: 16, alternate: null, expected: null),
      (english: null, alternate: null, expected: null),
      (english: 'A & B', alternate: null, expected: 'A & B'),
      (english: 'N/A', alternate: null, expected: null),
      (english: '123', alternate: null, expected: null),
      (english: 'Episode 21.5 Last', alternate: null, expected: null),
      (english: 'EPISODE 22: Storm', alternate: null, expected: 'EPISODE 22: Storm'),
      (english: 'Dub chapter', alternate: null, expected: 'Dub chapter'),
      (english: '  Empty   Sea  ', alternate: null, expected: 'Empty   Sea'),
    ];
    final before = _counts();
    final titles = AniZipEnglishEpisodeTitles({
      for (var index = 0; index < cases.length; index++)
        '${index + 1}': _row(
          index + 1,
          english: cases[index].english,
          alternate: cases[index].alternate,
        ),
    });
    final actual = [
      for (var n = 1; n <= cases.length; n++)
        titles.forEpisode(n, sourceSeason: 1),
    ];
    expect(actual, [for (final entry in cases) entry.expected]);
    // Guard reached on keys 1,2,3,4,11,12,13,14,15,18,21,22,23,24.
    // Generic true keys 4,14,21 only need one normalization even on stock.
    _report('mixed_index', actual, before,
        checks: 14, stockNormalizations: 25);
  });

  test('duplicates, noncanonical IDs and cross-season correspondence do not bypass existing guards', () {
    final before = _counts();
    final titles = AniZipEnglishEpisodeTitles({
      '1': _row(1, english: 'Original One'),
      '01': _row(1, english: 'Noncanonical Duplicate'),
      '2': _row(2, english: 'Original Two'),
      '3': _row(3, english: 'Repeated Absolute', absolute: 2),
      '4': _row(4, english: 'Later Season', season: 2, episode: 1),
      '5': _row(5, english: 'Invalid Absolute', absolute: 'broken'),
      'S6': _row(6, english: 'Invalid Catalog Key'),
      '7': _row(7, english: 'Wrong Declared Number', declared: 'unmatched'),
      '8': _row(8, english: 'Invalid Season', season: 0),
    });
    final actual = [
      for (var n = 1; n <= 8; n++) titles.forEpisode(n, sourceSeason: 1),
      titles.forEpisode(4, sourceSeason: 0),
      titles.forEpisode(4, sourceSeason: 2),
      titles.forEpisode(4, sourceSeason: -1),
    ];
    expect(actual, [
      null, null, null, 'Later Season', null, null, null, null,
      'Later Season', null, null,
    ]);
    // Only canonical keys 1,2,3,4 reach title predicate. Some are later
    // suppressed by duplicates, but every original check must still run.
    _report('identity_controls', actual, before,
        checks: 4, stockNormalizations: 8);
  });

  test('custom title map getters and alias lookup short-circuit remain exact', () {
    final accepted = _ObservedTitles({
      'en': ' Across the Water ',
      'x-jat': 'Other spelling',
    });
    final repeated = _ObservedTitles({
      'en': 'Same-Story',
      'x-jat': 'same story',
      'ja-Latn': 'must not read',
    });
    final standalone = _ObservedTitles({
      'en': 'Subbed',
      'x-jat': 'must not read',
    });
    final before = _counts();
    final titles = AniZipEnglishEpisodeTitles({
      '1': _row(1, titles: accepted),
      '2': _row(2, titles: repeated),
      '3': _row(3, titles: standalone),
    });
    final actual = [
      for (var n = 1; n <= 3; n++) titles.forEpisode(n, sourceSeason: 1),
    ];
    expect(actual, ['Across the Water', null, null]);
    expect(accepted.reads, _fullReads);
    expect(repeated.reads, ['en', 'en', 'x-jat']);
    expect(standalone.reads, ['en', 'en']);
    _report('custom_getters', {
      'titles': actual,
      'accepted_reads': accepted.reads,
      'repeated_reads': repeated.reads,
      'standalone_reads': standalone.reads,
    }, before, checks: 3, stockNormalizations: 6);

    final failure = StateError('Second title observation failed');
    final throwing = _ObservedTitles({
      'en': 'Fresh Adventure',
    })..failAt = 2
      ..failure = failure;
    final failureBefore = _counts();
    expect(
      () => AniZipEnglishEpisodeTitles({'1': _row(1, titles: throwing)}),
      throwsA(same(failure)),
    );
    expect(throwing.reads, ['en', 'en']);
    _report('custom_failure', throwing.reads.toList(), failureBefore,
        checks: 0, stockNormalizations: 0);

    throwing.failAt = null;
    throwing.failure = null;
    final retryBefore = _counts();
    final retry = AniZipEnglishEpisodeTitles({'1': _row(1, titles: throwing)});
    expect(retry.forEpisode(1, sourceSeason: 1), 'Fresh Adventure');
    expect(throwing.reads, ['en', 'en', ..._fullReads]);
    _report('custom_retry', {
      'title': retry.forEpisode(1, sourceSeason: 1),
      'reads': throwing.reads,
    }, retryBefore, checks: 1, stockNormalizations: 2);
  });
}
