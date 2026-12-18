// Laid out after Harbor's search overlay (src/components/search/*).
// Harbor: Copyright (c) 2026 Harbor, MIT License — see THIRD_PARTY_NOTICES.md.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/fallback_poster_image.dart';
import '../../../../shared/widgets/poster_plate.dart';
import '../search_text_direction.dart';

/// Which results the tabs above them show.
enum _ResultKind { all, series, movies, animation, manga, characters }

/// The results shown while the search box is typed in: the best match on its
/// own with an open button, the other entries of the same series as posters,
/// then each kind as a short list — series and films, and when every category
/// is searched, animation, manga and characters too — with tabs counting each
/// kind. Enter, or "all results", still runs the full search.
///
/// Pass new result lists whenever their contents change. Loading-only updates
/// can then reuse the current bounded preview without scanning titles again.
class SearchInstantResults extends StatefulWidget {
  const SearchInstantResults({
    super.key,
    required this.items,
    required this.loading,
    required this.onOpen,
    required this.onSeeAll,
    this.animation = const <MultimediaItem>[],
    this.manga = const <MultimediaItem>[],
    this.characters = const <Actor>[],
    this.onOpenCharacter,
    this.firstFocusNode,
    this.onClose,
  });

  /// Closes the floating panel the results sit in; no button without it.
  final VoidCallback? onClose;

  /// Anime: series and films.
  final List<MultimediaItem> items;

  /// The other categories, when every one is searched.
  final List<MultimediaItem> animation;
  final List<MultimediaItem> manga;
  final List<Actor> characters;
  final ValueChanged<Actor>? onOpenCharacter;

  /// A newer search is on its way; the results shown are the last ones.
  final bool loading;
  final ValueChanged<MultimediaItem> onOpen;
  final VoidCallback onSeeAll;

  /// Focus for the best match, so the arrow keys reach the results.
  final FocusNode? firstFocusNode;

  static bool isMovie(MultimediaItem item) =>
      item.contentType == MultimediaContentType.movie;

  static final _seasonSuffix = RegExp(
    r'\s+(season|part|s)\s*\d+.*$|\s+\d+(st|nd|rd|th)\s+season.*$',
  );

  /// The shared name of a series: the title before a colon, or with a
  /// trailing season or part number taken off.
  static String seriesNameOf(String title) {
    final colon = title.indexOf(':');
    final head = (colon == -1 ? title : title.substring(0, colon))
        .toLowerCase()
        .trim();
    final suffix = _seasonSuffix.firstMatch(head);
    return suffix == null ? head : head.substring(0, suffix.start).trimRight();
  }

  static bool _asciiLetter(int unit) => unit >= 0x61 && unit <= 0x7a;

  static bool _containsSeriesName(
    String title,
    String name, {
    required bool wordStart,
    required bool wordEnd,
  }) {
    var match = title.indexOf(name);
    while (match >= 0) {
      final end = match + name.length;
      final startsInsideWord =
          wordStart && match > 0 && _asciiLetter(title.codeUnitAt(match - 1));
      final endsInsideWord =
          wordEnd && end < title.length && _asciiLetter(title.codeUnitAt(end));
      if (!startsInsideWord && !endsInsideWord) return true;
      match = title.indexOf(name, match + 1);
    }
    return false;
  }

  /// Other entries of [top]'s series among [items]: sequels, prequels and
  /// films, by name, as the catalogue lists no relations in its search.
  static List<MultimediaItem> sameSeries(
    MultimediaItem top,
    Iterable<MultimediaItem> items,
  ) {
    final name = seriesNameOf(top.title);
    if (name.length < 3) return const <MultimediaItem>[];
    // In ASCII names, a fragment like "Monster" in "Pocket Monsters" is
    // not the same name. Preserve punctuation, attached sequel numbers,
    // complete names in subtitles and the existing rules for other scripts.
    final asciiName = name.codeUnits.every((unit) => unit < 0x80);
    final wordStart = asciiName && _asciiLetter(name.codeUnitAt(0));
    final wordEnd = asciiName && _asciiLetter(name.codeUnitAt(name.length - 1));
    final matches = <MultimediaItem>[];
    for (final item in items) {
      if (item.url == top.url ||
          !_containsSeriesName(
            item.title.toLowerCase(),
            name,
            wordStart: wordStart,
            wordEnd: wordEnd,
          )) {
        continue;
      }
      matches.add(item);
      if (matches.length == 10) break;
    }
    return matches.toList(growable: false);
  }

