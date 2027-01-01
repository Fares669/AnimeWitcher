import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/catalog_vocabulary.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../details_controller.dart';
import 'anime_information_section.dart';
import 'details_anime_news.dart';
import 'details_comments_preview.dart';
import 'details_hero_synopsis.dart';

typedef AnimeOverviewExtraTabsBuilder = Widget Function(
  BuildContext context,
  MultimediaItem item,
);
typedef AnimeOverviewGenreTap = void Function(
  BuildContext context,
  MultimediaItem item,
  String genre,
);

/// A full-height modal like Search's filter panel, but entering from above.
/// Keep the underlying detail and its CardFlight mounted, including scroll
/// position, playback target, and the shared details provider.
Future<void> showAnimeOverviewSheet({
  required BuildContext context,
  required MultimediaItem item,
  required MultimediaItem entryItem,
  required AnimeOverviewExtraTabsBuilder extraTabsBuilder,
  AnimeOverviewGenreTap? onGenreTap,
}) async {
  if (ModalRoute.isCurrentOf(context) == false) return;
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final container = ProviderScope.containerOf(context, listen: false);
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black54,
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 290),
    routeSettings: const RouteSettings(name: 'anime-overview'),
    pageBuilder: (_, _, _) => themes.wrap(
      UncontrolledProviderScope(
        container: container,
        child: _AnimeOverviewSheet(
          initialItem: item,
          entryItem: entryItem,
          extraTabsBuilder: extraTabsBuilder,
          onGenreTap: onGenreTap,
        ),
      ),
    ),
    transitionBuilder: (_, animation, _, child) => reduceMotion
        ? child
        : SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, -1),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
            child: child,
          ),
  );
}

class _AnimeOverviewSheet extends ConsumerWidget {
  const _AnimeOverviewSheet({
    required this.initialItem,
    required this.entryItem,
    required this.extraTabsBuilder,
    this.onGenreTap,
  });

