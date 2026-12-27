import 'dart:math' as math;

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
    this.onMore,
  });

  final String? original;
  final MultimediaItem? resolved;
  final DetailsHeroSynopsisMode mode;
  final TextAlign? textAlign;
  final VoidCallback? onMore;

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
        else if (excerpt && widget.onMore != null)
          _SynopsisReadMore(
            text: story,
            direction: catalogTextDirection(
              story,
              fallback: Directionality.of(context),
            ),
            style: (theme.textTheme.bodyLarge ?? const TextStyle(fontSize: 16))
                .copyWith(
              color: colors.onSurface.withValues(alpha: 0.88),
              height: 1.55,
            ),
            onPressed: widget.onMore!,
          )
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

/// A real, focusable text button laid over the trailing end of the last
/// visible line only. The fade never washes out the earlier lines. Short
/// stories keep all their text and either fit More beside it or below it.
class _SynopsisReadMore extends StatelessWidget {
  const _SynopsisReadMore({
    required this.text,
    required this.direction,
    required this.style,
    required this.onPressed,
  });

  final String text;
  final TextDirection direction;
  final TextStyle style;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = appText(context, english: 'More', arabic: 'المزيد');
    final labelStyle = style.copyWith(
      color: theme.colorScheme.onSurface,
      fontWeight: FontWeight.w700,
    );
    final paragraphStyle = DefaultTextStyle.of(context).style.merge(style);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final rtl = direction == TextDirection.rtl;
    final excerpt = Text(
      text,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.start,
      textDirection: direction,
      style: style,
    );

    Widget button({bool inline = false}) => TextButton(
      key: const ValueKey('cinematic-anime-more'),
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: theme.colorScheme.onSurface,
        textStyle: labelStyle,
        minimumSize: const Size(44, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        padding: EdgeInsets.zero,
        alignment: inline ? Alignment.topCenter : Alignment.center,
      ),
      child: Text(label, style: labelStyle),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final paragraph = TextPainter(
          text: TextSpan(text: text, style: paragraphStyle),
          textDirection: direction,
          textAlign: TextAlign.start,
          textScaler: scaler,
          locale: locale,
          maxLines: 3,
          ellipsis: '\u2026',
        )..layout(minWidth: width, maxWidth: width);
        final labelPainter = TextPainter(
          text: TextSpan(
            text: label,
            style: DefaultTextStyle.of(context).style.merge(labelStyle),
          ),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          locale: locale,
          maxLines: 1,
        )..layout();
        final buttonWidth = math.max(44.0, labelPainter.width + 8);
        final lines = paragraph.computeLineMetrics();
        final overflowed = paragraph.didExceedMaxLines;
        final paragraphHeight = paragraph.height;
        labelPainter.dispose();
        paragraph.dispose();
        Widget below() => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: width, child: excerpt),
            Align(
              alignment: rtl ? Alignment.centerLeft : Alignment.centerRight,
              child: button(),
            ),
          ],
        );

        // Large accessibility fonts or a narrow window need their own line
        // instead of a button that could conceal most of the synopsis.
        if (lines.isEmpty || width < buttonWidth + 36) return below();
        final last = lines.last;
        final room = rtl ? last.left : width - last.left - last.width;
        if (!overflowed && room < buttonWidth + 8) return below();
        final lineTop = math.max(0.0, paragraphHeight - last.height);
        final lineHeight = paragraphHeight - lineTop;
        final buttonHeight = math.max(44.0, lineHeight);
        final extraBottom = buttonHeight - lineHeight;
        final fadeWidth = math.min(width, buttonWidth + 34);
        final buttonLeft = overflowed
            ? (rtl ? 0.0 : width - buttonWidth)
            : (rtl
                  ? last.left - buttonWidth - 8
                  : last.left + last.width + 8);
        final surface = theme.scaffoldBackgroundColor;
        return Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: extraBottom),
              child: SizedBox(width: width, child: excerpt),
            ),
            if (overflowed)
              Positioned(
                top: lineTop,
                height: lineHeight,
                left: rtl ? 0 : width - fadeWidth,
                width: fadeWidth,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('cinematic-anime-synopsis-fade'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: rtl
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        end: rtl
                            ? Alignment.centerLeft
                            : Alignment.centerRight,
                        colors: [surface.withValues(alpha: 0), surface, surface],
                        stops: [0, 1 - buttonWidth / fadeWidth, 1],
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: buttonLeft,
              top: lineTop,
              width: buttonWidth,
              height: buttonHeight,
              child: button(inline: true),
            ),
          ],
        );
      },
    );
  }
}