  @override
  State<SearchInstantResults> createState() => _SearchInstantResultsState();
}

typedef _PreviewRows = (String, String, List<MultimediaItem>);
typedef _PreviewAnime = ({
  List<MultimediaItem> series,
  List<MultimediaItem> movies,
  bool canReuse,
});

_PreviewAnime _partitionPreviewAnime(List<MultimediaItem> items) {
  final series = <MultimediaItem>[];
  final movies = <MultimediaItem>[];
  var canReuse = true;
  for (final item in items) {
    (SearchInstantResults.isMovie(item) ? movies : series).add(item);
    // A provider subclass can override contentType. Keep the existing
    // projection behavior for those items when a preview tab changes.
    canReuse = canReuse && item.runtimeType == MultimediaItem;
  }
  return (series: series, movies: movies, canReuse: canReuse);
}

class _SearchInstantProjection {
  _SearchInstantProjection({
    required this.kind,
    required this.items,
    required this.animation,
    required this.manga,
    required this.anime,
  }) {
    final (:series, :movies, canReuse: _) = anime;

    // The best match comes from the kind shown, anime first.
    final List<MultimediaItem> pool = switch (kind) {
      _ResultKind.all =>
        items.isNotEmpty
            ? items
            : animation.isNotEmpty
            ? animation
            : manga,
      _ResultKind.series => series,
      _ResultKind.movies => movies,
      _ResultKind.animation => animation,
      _ResultKind.manga => manga,
      _ResultKind.characters => const <MultimediaItem>[],
    };
    top = pool.isEmpty ? null : pool.first;
    final topMatch = top;
    related = kind != _ResultKind.all || topMatch == null
        ? const <MultimediaItem>[]
        : SearchInstantResults.sameSeries(
            topMatch,
            items.followedBy(animation),
          );

    final groups = kind == _ResultKind.all
        ? [
            ('Series', 'مسلسلات', series),
            ('Movies', 'أفلام', movies),
            ('Animation', 'انميشن', animation),
            ('Manga', 'مانجا', manga),
          ]
        : [('More', 'المزيد', pool)];

    for (final (english, arabic, items) in groups) {
      // Build at most the visible rows, after excluding duplicate top URLs.
      final rows = items
          .where((item) => item.url != topMatch?.url)
          .take(6)
          .toList(growable: false);
      if (rows.isNotEmpty) sections.add((english, arabic, rows));
    }
  }

  final _ResultKind kind;
  final List<MultimediaItem> items;
  final List<MultimediaItem> animation;
  final List<MultimediaItem> manga;
  final _PreviewAnime anime;
  int get seriesCount => anime.series.length;
  int get movieCount => anime.movies.length;
  late final MultimediaItem? top;
  late final List<MultimediaItem> related;
  final sections = <_PreviewRows>[];

  bool matches(SearchInstantResults widget, _ResultKind selected) =>
      selected == kind &&
      identical(items, widget.items) &&
      identical(animation, widget.animation) &&
      identical(manga, widget.manga);
}

class _SearchInstantResultsState extends State<SearchInstantResults> {
  _ResultKind _kind = _ResultKind.all;
  _SearchInstantProjection? _projection;
  _SearchInstantProjection? _animeOnlyAll;
  // Preserve the one visible card and its artwork owner across tab changes.
  // The keyed flight marker stays outside: pending and returning routes must
  // lose their old origin even if two results share their artwork.
  var _topMatch = GlobalKey();
  int _topPresses = 0;

