import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show Bidi, NumberFormat;

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/expandable_text.dart';

const _capacity = BoxConstraints(maxWidth: 600);
const _radius = BorderRadius.all(Radius.circular(16));

/// Character shortcuts scroll with their portrait rather than the app bar.
class CharacterShortcuts extends StatelessWidget {
  const CharacterShortcuts({
    super.key,
    required this.onComments,
    required this.onFavorite,
    required this.onMore,
    required this.isFavorite,
  });

  final VoidCallback? onComments;
  final VoidCallback? onFavorite;
  final VoidCallback? onMore;
  final bool isFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final english = appUsesEnglish(context);
    final comments = english ? 'Comments' : 'التعليقات';
    final more = english ? 'More' : 'المزيد';
    final favoriteAction = isFavorite
        ? (english ? 'Remove from favorites' : 'إزالة من المفضلة')
        : (english ? 'Add to favorites' : 'إضافة إلى المفضلة');
    final actions = [
      (comments, comments, Icons.chat_bubble_outline_rounded, onComments, null),
      (
        english ? 'Favorites' : 'المفضلة',
        favoriteAction,
        isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        onFavorite,
        isFavorite,
      ),
      (more, more, Icons.more_horiz_rounded, onMore, null),
    ];
    final font = theme.textTheme.labelLarge;
    final labelSize = MediaQuery.textScalerOf(context)
        .scale(font?.fontSize ?? 14);
    return Center(
      child: ConstrainedBox(
        constraints: _capacity,
        child: Material(
          color: colors.surfaceContainerHigh,
          shape: const RoundedRectangleBorder(borderRadius: _radius),
          clipBehavior: Clip.antiAlias,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Keep the labels and touch targets readable at larger scales.
              final stack =
                  constraints.maxWidth < actions.length * (labelSize * 5 + 12);
              final style = TextButton.styleFrom(
                foregroundColor: colors.onSurface,
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.padded,
                minimumSize: Size(0, stack ? 48 : 64),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                textStyle: font,
                shape: const RoundedRectangleBorder(),
              );
              final buttons = [
                for (final (label, tooltip, icon, callback, selected)
                    in actions)
                  Tooltip(
                    message: tooltip,
                    excludeFromSemantics: true,
                    child: TextButton(
                      onPressed: callback,
                      style: style,
                      child: Semantics(
                        label: tooltip,
                        selected: selected,
                        excludeSemantics: true,
                        child: Flex(
                          direction: stack ? Axis.horizontal : Axis.vertical,
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 4,
                          children: [
                            Icon(
                              icon,
                              size: 20,
                              color: selected == true ? colors.error : null,
                            ),
                            if (stack)
                              Flexible(child: Text(label))
                            else
                              Text(label, textAlign: TextAlign.center),
                          ],
                        ),
                      ),
                    ),
                  ),
              ];
              return stack
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, button) in buttons.indexed) ...[
                          if (index != 0)
                            Divider(
                              height: 1,
                              thickness: 1,
                              color: colors.outlineVariant,
                            ),
                          button,
                        ],
                      ],
                    )
                  : Row(
                      children: [
                        for (final (index, button) in buttons.indexed) ...[
                          if (index != 0)
                            SizedBox(
                              height: 28,
                              width: 1,
                              child: ColoredBox(color: colors.outlineVariant),
                            ),
                          Expanded(child: button),
                        ],
                      ],
                    );
            },
          ),
        ),
      ),
    );
  }
}

class CharacterProfilePanel extends StatelessWidget {
  const CharacterProfilePanel({super.key, required this.profile});

