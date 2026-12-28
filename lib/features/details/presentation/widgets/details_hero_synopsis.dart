import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/anilist_franchise_service.dart';
import '../../../../core/utils/anilist_synopsis.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/expandable_text.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';

final _englishSynopsisProvider = FutureProvider.autoDispose
    .family<String?, AniListSynopsisLookup>((ref, lookup) {
      final service = ref.watch(aniListFranchiseServiceProvider);
      final cancel = CancelToken();
      ref.onDispose(cancel.cancel);
      return service.fetchEnglishSynopsis(lookup, cancelToken: cancel);
    });

/// The catalogue story is usable from the first paint. The optional AniList
/// story lives only in this open Details view, not in the title or its cache.
class DetailsHeroSynopsis extends ConsumerStatefulWidget {
  const DetailsHeroSynopsis({
    super.key,
    required this.original,
    required this.resolved,
    this.isLoading = false,
  });

  final String? original;
  final MultimediaItem? resolved;
  final bool isLoading;

  @override
  ConsumerState<DetailsHeroSynopsis> createState() =>
      _DetailsHeroSynopsisState();
}

class _DetailsHeroSynopsisState extends ConsumerState<DetailsHeroSynopsis> {
  AniListSynopsisLookup? _started;

  @override
  Widget build(BuildContext context) {
    final resolved = widget.resolved;
    final lookup = resolved != null && appUsesEnglish(context)
        ? aniListSynopsisLookup(resolved)
        : null;
    if (lookup != _started) {
      // Keep results for an already active page if a sheet covers it, but
      // don't turn an offstage page into a prefetch during a locale switch.
      _started =
          lookup != null &&
              TickerMode.valuesOf(context).enabled &&
              ModalRoute.isCurrentOf(context) != false
          ? lookup
          : null;
    }
    final started = _started;
    final english = started == null
        ? null
        : ref.watch(_englishSynopsisProvider(started)).asData?.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (widget.isLoading &&
        english == null &&
        (widget.original?.trim().isEmpty ?? true)) {
      return ShimmerPlaceholder.group(
        key: const ValueKey('details-story-loading'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var line = 0; line < 3; line++) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: line == 2 ? 0.68 : 1,
                  child: const SizedBox(height: 13, child: ColoredBox(color: Colors.white)),
                ),
              ),
              if (line < 2) const SizedBox(height: 9),
            ],
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExpandableText.heroStory(
          text:
              english ??
              widget.original ??
              AppLocalizations.of(context)!.noDescription,
          theme: theme,
        ),
        if (english != null) ...[
          const SizedBox(height: 4),
          Text(
            'Synopsis: AniList',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}