  static (String?, String, MultimediaContentType)? _target(
    MultimediaItem? item,
  ) => item == null ? null : (item.provider, item.url, item.contentType);

  final _mediaTabFocus = <_ResultKind, FocusNode>{};

  @override
  void dispose() {
    for (final node in _mediaTabFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _recoverUnavailableMediaTab(_PreviewAnime anime) {
    bool available(_ResultKind kind) => switch (kind) {
      _ResultKind.series => anime.series.isNotEmpty,
      _ResultKind.movies => anime.movies.isNotEmpty,
      _ResultKind.animation => widget.animation.isNotEmpty,
      _ResultKind.manga => widget.manga.isNotEmpty,
      _ResultKind.all || _ResultKind.characters => true,
    };

    if (!available(_kind)) _kind = _ResultKind.all;

    for (final entry in _mediaTabFocus.entries) {
      if (!entry.value.hasPrimaryFocus || available(entry.key)) continue;
      // Wait until the old chip detaches; its default focus fallback would
      // otherwise override this request. Leave newer focus outside the panel.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            ModalRoute.isCurrentOf(context) == false ||
            FocusManager.instance.primaryFocus != null) {
          return;
        }
        final all = _mediaTabFocus[_ResultKind.all];
        if (all != null && all.context != null && all.canRequestFocus) {
          FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
            all,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          );
        }
      });
      break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    var projection = _projection;
    if (projection == null || !projection.matches(widget, _kind)) {
      if (_animeOnlyAll?.matches(widget, _ResultKind.all) == false) {
        _animeOnlyAll = null;
      }
      if (_kind == _ResultKind.all && _animeOnlyAll != null) {
        projection = _animeOnlyAll!;
      } else {
        final anime =
            projection != null &&
                identical(projection.items, widget.items) &&
                projection.anime.canReuse
            ? projection.anime
            : _partitionPreviewAnime(widget.items);
        _recoverUnavailableMediaTab(anime);
        projection = _SearchInstantProjection(
          kind: _kind,
          anime: anime,
          items: widget.items,
          animation: widget.animation,
          manga: widget.manga,
        );
        // Hold only the bounded All preview of plain anime results. Returning
        // from a tab need not scan their franchise again. Mixed catalogs and
        // provider subclasses keep their current rebuild behavior.
        if (_kind == _ResultKind.all &&
            projection.top != null &&
            anime.canReuse &&
            widget.animation.isEmpty &&
            widget.manga.isEmpty) {
          _animeOnlyAll = projection;
        }
      }
      // Never deliver a held press (on either action) to a replacement.
      if (_topPresses != 0 &&
          _target(_projection?.top) != _target(projection.top)) {
        _topMatch = GlobalKey();
      }
      _projection = projection;
    }
    final total =
        widget.items.length +
        widget.animation.length +
        widget.manga.length +
        widget.characters.length;
    final top = projection.top;
    final related = projection.related;
    final sections = <Widget>[
      for (final (english, arabic, rows) in projection.sections)
        _Section(
          title: appText(context, english: english, arabic: arabic),
          items: rows,
          onOpen: widget.onOpen,
        ),
    ];
    final showCharacters =
        widget.characters.isNotEmpty &&
        (_kind == _ResultKind.all || _kind == _ResultKind.characters);

