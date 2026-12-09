import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountedBadgeItem extends MultimediaItem {
  _CountedBadgeItem(int index)
    : super(
        title: 'Current episode $index',
        url: 'https://fixture.invalid/watch/$index',
        posterUrl: '',
        episodeBadge: '  الحلقة $index  ',
        year: 2025,
      );

  int badgeReads = 0;

  @override
  String? get episodeBadge {
    badgeReads++;
    return super.episodeBadge;
  }
}

void main() {
  test(
    'non-dubbed catalog cards do not re-read their episode badge for dubbing',
    () {
      final items = [
        for (var index = 0; index < 50; index++) _CountedBadgeItem(index),
      ];
      final cards = [
        for (final (index, item) in items.indexed)
          MultimediaCard.fromItem(
            item: item,
            heroTag: 'card-$index',
            onTap: () {},
          ),
      ];
      final reads = items.fold(0, (total, item) => total + item.badgeReads);
      debugPrint('NAV0718 rows=${cards.length} episode_badge_reads=$reads');
      expect(reads, 200);
      expect(cards.first.episodeBadge, '  الحلقة 0  ');
      expect(
        cards.every((card) => card.posterBadge == null && card.year == null),
        isTrue,
      );
      final dubbed = MultimediaCard.fromItem(
        item: MultimediaItem(
          title: 'Dubbed fixture',
          url: 'dubbed',
          posterUrl: '',
          isDubbed: true,
        ),
        heroTag: 'dubbed-test',
        onTap: () {},
      );
      expect(dubbed.posterBadge, 'مدبلج');
    },
  );
}
