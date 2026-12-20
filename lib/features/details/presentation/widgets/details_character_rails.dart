import 'dart:async';

import 'package:flutter/material.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../core/account/animewitcher_character_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../shared/widgets/paged_rail.dart';
import '../../../characters/presentation/character_card.dart';
import 'details_poster_grid.dart';

const double detailsCharacterRailRowHeight = 198;
const double detailsCharacterRailCardWidth = 110;
const double detailsCharacterRailCardSpacing = 12;
const double detailsCharacterRailTitleVerticalPadding = 8;
const double detailsCharacterRailSectionGap = 18;

/// Absorbs strut / leading differences between [TextPainter] and the
/// rendered [Text] so the extra-tab [TabBarView] is never a few pixels short.
const double detailsCharacterRailsHeightSlack = 16;

double detailsCharacterRailTitleBlockHeight(
  BuildContext context,
  String title, {
  double maxWidth = double.infinity,
}) {
  final style = Theme.of(context).textTheme.titleLarge
      ?.copyWith(fontWeight: FontWeight.w800);
  final painter = TextPainter(
    text: TextSpan(text: title, style: style),
    textDirection: Directionality.maybeOf(context) ?? TextDirection.rtl,
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: 2,
  );
  try {
    painter.layout(
      maxWidth: maxWidth.isFinite && maxWidth > 0 ? maxWidth : double.infinity,
    );
    return detailsCharacterRailTitleVerticalPadding * 2 + painter.height;
  } finally {
    painter.dispose();
  }
}

/// Intrinsic height of [DetailsCharacterRails] so extra-tabs can size the
/// nested [TabBarView] instead of giving characters their own vertical scroll.
double detailsCharacterRailsHeight(
  BuildContext context, {
  required bool hasMain,
  required bool hasSupporting,
  double maxWidth = double.infinity,
}) {
  var height = 0.0;
  if (hasMain) {
    height += detailsCharacterRailTitleBlockHeight(
      context,
      animeWitcherMainCharactersHeader,
      maxWidth: maxWidth,
    );
    height += detailsCharacterRailRowHeight;
  }
  if (hasMain && hasSupporting) {
    height += detailsCharacterRailSectionGap;
  }
  if (hasSupporting) {
    height += detailsCharacterRailTitleBlockHeight(
      context,
      animeWitcherSupportingCharactersHeader,
      maxWidth: maxWidth,
    );
    height += detailsCharacterRailRowHeight;
  }
  if (height > 0) height += detailsCharacterRailsHeightSlack;
  return height;
}

class DetailsCharacterRails extends StatefulWidget {
  const DetailsCharacterRails({
    super.key,
    required this.cast,
    required this.onCharacterTap,
    this.onShowMore,
  });

  /// Published cast snapshot; replace the list when its actors change.
  final List<Actor> cast;
  final void Function(Actor actor) onCharacterTap;
  final void Function(String role)? onShowMore;

  static bool isMainCast(Actor actor) =>
      switch (actor.role?.trim().toLowerCase()) {
        'شخصية رئيسية' || 'main' => true,
        _ => false,
      };

  @override
  State<DetailsCharacterRails> createState() => _DetailsCharacterRailsState();
}

typedef _CastRailPreview = ({
  List<Actor> main,
  List<Actor> supporting,
  int mainCount,
  int supportingCount,
  Set<String> duplicateHeroIds,
});

class _DetailsCharacterRailsState extends State<DetailsCharacterRails> {
  _CastRailPreview? _preview;

  @override
  void didUpdateWidget(covariant DetailsCharacterRails oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.cast, widget.cast)) _preview = null;
  }

  _CastRailPreview _projectCast(List<Actor> cast) {
    // A provider can supply its complete cast. Keep the rendered prefix,
    // but count every role to preserve Show More and the rail's reset rules.
    final main = <Actor>[];
    final supporting = <Actor>[];
    var mainCount = 0;
    var supportingCount = 0;
    for (final actor in cast) {
      if (DetailsCharacterRails.isMainCast(actor)) {
        mainCount++;
        if (main.length < animeWitcherAnimeCastStripLimit) main.add(actor);
      } else {
        supportingCount++;
        if (supporting.length < animeWitcherAnimeCastStripLimit) {
          supporting.add(actor);
        }
      }
    }
    final seen = <String>{};
    final duplicated = <String>{};
    for (final actor in [...main, ...supporting]) {
      final id = actor.id?.trim();
      if (id != null && id.isNotEmpty && !seen.add(id)) duplicated.add(id);
    }
    return (
      main: main,
      supporting: supporting,
      mainCount: mainCount,
      supportingCount: supportingCount,
      duplicateHeroIds: duplicated,
    );
  }

  @override
  Widget build(BuildContext context) {
    final (
      :main,
      :supporting,
      :mainCount,
      :supportingCount,
      :duplicateHeroIds,
    ) = _preview ??= _projectCast(
      widget.cast,
    );
    if (main.isEmpty && supporting.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (main.isNotEmpty)
          _CharacterRoleRail(
            title: appText(
              context,
              english: 'Main Characters',
              arabic: animeWitcherMainCharactersHeader,
            ),
            characters: main,
            fetchedCount: mainCount,
            role: 'Main',
            onCharacterTap: widget.onCharacterTap,
            duplicateHeroIds: duplicateHeroIds,
            onShowMore: widget.onShowMore,
          ),
        if (main.isNotEmpty && supporting.isNotEmpty)
          const SizedBox(height: detailsCharacterRailSectionGap),
        if (supporting.isNotEmpty)
          _CharacterRoleRail(
            title: appText(
              context,
              english: 'Supporting Characters',
              arabic: animeWitcherSupportingCharactersHeader,
            ),
            characters: supporting,
            fetchedCount: supportingCount,
            role: 'Supporting',
            onCharacterTap: widget.onCharacterTap,
            duplicateHeroIds: duplicateHeroIds,
            onShowMore: widget.onShowMore,
          ),
      ],
    );
  }
}