    Widget tab(_ResultKind kind, String english, String arabic, int count) {
      if (kind != _ResultKind.all && count == 0) return const SizedBox.shrink();
      // Gold still marks the active fill in the cream theme. Use the darker
      // tone for text on that fill without changing the app-wide chip theme.
      final selectedMediaInk =
          _kind == kind &&
              kind != _ResultKind.characters &&
              colors.brightness == Brightness.light
          ? colors.onPrimaryFixedVariant
          : null;
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: 8),
        child: ChoiceChip(
          key: ValueKey<String>('search-instant-tab-${kind.name}'),
          focusNode: kind == _ResultKind.characters
              ? null
              : _mediaTabFocus.putIfAbsent(kind, FocusNode.new),
          selected: _kind == kind,
          showCheckmark: false,
          label: Text(
            '${appText(context, english: english, arabic: arabic)}  $count',
            style: selectedMediaInk == null
                ? null
                : TextStyle(color: selectedMediaInk),
          ),
          onSelected: (_) => setState(() => _kind = kind),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(99),
          ),
        ),
      );
    }

    final wide = MediaQuery.sizeOf(context).width >= 760;
    final sectionRows = <Widget>[
      if (wide)
        for (var i = 0; i < sections.length; i += 2)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: sections[i]),
                const SizedBox(width: 28),
                Expanded(
                  child: i + 1 < sections.length
                      ? sections[i + 1]
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          )
      else
        for (final list in sections)
          Padding(padding: const EdgeInsets.only(bottom: 18), child: list),
    ];

    final onClose = widget.onClose;
    final closeLabel = appText(
      context,
      english: 'Close search preview',
      arabic: 'إغلاق معاينة البحث',
    );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Results stay while the next ones load, under a thin bar.
        SizedBox(
          height: 2,
          child: widget.loading
              ? const LinearProgressIndicator(minHeight: 2)
              : null,
        ),
        Flexible(
          child: ListView(
            key: const ValueKey<String>('search-instant-results'),
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
            children: [
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          tab(_ResultKind.all, 'All', 'الكل', total),
                          tab(
                            _ResultKind.series,
                            'Series',
                            'مسلسلات',
                            projection.seriesCount,
                          ),
                          tab(
                            _ResultKind.movies,
                            'Movies',
                            'أفلام',
                            projection.movieCount,
                          ),
                          tab(
                            _ResultKind.animation,
                            'Animation',
                            'انميشن',
                            widget.animation.length,
                          ),
                          tab(
                            _ResultKind.manga,
                            'Manga',
                            'مانجا',
                            widget.manga.length,
                          ),
                          tab(
                            _ResultKind.characters,
                            'Characters',
                            'شخصيات',
                            widget.characters.length,
                          ),
                        ],
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey<String>('search-instant-see-all'),
                    onPressed: widget.onSeeAll,
                    icon: const Icon(Icons.manage_search_rounded, size: 18),
                    label: Text(
                      appText(
                        context,
                        english: 'All results',
                        arabic: 'كل النتائج',
                      ),
                    ),
                  ),
                  if (onClose != null) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: '$closeLabel (Esc)',
                      excludeFromSemantics: true,
                      child: MergeSemantics(
                        child: Semantics(
                          label: closeLabel,
                          child: IconButton(
                            key: const ValueKey<String>('search-instant-close'),
                            onPressed: onClose,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 14),
              if (top != null)
                Listener(
                  onPointerDown: (_) => _topPresses++,
                  onPointerUp: (_) => _topPresses--,
                  onPointerCancel: (_) => _topPresses--,
                  child: CardFlightSource(
                    key: ValueKey(_target(top)),
                    child: _TopMatch(
                      key: _topMatch,
                      item: top,
                      onOpen: widget.onOpen,
                      focusNode: widget.firstFocusNode,
                    ),
                  ),
                )
              else if (!showCharacters)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Text(
                    appText(
                      context,
                      english: 'Nothing of this kind',
                      arabic: 'لا يوجد نتائج من هذا النوع',
                    ),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                ),
              if (related.isNotEmpty && _kind == _ResultKind.all) ...[
                const SizedBox(height: 22),
                _Heading(
                  icon: Icons.auto_awesome_motion_rounded,
                  text: appText(
                    context,
                    english: 'Same series',
                    arabic: 'من نفس السلسلة',
                  ),
                ),
                const SizedBox(height: 10),
                _RelatedSearchRail(items: related, onOpen: widget.onOpen),
              ],
              if (showCharacters) ...[
                const SizedBox(height: 22),
                _Heading(
                  icon: Icons.person_rounded,
                  text: appText(
                    context,
                    english: 'Characters',
                    arabic: 'شخصيات',
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 116,
                  child: ListView.separated(
                    key: const ValueKey<String>('search-instant-characters'),
                    scrollDirection: Axis.horizontal,
                    itemCount: widget.characters.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) => _CharacterBubble(
                      character: widget.characters[index],
                      onOpen: widget.onOpenCharacter,
                    ),
                  ),
                ),
              ],
              if (sectionRows.isNotEmpty) ...[
                const SizedBox(height: 22),
                ...sectionRows,
              ],
            ],
          ),
        ),
      ],
    );
    if (onClose == null) return content;
    // The edit field already handles Escape when it owns focus. Extend only
    // the floating preview's own Close action to the keys of its contents.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false):
            onClose,
      },
      child: content,
    );
  }
}

