import 'package:animewitcher/features/library/presentation/library_title_sort.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normalizes each title once and preserves legacy order for ties', () {
    final titles = [
      'First Season',
      'أخبار أنمي',
      'Épisode 12',
      'ÄNGEL',
      'MANGA',
      'first season',
      'ÉPISODE 12',
      'ドラゴン',
      'manga',
    ];
    final source = List.generate(
      101,
      (index) => (index: index, title: titles[index % titles.length]),
    );
    final legacy = source.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    var keyReads = 0;
    final sorted = sortLibraryRowsByTitle(source, (row) {
      keyReads++;
      return row.title;
    });

    expect(sorted, legacy);
    expect(keyReads, source.length);
    expect(source.map((row) => row.index), List.generate(101, (i) => i));
  });
}