class _CharacterRoleRail extends StatefulWidget {
  const _CharacterRoleRail({
    required this.title,
    required this.characters,
    required this.fetchedCount,
    required this.role,
    required this.onCharacterTap,
    required this.duplicateHeroIds,
    this.onShowMore,
  });

  final String title;
  final List<Actor> characters;
  final int fetchedCount;
  final String role;
  final Set<String> duplicateHeroIds;
  final void Function(Actor actor) onCharacterTap;
  final void Function(String role)? onShowMore;

  @override
  State<_CharacterRoleRail> createState() => _CharacterRoleRailState();
}

class _CharacterRoleRailState extends State<_CharacterRoleRail> {
  static const _nestedTabLock = Duration(milliseconds: 350);

  late final ScrollController _controller;
  var _acceptScroll = false;
  Timer? _unlockTimer;
  List<Widget?>? _cardConfigs;

  @override
  void initState() {
    super.initState();
    _controller = ScrollController(
      initialScrollOffset: 0,
      keepScrollOffset: false,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _lockThenPinToStart());
  }

  @override
  void didUpdateWidget(covariant _CharacterRoleRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.characters, widget.characters) ||
        !identical(oldWidget.duplicateHeroIds, widget.duplicateHeroIds) ||
        oldWidget.role != widget.role) {
      _cardConfigs = null;
    }
    if (oldWidget.fetchedCount != widget.fetchedCount ||
        oldWidget.role != widget.role) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _pinToRtlStart());
    }
  }

  @override
  void dispose() {
    _unlockTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// Offset 0 is the RTL start (right). Nested extra-tab animation can fling
  /// the rail to maxScrollExtent; keep physics locked until that settles.
  void _lockThenPinToStart() {
    _pinToRtlStart();
    _unlockTimer?.cancel();
    _unlockTimer = Timer(_nestedTabLock, () {
      if (!mounted) return;
      _pinToRtlStart();
      setState(() => _acceptScroll = true);
    });
  }

  void _pinToRtlStart() {
    if (!mounted || !_controller.hasClients) return;
    final position = _controller.position;
    if (position.pixels != position.minScrollExtent) {
      _controller.jumpTo(position.minScrollExtent);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showMore =
        animeWitcherCastStripShowsMore(widget.fetchedCount) &&
        widget.onShowMore != null;
    final visibleCount = widget.characters.length;
    const cardWidth = detailsCharacterRailCardWidth;
    const rowHeight = detailsCharacterRailRowHeight;
    const cardStride = cardWidth + detailsCharacterRailCardSpacing;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            vertical: detailsCharacterRailTitleVerticalPadding,
          ),
          child: Text(
            widget.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        SizedBox(
          height: rowHeight,
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: PagedRail(
              key: ValueKey('details-character-rail-${widget.role}'),
              controller: _controller,
              physics: _acceptScroll
                  ? const BouncingScrollPhysics()
                  : const NeverScrollableScrollPhysics(),
              itemExtent: cardStride,
              // A character tab has two short rails. Keep the next three
              // cards warm instead of decoding both complete rails on open.
              cacheExtent: 3 * cardStride,
              padding: EdgeInsets.zero,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: detailsCharacterRailCardSpacing),
              itemCount: visibleCount + (showMore ? 1 : 0),
              itemBuilder: (context, index) {
                if (showMore && index >= visibleCount) {
                  return SizedBox(
                    key: ValueKey('details-character-${widget.role}-more'),
                    width: cardWidth,
                    height: rowHeight,
                    child: DetailsShowMoreTile(
                      compact: true,
                      onTap: () => widget.onShowMore!(widget.role),
                    ),
                  );
                }
                return _cardAt(index);
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _cardAt(int index) {
    final actor = widget.characters[index];
    // Plain Actor fields are final. A custom subtype can still supply
    // changing getters, so it must rebuild rather than reuse a card.
    final cache = actor.runtimeType == Actor
        ? _cardConfigs ??= List<Widget?>.filled(
            widget.characters.length,
            null,
            growable: false,
          )
        : null;
    final cached = cache?[index];
    if (cached != null) return cached;
    final id = actor.id?.trim() ?? '';
    final card = SizedBox(
      width: detailsCharacterRailCardWidth,
      height: detailsCharacterRailRowHeight,
      child: CharacterPosterCard(
        key: ValueKey('details-character-${widget.role}-$index'),
        character: AnimeWitcherCharacterHit(
          id: id,
          name: actor.name,
          imageUrl: actor.image,
          likes: actor.likes,
        ),
        // Keep valid duplicates tappable, but Flutter must never collect two
        // Hero registrations for one id during a details-route transition.
        heroEnabled: !widget.duplicateHeroIds.contains(id),
        isInteractive: id.isNotEmpty,
        onTap: () => widget.onCharacterTap(actor),
      ),
    );
    if (cache != null) cache[index] = card;
    return card;
  }
}