/// A character's round picture and name.
class _CharacterBubble extends StatelessWidget {
  const _CharacterBubble({required this.character, this.onOpen});

  final Actor character;
  final ValueChanged<Actor>? onOpen;

  @override
  Widget build(BuildContext context) {
    final image = character.image?.trim() ?? '';
    final target = InkWell(
      key: ValueKey<String>('search-instant-character-${character.id}'),
      borderRadius: BorderRadius.circular(12),
      onTap: onOpen == null
          ? null
          : () => CardFlight.run(
              context,
              () => onOpen!(character),
              identity: character.id,
            ),
      child: SizedBox(
        width: 76,
        child: Column(
          children: [
            ClipOval(
              child: SizedBox.square(
                dimension: 68,
                child: image.isEmpty
                    ? PosterPlate(seed: character.name)
                    : FallbackPosterImage(
                        imageUrl: image,
                        malId: null,
                        memCacheWidth: 170,
                        quietNativeDisk: true,
                        placeholder: (_) => PosterPlate(seed: character.name),
                        errorWidget: (_) => PosterPlate(seed: character.name),
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              character.name,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
    return CardFlightSource(key: ValueKey(character.id), child: target);
  }
}

class _Heading extends StatelessWidget {
  const _Heading({required this.text, this.icon});

  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
        ],
        Text(
          text,
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
      ],
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.item, required this.width, this.radius = 10});

  final MultimediaItem item;
  final double width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final imageUrl = item.posterUrl;
    final malId = item.artworkLookupMalId;
    final lookupTitle = item.artworkLookupTitle;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: width,
        height: width * 1.45,
        child: FallbackPosterImage(
          // The top slot stays mounted across tabs. Its pending lookup must
          // not paint into a poster now showing different artwork inputs.
          key: ValueKey((imageUrl, malId, lookupTitle)),
          imageUrl: imageUrl,
          malId: malId,
          title: lookupTitle,
          memCacheWidth: (width * 2.5).round(),
          quietNativeDisk: true,
          coverDecodeSize: _previewCoverSize(context, width),
          placeholder: (_) => PosterPlate(seed: item.title),
          errorWidget: (_) => PosterPlate(seed: item.title),
        ),
      ),
    );
  }
}

Size? _previewCoverSize(BuildContext context, double width) {
  final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
  // At DPR 2 the old 2.5× decode already leaves just 25% headroom.
  // Preserve exact cache keys on high-density screens and on web.
  if (kIsWeb || dpr >= 2 || dpr <= 0 || !dpr.isFinite) return null;
  return Size(width, width * 1.45) * (dpr * 1.25);
}

/// "Series • 2002 • ★ 8.4".
String _metaLine(BuildContext context, MultimediaItem item) {
  final parts = <String>[
    switch (item.contentType) {
      MultimediaContentType.movie => appText(
        context,
        english: 'Movie',
        arabic: 'فيلم',
      ),
      MultimediaContentType.manga => appText(
        context,
        english: 'Manga',
        arabic: 'مانجا',
      ),
      _ => appText(context, english: 'Series', arabic: 'مسلسل'),
    },
    if (item.year != null && item.year! > 0) '${item.year}',
  ];
  return parts.join('  •  ');
}

class _Score extends StatelessWidget {
  const _Score({required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context) {
    final score = item.score;
    if (score == null || score <= 0) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('  •  '),
        const Icon(Icons.star_rounded, size: 16, color: Color(0xFFF5A623)),
        const SizedBox(width: 2),
        Text(score.toStringAsFixed(score == score.roundToDouble() ? 0 : 1)),
      ],
    );
  }
}