  final AnimeWitcherCharacterProfile profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final english = appUsesEnglish(context);
    final biography = profile.biographyFor(english ? 'en' : 'ar');
    final japaneseName = profile.japaneseName;
    final malFavorites = profile.malFavorites;
    return Center(
      child: ConstrainedBox(
        constraints: _capacity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: _radius,
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    english ? 'Character profile' : 'معلومات الشخصية',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (biography != null)
                  _ProfileField(
                    label: english ? 'Biography' : 'نبذة عن الشخصية',
                    child: _Biography(text: biography),
                  ),
                if (japaneseName != null)
                  _ProfileField(
                    label: english ? 'Japanese name' : 'الاسم باليابانية',
                    child: _ProfileText(japaneseName),
                  ),
                if (profile.nicknames.isNotEmpty)
                  _ProfileField(
                    label: english ? 'Nicknames' : 'الألقاب',
                    child: _ProfileText(profile.nicknames.join(' · ')),
                  ),
                if (malFavorites != null)
                  _ProfileField(
                    label: english
                        ? 'MyAnimeList favorites'
                        : 'الإضافات إلى المفضلة على MyAnimeList',
                    child: _ProfileText(
                      NumberFormat.decimalPattern(english ? 'en' : 'ar')
                          .format(malFavorites),
                    ),
                  ),
                if (profile.voiceCredits.isNotEmpty)
                  _CreditGroup(
                    key: const PageStorageKey('character-voice-credits'),
                    title: english ? 'Voice actors' : 'مؤدو الأصوات',
                    credits: profile.voiceCredits,
                  ),
                if (profile.mangaAppearances.isNotEmpty)
                  _CreditGroup(
                    key: const PageStorageKey('character-manga-appearances'),
                    title: english ? 'Manga appearances' : 'أعمال المانجا',
                    credits: profile.mangaAppearances,
                    manga: true,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileField extends StatelessWidget {
  const _ProfileField({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        child,
      ],
    );
  }
}

TextDirection _directionOf(String text) =>
    Bidi.detectRtlDirectionality(text) ? TextDirection.rtl : TextDirection.ltr;

TextAlign _alignmentOf(BuildContext context) =>
    Directionality.of(context) == TextDirection.rtl
    ? TextAlign.right
    : TextAlign.left;

class _ProfileText extends StatelessWidget {
  const _ProfileText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: _alignmentOf(context),
    textDirection: _directionOf(text),
    style: Theme.of(context).textTheme.bodyMedium,
  );
}

class _Biography extends StatefulWidget {
  const _Biography({required this.text});

  final String text;

  @override
  State<_Biography> createState() => _BiographyState();
}

class _BiographyState extends State<_Biography> {
  static const _previewLines = 4;
  bool _expanded = false;
  bool _overflows = false;
  Object? _layoutKey;

  @override
  void didUpdateWidget(covariant _Biography oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) _expanded = false;
  }

  @override
  Widget build(BuildContext context) {
    final english = appUsesEnglish(context);
    final direction = _directionOf(widget.text);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    var style = DefaultTextStyle.of(context).style
        .merge(Theme.of(context).textTheme.bodyMedium);
    if (MediaQuery.boldTextOf(context)) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final key = (widget.text, constraints.maxWidth, scaler, locale, style);
        if (_layoutKey != key) {
          _layoutKey = key;
          final painter = TextPainter(
            text: TextSpan(text: widget.text, style: style),
            textDirection: direction,
            locale: locale,
            textScaler: scaler,
            maxLines: _previewLines,
            ellipsis: '…',
          )..layout(maxWidth: constraints.maxWidth);
          _overflows = painter.didExceedMaxLines;
          painter.dispose();
        }
        final text = Text(
          widget.text,
          style: style,
          textDirection: direction,
          textAlign: _alignmentOf(context),
          maxLines: _expanded ? null : _previewLines,
          overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
        );
        if (!_overflows && !_expanded) return text;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExpandableTextReveal(child: text),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(
                _expanded
                    ? (english ? 'Show less' : 'عرض أقل')
                    : (english ? 'Show more' : 'عرض المزيد'),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _CreditGroup extends StatelessWidget {
  const _CreditGroup({
    super.key,
    required this.title,
    required this.credits,
    this.manga = false,
  });

  final String title;
  final List<AnimeWitcherCharacterCredit> credits;
  final bool manga;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      textColor: theme.colorScheme.onSurface,
      expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      title: Text(
        '$title (${credits.length})',
        style: theme.textTheme.labelLarge,
      ),
      children: [_CreditList(credits: credits, manga: manga)],
    );
  }
}

class _CreditList extends StatelessWidget {
  const _CreditList({required this.credits, required this.manga});

  final List<AnimeWitcherCharacterCredit> credits;
  final bool manga;

  @override
  Widget build(BuildContext context) {
    final localizeRole = manga && !appUsesEnglish(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        for (final credit in credits)
          _ProfileText(switch (credit.detail) {
            null => credit.name,
            final detail =>
              '${credit.name} · ${localizeRole ? animeWitcherCharacterRoleLabel(detail) : detail}',
          }),
      ],
    );
  }
}
