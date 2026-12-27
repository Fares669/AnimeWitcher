import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/anilist_franchise_service.dart';
import '../../../../core/utils/anilist_synopsis.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/expandable_text.dart';

final _englishSynopsisProvider = FutureProvider.autoDispose
    .family<String?, AniListSynopsisLookup>((ref, lookup) {
      final service = ref.watch(aniListFranchiseServiceProvider);
      final cancel = CancelToken();
      ref.onDispose(cancel.cancel);
      return service.fetchEnglishSynopsis(lookup, cancelToken: cancel);
    });

/// The cinematic page and its overview share the existing synopsis lookup.
enum DetailsHeroSynopsisMode { expandable, excerpt, full }

/// The catalogue story is usable from the first paint. The optional AniList
/// story lives only in this open Details view, not in the title or its cache.
class DetailsHeroSynopsis extends ConsumerStatefulWidget {
  const DetailsHeroSynopsis({
    super.key,
    required this.original,
    required this.resolved,
    this.mode = DetailsHeroSynopsisMode.expandable,
    this.textAlign,
  });

  final String? original;
  final MultimediaItem? resolved;
  final DetailsHeroSynopsisMode mode;
  final TextAlign? textAlign;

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
    final noDescription = AppLocalizations.of(context)?.noDescription ??
        appText(
          context,
          english: 'No synopsis available.',
          arabic: 'لا تتوفر قصة لهذا الأنمي.',
        );
    final legacy = widget.mode == DetailsHeroSynopsisMode.expandable;
    final excerpt = widget.mode == DetailsHeroSynopsisMode.excerpt;
    final original = widget.original;
    final story = english ??
        (legacy || original?.trim().isNotEmpty == true
            ? original
            : null) ??
        noDescription;

    return Column(
      crossAxisAlignment: legacy
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: [
        if (legacy)
          ExpandableText.heroStory(text: story, theme: theme)
        else
          Text(
            story,
            textAlign: widget.textAlign,
            textDirection: catalogTextDirection(
              story,
              fallback: Directionality.of(context),
            ),
            maxLines: excerpt ? 3 : null,
            overflow: excerpt ? TextOverflow.ellipsis : TextOverflow.visible,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: colors.onSurface.withValues(alpha: 0.88),
              height: 1.55,
            ),
          ),
        if (english != null && !excerpt) ...[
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