class _TopMatch extends StatelessWidget {
  const _TopMatch({
    super.key,
    required this.item,
    required this.onOpen,
    this.focusNode,
  });

  final MultimediaItem item;
  final ValueChanged<MultimediaItem> onOpen;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    void open() =>
        CardFlight.run(context, () => onOpen(item), identity: item.url);

    // Both pointer targets open the same result. Let the card, which names
    // that result, own the only keyboard stop and assistive activation.
    final openAffordance = ExcludeFocus(
      child: ExcludeSemantics(
        child: FilledButton.icon(
          key: const ValueKey<String>('search-instant-open'),
          onPressed: open,
          style: FilledButton.styleFrom(
            backgroundColor: colors.onSurface,
            foregroundColor: colors.surface,
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          ),
          icon: const Icon(Icons.play_arrow_rounded),
          label: Text(appText(context, english: 'Open', arabic: 'فتح')),
        ),
      ),
    );
    final card = Material(
      key: const ValueKey<String>('search-instant-top'),
      color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        focusNode: focusNode,
        onTap: open,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _Poster(item: item, width: 72, radius: 10),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      appText(
                        context,
                        english: 'Top match',
                        arabic: 'أفضل نتيجة',
                      ),
                      style: TextStyle(
                        color: colors.brightness == Brightness.light
                            ? colors.onPrimaryFixedVariant
                            : colors.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      catalogDisplayTitle(context, item),
                      textDirection: searchTextDirection(
                        catalogDisplayTitle(context, item),
                        fallback: Directionality.of(context),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    DefaultTextStyle.merge(
                      style: TextStyle(color: colors.onSurfaceVariant),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(_metaLine(context, item)),
                          _Score(item: item),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              openAffordance,
            ],
          ),
        ),
      ),
    );
    return MergeSemantics(child: Semantics(button: true, child: card));
  }
}

class _RelatedSearchRail extends StatelessWidget {
  const _RelatedSearchRail({required this.items, required this.onOpen});

  final List<MultimediaItem> items;
  final ValueChanged<MultimediaItem> onOpen;

