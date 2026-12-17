import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_episode_rating.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/localized_text.dart';

typedef _Scope = ({EpisodeRatingTarget target, Object owner});
typedef _Poll = ({EpisodeRating rating, int? sending});

final _ratings = AsyncNotifierProvider.autoDispose
    .family<_Votes, _Poll, _Scope>(_Votes.new, retry: (_, _) => null);

class _Votes extends AsyncNotifier<_Poll> {
  _Votes(this.scope);

  final _Scope scope;

  @override
  Future<_Poll> build() async {
    final cancel = CancelToken();
    ref.onDispose(cancel.cancel);
    final rating = await ref
        .watch(animeWitcherAccountServiceProvider)
        .loadEpisodeRating(
          scope.target,
          owner: scope.owner,
          cancelToken: cancel,
        );
    return (rating: rating, sending: null);
  }

  Future<void> choose(int star) async {
    final before = state.asData?.value;
    if (before == null || before.sending != null) return;
    final next = before.rating.choose(star);
    // Keep an in-flight write across a fullscreen/orientation change. Do not
    // show percentages for a vote until the server accepts the change.
    final link = ref.keepAlive();
    state = AsyncData((rating: before.rating, sending: star));
    try {
      await ref
          .read(animeWitcherAccountServiceProvider)
          .saveEpisodeRating(
            scope.target,
            owner: scope.owner,
            rating: next.selected,
          );
      if (ref.mounted) state = AsyncData((rating: next, sending: null));
    } catch (_) {
      if (ref.mounted) state = AsyncData(before);
      rethrow;
    } finally {
      link.close();
    }
  }
}

/// One exclusive reaction, not a cumulative five-star score.
class EpisodeRatingRow extends ConsumerWidget {
  const EpisodeRatingRow({
    super.key,
    required this.item,
    required this.episode,
  });

  final MultimediaItem item;
  final Episode episode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = EpisodeRatingTarget.from(item, episode);
    if (target == null) return const SizedBox.shrink();
    final service = ref.watch(animeWitcherAccountServiceProvider);
    final owner = ref.watch(
      accountDataRevisionProvider.select(
        (_) => service.animeLibrarySessionIdentity,
      ),
    );
    final scope = owner == null ? null : (target: target, owner: owner);
    final movie =
        item.catalogType == 'فيلم' || item.syncData?['awType'] == 'فيلم';
    return _RatingStrip(key: ValueKey(scope), scope: scope, movie: movie);
  }
}

class _RatingStrip extends ConsumerWidget {
  const _RatingStrip({super.key, required this.scope, required this.movie});

  final _Scope? scope;
  final bool movie;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = scope;
    final result = key == null ? null : ref.watch(_ratings(key));
    final poll = result?.asData?.value;
    final selected = poll?.rating.selected;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final english = appUsesEnglish(context);
    final labels = english
        ? const ['Bad', 'Average', 'Good', 'Great', 'Legendary']
        : const ['سيئة', 'متوسطة', 'جيدة', 'رائعة', 'أسطورية'];
    Future<void> choose(int star) async {
      if (key == null) {
        notificationServiceOf(context).showInfo(
          appText(
            context,
            english: 'Sign in to rate.',
            arabic: 'سجّل الدخول للتقييم.',
          ),
        );
        return;
      }
      try {
        await ref.read(_ratings(key).notifier).choose(star);
      } catch (_) {
        if (context.mounted) {
          notificationServiceOf(context).showError(
            appText(
              context,
              english: 'Could not save your rating.',
              arabic: 'تعذر حفظ تقييمك.',
            ),
          );
        }
      }
    }

    Widget tile(int star) {
      final active = selected == star;
      final percent = selected == null
          ? null
          : '${poll!.rating.percent(star)}%';
      final enabled = key == null || (poll != null && poll.sending == null);
      final ink = active ? colors.primary : colors.onSurfaceVariant;
      final label = labels[star - 1];
      final radius = BorderRadius.circular(10);
      return Semantics(
        selected: active,
        button: true,
        enabled: enabled,
        label: label,
        value: percent,
        hint: active
            ? appText(
                context,
                english: 'Tap to remove your rating',
                arabic: 'اضغط لسحب تقييمك',
              )
            : null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: enabled ? () => choose(star) : null,
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
                child: Column(
                  children: [
                    if (poll?.sending == star)
                      const SizedBox.square(
                        dimension: 21,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        active ? Icons.star_rounded : Icons.star_border_rounded,
                        size: 21,
                        color: ink,
                      ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: ink,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    if (percent != null)
                      Text(
                        percent,
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            movie
                ? appText(
                    context,
                    english: 'How was the movie?',
                    arabic: 'ما رأيك في الفيلم؟',
                  )
                : appText(
                    context,
                    english: 'How was the episode?',
                    arabic: 'ما رأيك في الحلقة؟',
                  ),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (key != null && result!.hasError)
            TextButton.icon(
              onPressed: () => ref.invalidate(_ratings(key)),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(
                  context,
                  english: 'Could not load ratings. Retry',
                  arabic: 'تعذر تحميل التقييمات. إعادة المحاولة',
                ),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                const gap = 6.0;
                final minWidth =
                    MediaQuery.textScalerOf(context).scale(12) *
                    (english ? 5.2 : 4.2);
                final columns =
                    ((constraints.maxWidth + gap) / (minWidth + gap))
                        .floor()
                        .clamp(1, 5);
                final width =
                    (constraints.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (var star = 1; star <= 5; star++)
                      SizedBox(width: width, child: tile(star)),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}