  final MultimediaItem initialItem;
  final MultimediaItem entryItem;
  final AnimeOverviewExtraTabsBuilder extraTabsBuilder;
  final AnimeOverviewGenreTap? onGenreTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final details = ref.watch(
      detailsControllerProvider(detailsControllerKey(entryItem)),
    );
    final item = details.item ?? details.details.value ?? initialItem;
    final surface = Theme.of(context).colorScheme.surfaceContainerLow;
    return SafeArea(
      bottom: false,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final wide = bounds.maxWidth >= 700;
          const round = Radius.circular(26);
          return Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                wide ? 22 : 0,
                8,
                wide ? 22 : 0,
                wide ? 22 : 0,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: ClipRRect(
                  borderRadius: wide
                      ? const BorderRadius.all(round)
                      : const BorderRadius.vertical(top: round),
                  child: ScaffoldMessenger(
                    child: Scaffold(
                      key: const ValueKey('cinematic-anime-overview'),
                      backgroundColor: surface,
                      body: FocusTraversalGroup(
                        policy: ReadingOrderTraversalPolicy(),
                        child: _OverviewContents(
                          item: item,
                          resolved: details.details.asData?.value,
                          fallbackSynopsis: initialItem.description,
                          trailers: details.trailers,
                          extraTabsBuilder: extraTabsBuilder,
                          onGenreTap: onGenreTap,
                          wide: wide,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _OverviewContents extends StatefulWidget {
  const _OverviewContents({
    required this.item,
    required this.resolved,
    required this.fallbackSynopsis,
    required this.trailers,
    required this.extraTabsBuilder,
    required this.wide,
    this.onGenreTap,
  });

  final MultimediaItem item;
  final MultimediaItem? resolved;
  final String? fallbackSynopsis;
  final AsyncValue<List<Trailer>> trailers;
  final AnimeOverviewExtraTabsBuilder extraTabsBuilder;
  final bool wide;
  final AnimeOverviewGenreTap? onGenreTap;

  @override
  State<_OverviewContents> createState() => _OverviewContentsState();
}

class _OverviewContentsState extends State<_OverviewContents> {
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.pageDown ||
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.pageUp ||
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      _ => null,
    };
    if (direction == null || !_scrollController.hasClients) {
      return KeyEventResult.ignored;
    }
    final arrow =
        event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.arrowDown;
    if (arrow) {
      if (!context.isTv) return KeyEventResult.ignored;
      // Keep native directional traversal on TV. If the next visible item
      // is only text, enable scrolling without jumping out of the sheet.
      final focus = FocusManager.instance.primaryFocus;
      if (focus?.focusInDirection(direction) == true) {
        return KeyEventResult.handled;
      }
    }
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return KeyEventResult.ignored;
    final delta =
        position.viewportDimension *
        (direction == TraversalDirection.down ? 0.7 : -0.7);
    final target = (position.pixels + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (target != position.pixels) {
      if (MediaQuery.disableAnimationsOf(context)) {
        position.jumpTo(target);
      } else {
        unawaited(
          position.animateTo(
            target,
            duration: const Duration(milliseconds: 190),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final colors = Theme.of(context).colorScheme;
    final description = item.description?.trim().isNotEmpty == true
        ? item.description
        : widget.fallbackSynopsis;
    final gutter = widget.wide ? 32.0 : 20.0;
    final bodyPadding = EdgeInsets.symmetric(horizontal: gutter);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handleKeyEvent,
      child: Column(
        children: [
          _OverviewHeader(title: catalogDisplayTitle(context, item)),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.55),
          ),
          Expanded(
            child: CustomScrollView(
              key: const ValueKey('cinematic-anime-overview-scroll'),
              // Do not pick up the underlying details screen's scroll controller.
              primary: false,
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: bodyPadding.copyWith(top: 21),
                  sliver: SliverList.list(
                    children: [
                      _OverviewSection(
                        title: appText(
                          context,
                          english: 'Synopsis',
                          arabic: 'القصة',
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            DetailsHeroSynopsis(
                              original: description,
                              resolved: widget.resolved,
                              mode: DetailsHeroSynopsisMode.full,
                            ),
                            _SynopsisMetadata(item: item),
                          ],
                        ),
                      ),
                      const SizedBox(height: 26),
                      _OverviewSection(
                        title: appText(
                          context,
                          english: 'Information',
                          arabic: 'المعلومات',
                        ),
                        child: _OverviewInformation(
                          item: item,
                          onGenreTap: widget.onGenreTap,
                        ),
                      ),
                      const SizedBox(height: 26),
                      _OverviewSection(
                        title: appText(
                          context,
                          english: 'Trailers',
                          arabic: 'العروض الدعائية',
                        ),
                        child: _OverviewTrailers(
                          trailers: widget.trailers,
                          initial: item.trailers,
                        ),
                      ),
                    ],
                  ),
                ),
                SliverPadding(
                  padding: bodyPadding.copyWith(top: 26),
                  sliver: SliverToBoxAdapter(
                    child: _OverviewSection(
                      title: appText(
                        context,
                        english: 'Explore',
                        arabic: 'استكشف الأنمي',
                      ),
                      child: Builder(
                        builder: (context) =>
                            widget.extraTabsBuilder(context, item),
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: bodyPadding.copyWith(top: 24),
                  sliver: SliverToBoxAdapter(
                    child: DetailsAnimeNews(item: item, showEmptyState: true),
                  ),
                ),
                SliverPadding(
                  padding: bodyPadding.copyWith(top: 22),
                  sliver: DetailsCommentsPreview(item: item, sliver: true),
                ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 16 + MediaQuery.viewPaddingOf(context).bottom,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OverviewHeader extends StatelessWidget {
  const _OverviewHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(11, 11, 11, 12),
      child: Row(
        children: [
          // Match the close target so the heading is truly centered, also in RTL.
          const SizedBox(width: 48),
          Expanded(
            child: Column(
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    textDirection: catalogTextDirection(
                      title,
                      fallback: Directionality.of(context),
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      height: 1.25,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  appText(
                    context,
                    english: 'Anime details',
                    arabic: 'تفاصيل الأنمي',
                  ),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 48,
            height: 48,
            child: IconButton.filledTonal(
              key: const ValueKey('cinematic-anime-overview-close'),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close_rounded, size: 23),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverviewSection extends StatelessWidget {
  const _OverviewSection({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 10),
        child,
      ],
    );
  }
}

class _SynopsisMetadata extends StatelessWidget {
  const _SynopsisMetadata({required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    final year = item.year;
    final duration = item.duration;
    final type = cleanAnimeInfoValue(item.catalogType);
    final rating = cleanAnimeInfoValue(item.contentRating);
    final english = appUsesEnglish(context);
    final facts = <(IconData?, String)>[
      if (year != null && year > 0) (null, '$year'),
      if (duration != null && duration > 0)
        (
          Icons.schedule_rounded,
          appText(
            context,
            english: '${localizations.formatDecimal(duration)} min',
            arabic: '${localizations.formatDecimal(duration)} د',
          ),
        ),
      if (type != null)
        (null, english ? catalogEnglishLabel('types', type) : type),
      if (rating != null)
        (null, english ? catalogEnglishLabel('ageRatings', rating) : rating),
    ];
    if (facts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 13),
      child: Wrap(
        spacing: 7,
        runSpacing: 7,
        children: [
          for (final (icon, text) in facts)
            _OverviewChip(icon: icon, text: text, soft: true),
        ],
      ),
    );
  }
}

final _genresSeparator = RegExp(r'[,،|/]');

class _OverviewInformation extends StatelessWidget {
  const _OverviewInformation({required this.item, this.onGenreTap});

  final MultimediaItem item;
  final AnimeOverviewGenreTap? onGenreTap;

  @override
  Widget build(BuildContext context) {
    final english = appUsesEnglish(context);
    final theme = Theme.of(context);
    final chipLabel = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurface,
      fontWeight: FontWeight.w600,
    );
    final genres = <String, String>{};
    for (final tag in item.tags ?? const <String>[]) {
      for (final raw in tag.split(_genresSeparator)) {
        final value = cleanAnimeInfoValue(raw);
        if (value != null) {
          final label = english ? catalogEnglishLabel('genres', value) : value;
          genres.putIfAbsent(label, () => value);
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimeInformationSection(
          item: item,
          empty: genres.isNotEmpty
              ? null
              : _MutedText(
                  appText(
                    context,
                    english: 'No additional information yet.',
                    arabic: 'لا توجد معلومات إضافية بعد.',
                  ),
                ),
        ),
        if (genres.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final genre in genres.entries)
                if (onGenreTap case final open?)
                  ActionChip(
                    // ChipTheme's standalone TextStyle does not inherit the
                    // bundled Arabic font. Carry the page's actual label
                    // typography into RawChip, just like the metadata chips.
                    labelStyle: chipLabel,
                    label: Text(
                      genre.key,
                      style: chipLabel,
                      textDirection: catalogTextDirection(
                        genre.key,
                        fallback: Directionality.of(context),
                      ),
                    ),
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    shape: const StadiumBorder(),
                    onPressed: () => open(context, item, genre.value),
                  )
                else
                  _OverviewChip(text: genre.key),
            ],
          ),
        ],
      ],
    );
  }
}

class _OverviewChip extends StatelessWidget {
  const _OverviewChip({required this.text, this.icon, this.soft = false});

  final String text;
  final IconData? icon;
  final bool soft;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = Text(
      text,
      style: theme.textTheme.labelMedium?.copyWith(
        color: colors.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(soft ? 6 : 99),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        child: icon == null
            ? label
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13, color: colors.onSurfaceVariant),
                  const SizedBox(width: 5),
                  Flexible(child: label),
                ],
              ),
      ),
    );
  }
}

List<Uri> _trailerLinks(List<Trailer>? trailers) {
  final links = <Uri>{};
  for (final trailer in trailers ?? const <Trailer>[]) {
    final uri = Uri.tryParse(trailer.url.trim());
    if (uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty) {
      links.add(uri);
    }
  }
  return links.toList(growable: false);
}

class _OverviewTrailers extends StatelessWidget {
  const _OverviewTrailers({required this.trailers, required this.initial});

  final AsyncValue<List<Trailer>> trailers;
  final List<Trailer>? initial;

  @override
  Widget build(BuildContext context) {
    final links = _trailerLinks(trailers.value ?? initial);
    if (links.isEmpty) {
      return _MutedText(
        trailers.hasError
            ? appText(
                context,
                english: 'Trailers could not be loaded.',
                arabic: 'تعذر تحميل العروض الدعائية.',
              )
            : trailers.isLoading && !trailers.hasValue
            ? appText(
                context,
                english: 'Loading trailers…',
                arabic: 'جارٍ تحميل العروض الدعائية…',
              )
            : appText(
                context,
                english: 'No trailers available yet.',
                arabic: 'لا تتوفر عروض دعائية بعد.',
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < links.length; index++) ...[
          if (index > 0) const SizedBox(height: 8),
          _TrailerLink(
            uri: links[index],
            label: links.length == 1
                ? appText(
                    context,
                    english: 'Watch trailer',
                    arabic: 'شاهد العرض الدعائي',
                  )
                : appText(
                    context,
                    english: 'Trailer ${index + 1}',
                    arabic: 'العرض الدعائي ${index + 1}',
                  ),
          ),
        ],
      ],
    );
  }
}

class _TrailerLink extends StatelessWidget {
  const _TrailerLink({required this.uri, required this.label});

  final Uri uri;
  final String label;

  Future<void> _open(BuildContext context) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } on Exception {
      // Some TV and desktop installations have no suitable browser.
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          appText(
            context,
            english: 'Could not open the trailer.',
            arabic: 'تعذّر فتح العرض الدعائي.',
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
        leading: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(
              Icons.play_arrow_rounded,
              color: colors.onPrimaryContainer,
            ),
          ),
        ),
        title: Text(label),
        subtitle: Text(
          uri.host,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.start,
        ),
        trailing: const Icon(Icons.open_in_new_rounded, size: 18),
        onTap: () => unawaited(_open(context)),
      ),
    );
  }
}

class _MutedText extends StatelessWidget {
  const _MutedText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