  static const _compactHeight = 176.0;
  static const _titleSize = 13.0;
  static const _metaSize = 11.0;
  static const _posterWidth = 92.0;
  static const _captionGap = 6.0;
  static const _titleStyle = TextStyle(
    fontSize: _titleSize,
    fontWeight: FontWeight.w700,
  );
  static const _metaStyle = TextStyle(fontSize: _metaSize);

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final enlarged =
        scaler.scale(_titleSize) > _titleSize ||
        scaler.scale(_metaSize) > _metaSize;
    final width = enlarged
        ? math.max(_posterWidth, scaler.scale(_titleSize) * 5.5)
        : _posterWidth;
    final lines = enlarged ? 2 : 1;
    final height = enlarged
        ? _heightForCaptions(context, scaler, width, lines)
        : _compactHeight;
    return SizedBox(
      height: height,
      child: ListView.separated(
        key: const ValueKey<String>('search-instant-related'),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (context, index) => _RelatedPoster(
          key: ValueKey((items[index].url, index)),
          item: items[index],
          onOpen: onOpen,
          width: width,
          captionLines: lines,
        ),
      ),
    );
  }

  double _heightForCaptions(
    BuildContext context,
    TextScaler scaler,
    double width,
    int lines,
  ) {
    final direction = Directionality.of(context);
    final defaults = DefaultTextStyle.of(context);
    final media = MediaQuery.of(context);
    TextStyle scaledStyle(TextStyle style) => defaults.style
        .merge(style)
        .copyWith(
          fontWeight: media.boldText ? FontWeight.bold : style.fontWeight,
          height: media.lineHeightScaleFactorOverride,
          letterSpacing: media.letterSpacingOverride,
          wordSpacing: media.wordSpacingOverride,
        );
    final titleStyle = scaledStyle(_titleStyle);
    final metaStyle = scaledStyle(_metaStyle);
    // Measure captions for at most ten cards, and only at enlarged type.
    // Keeping the rail lazy means the extra text room never loads extra art
    // or demands larger poster textures.
    final painter = TextPainter(
      textDirection: direction,
      textScaler: scaler,
      locale: Localizations.maybeLocaleOf(context),
      maxLines: lines,
      ellipsis: '…',
      textHeightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    );
    double measure(String label, TextStyle style, TextDirection flow) {
      painter
        ..text = TextSpan(text: label, style: style)
        ..textDirection = flow
        ..layout(maxWidth: width);
      return painter.height;
    }

    var requiredCaptions = 0.0;
    for (final item in items) {
      final name = catalogDisplayTitle(context, item);
      final title = measure(
        name,
        titleStyle,
        searchTextDirection(name, fallback: direction),
      );
      final meta = measure(_metaLine(context, item), metaStyle, direction);
      requiredCaptions = math.max(requiredCaptions, title + meta);
    }
    painter.dispose();
    return math.max(
      _compactHeight,
      _posterWidth * 1.45 + _captionGap + requiredCaptions.ceilToDouble() + 1,
    );
  }
}

class _RelatedPoster extends StatelessWidget {
  const _RelatedPoster({
    super.key,
    required this.item,
    required this.onOpen,
    required this.width,
    required this.captionLines,
  });

  final MultimediaItem item;
  final ValueChanged<MultimediaItem> onOpen;
  final double width;
  final int captionLines;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final target = InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () =>
          CardFlight.run(context, () => onOpen(item), identity: item.url),
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Poster(item: item, width: _RelatedSearchRail._posterWidth),
            const SizedBox(height: _RelatedSearchRail._captionGap),
            Text(
              catalogDisplayTitle(context, item),
              textDirection: searchTextDirection(
                catalogDisplayTitle(context, item),
                fallback: Directionality.of(context),
              ),
              maxLines: captionLines,
              overflow: TextOverflow.ellipsis,
              style: _RelatedSearchRail._titleStyle,
            ),
            Text(
              _metaLine(context, item),
              maxLines: captionLines,
              overflow: captionLines > 1 ? TextOverflow.ellipsis : null,
              style: _RelatedSearchRail._metaStyle.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
    return CardFlightSource(child: target);
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.items,
    required this.onOpen,
  });

  final String title;
  final List<MultimediaItem> items;
  final ValueChanged<MultimediaItem> onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(text: title),
        const SizedBox(height: 8),
        for (final (index, item) in items.indexed)
          CardFlightSource.builder(
            key: ValueKey(('row', item.url, index)),
            builder: (context) => InkWell(
              key: ValueKey<String>('search-instant-row-${item.url}'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => CardFlight.run(
                context,
                () => onOpen(item),
                identity: item.url,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _Poster(item: item, width: 40, radius: 6),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            catalogDisplayTitle(context, item),
                            textDirection: searchTextDirection(
                              catalogDisplayTitle(context, item),
                              fallback: Directionality.of(context),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          DefaultTextStyle.merge(
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.onSurfaceVariant,
                            ),
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(_metaLine(context, item)),
                                _Score(item: item),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
