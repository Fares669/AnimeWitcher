import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';

/// Details puts both review tallies beside the name unless text needs room.
bool stackReviewPreviewTallies(double innerWidth, double scaledTextSize) =>
    innerWidth < 250 * scaledTextSize / 14;

/// Loading counterpart of the public and account comment/review cards.
class CommentListSkeleton extends StatefulWidget {
  const CommentListSkeleton({
    super.key,
    required this.topInset,
    this.mine = false,
    this.showDownvote = false,
  }) : footer = false,
       _reviewPreview = false,
       loadingLabel = null;

  const CommentListSkeleton.footer({
    super.key,
    this.mine = false,
    this.showDownvote = false,
  }) : topInset = 0,
       footer = true,
       _reviewPreview = false,
       loadingLabel = null;

  /// An inline set of cards, aligned with the actual Details review rows.
  const CommentListSkeleton.reviewPreview({
    super.key,
    required this.loadingLabel,
    this.footer = false,
  }) : topInset = 0,
       mine = false,
       showDownvote = false,
       _reviewPreview = true;

  // Use the same inset as loaded cards. Scaffold already adds the app bar
  // to the nested MediaQuery when its body extends behind the header.
  final double topInset;

  final bool mine;
  final bool footer;
  final bool showDownvote;
  final bool _reviewPreview;
  final String? loadingLabel;

  @override
  State<CommentListSkeleton> createState() => _CommentListSkeletonState();
}

class _CommentListSkeletonState extends State<CommentListSkeleton> {
  // Shuffle once per load, not on account refresh, keyboard or theme changes.
  // Every block of six covers half a line through three lines.
  final _lines = [1, 2, 3, 4, 5, 6]..shuffle();
  final _random = math.Random();
  late final _shapes = [
    for (final n in _lines)
      _CommentShape(
        mine: widget.mine,
        showDownvote: widget.showDownvote,
        name: 74 + _random.nextDouble() * 48,
        time: 48 + _random.nextDouble() * 22,
        widths: [
          for (int i = 0; i < (n ~/ 2); i++) .87 + _random.nextDouble() * .13,
          if (n.isOdd) .5 + _random.nextDouble() * .12,
        ],
      ),
  ];

  Widget _card(BuildContext context, int index) {
    final shape = _shapes[index % _shapes.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: EdgeInsets.all(widget.mine ? 14 : 12),
        child: ShimmerPlaceholder(height: shape.height, shapeBorder: shape),
      ),
    );
  }

  Widget _reviewCards(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context).scale(14);
    final color = Theme.of(context).colorScheme.surfaceContainerLow;
    return LayoutBuilder(
      builder: (context, constraints) {
        final stack = stackReviewPreviewTallies(
          constraints.maxWidth - 28,
          scaled,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < (widget.footer ? 2 : 3); index++) ...[
              if (index != 0) const SizedBox(height: 12),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: _reviewMask(index, stack, scaled / 14),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _reviewMask(int index, bool stack, double scale) {
    final shape = _ReviewPreviewShape(_shapes[index], stack, scale);
    return ShimmerPlaceholder(height: shape.height, shapeBorder: shape);
  }

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(height: widget.mine ? 10 : 8);
    return Semantics(
      container: true,
      excludeSemantics: true,
      liveRegion: true,
      label:
          widget.loadingLabel ??
          AppLocalizations.of(context)?.loading ??
          'جارٍ التحميل...',
      child: widget._reviewPreview
          ? _reviewCards(context)
          : widget.footer
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [_card(context, 0), gap, _card(context, 1)],
            )
          : ListView.separated(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              scrollCacheExtent: const ScrollCacheExtent.pixels(0),
              padding: EdgeInsets.fromLTRB(12, widget.topInset + 12, 12, 0),
              itemCount: (MediaQuery.sizeOf(context).height / 150).ceil(),
              separatorBuilder: (_, _) => gap,
              itemBuilder: _card,
            ),
    );
  }
}

/// One silhouette uses one bounded, motion-aware shimmer per visible card
/// rather than a separate ticker and shader for each line or reaction. The
/// real cards use a right-aligned avatar and Arabic text in either app locale.
class _CommentShape extends ShapeBorder {
  const _CommentShape({
    required this.mine,
    required this.showDownvote,
    required this.name,
    required this.time,
    required this.widths,
  });

  final bool mine;
  final bool showDownvote;
  final double name;
  final double time;
  final List<double> widths;

  double get _textTop => mine ? 94 : 50;
  double get height => _textTop + 20 * widths.length + (mine ? 38 : 56);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final path = Path();
    void bar(double top, double width, double height, {double inset = 0}) {
      final w = math.min(width, rect.width - inset);
      if (w <= 0) return;
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(rect.right - inset - w, rect.top + top, w, height),
          Radius.circular(height / 2),
        ),
      );
    }

    final avatar = math.min(40.0, rect.width);
    path.addOval(Rect.fromLTWH(rect.right - avatar, rect.top, avatar, avatar));
    final available = rect.width - (mine ? 80 : 50);
    bar(5, math.min(name, available), 12, inset: 50);
    bar(26, math.min(time, available), 9, inset: 50);
    if (mine) {
      if (rect.width >= 80) {
        for (final y in [13, 20, 27]) {
          path.addOval(
            Rect.fromCircle(
              center: Offset(rect.left + 10, rect.top + y),
              radius: 2,
            ),
          );
        }
      }
      bar(54, math.min(148, rect.width * .42), 24);
    }
    for (final (i, factor) in widths.indexed) {
      bar(_textTop + i * 20 + 4, rect.width * factor, 12);
    }
    final pairs = showDownvote ? 3 : 2;
    final centerY = rect.top + height - (mine ? 14 : 24);
    _addActionPairs(
      path,
      Rect.fromLTWH(
        rect.left,
        centerY - _actionIconDiameter / 2,
        math.min(rect.width, _actionPairsWidth(pairs)),
        _actionIconDiameter,
      ),
      // Full comment cards explicitly use RTL for the real action row.
      textDirection: TextDirection.rtl,
      pairs: pairs,
    );
    return path;
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => this;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
}

/// Review previews retain the comment widths and theme mask, but move the two
/// action silhouettes to the same edge (and fallback row) as real tallies.
class _ReviewPreviewShape extends ShapeBorder {
  const _ReviewPreviewShape(this.comment, this.stacked, this.textScale);

  final _CommentShape comment;
  final bool stacked;
  final double textScale;

  double get _bodyEnd => (33 + 19 * (comment.widths.length - 1)) * textScale;
  double get _actionHeight => math.max(_actionIconDiameter, 14 * textScale);
  double get _actionTop => stacked ? _bodyEnd + 8 : 0;
  double get height =>
      math.max(36, math.max(_bodyEnd, _actionTop + _actionHeight));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final path = Path();
    final rtl = textDirection == TextDirection.rtl;
    Rect logicalRect(double start, double top, double width, double height) =>
        Rect.fromLTWH(
          rtl ? rect.right - start - width : rect.left + start,
          rect.top + top,
          width,
          height,
        );
    void bar(double start, double top, double width, double height) {
      if (width <= 0) return;
      path.addRRect(
        RRect.fromRectAndRadius(
          logicalRect(start, top, width, height),
          Radius.circular(height / 2),
        ),
      );
    }

    final avatar = math.min(36.0, rect.width);
    if (avatar > 0) path.addOval(logicalRect(0, 0, avatar, avatar));
    const bodyStart = 48.0;
    final available = rect.width - bodyStart;
    if (available <= 0) return path;
    final actionsWidth = math.min(
      _actionPairsWidth(2),
      stacked ? available : math.min(rect.width * .45, available),
    );
    final bodyWidth = available - (stacked ? 0 : actionsWidth + 12);
    bar(
      bodyStart,
      2 * textScale,
      math.min(comment.name, bodyWidth),
      12 * textScale,
    );
    for (final (index, fraction) in comment.widths.indexed) {
      bar(
        bodyStart,
        (22 + 19 * index) * textScale,
        bodyWidth * fraction,
        11 * textScale,
      );
    }

    _addActionPairs(
      path,
      logicalRect(
        stacked ? bodyStart : rect.width - actionsWidth,
        _actionTop,
        actionsWidth,
        _actionHeight,
      ),
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
    );
    return path;
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  ShapeBorder scale(double t) => this;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
}

// Like and reply silhouettes share the same horizontal count/icon geometry
// on cards and compact previews. The caller only places the action row.
const _actionIconDiameter = 15.0;
const _actionCountDiameter = 8.0;
const _actionInnerGap = 4.0;
const _actionPairGap = 14.0;
const _actionPairWidth =
    _actionIconDiameter + _actionInnerGap + _actionCountDiameter;

double _actionPairsWidth(int pairs) =>
    pairs * _actionPairWidth + (pairs - 1) * _actionPairGap;

void _addActionPairs(
  Path path,
  Rect region, {
  required TextDirection textDirection,
  int pairs = 2,
}) {
  if (region.isEmpty) return;
  // Scale both dimensions by the same amount so even very narrow layouts
  // keep true circles, matching gaps, and one shared centerline.
  final scale = math.min(
    1.0,
    math.min(
      region.width / _actionPairsWidth(pairs),
      region.height / _actionIconDiameter,
    ),
  );
  final rtl = textDirection == TextDirection.rtl;
  final origin = rtl ? region.right : region.left;
  void circle(double along, double diameter) {
    final offset = (along + diameter / 2) * scale;
    path.addOval(
      Rect.fromCircle(
        center: Offset(
          rtl ? origin - offset : origin + offset,
          region.center.dy,
        ),
        radius: diameter * scale / 2,
      ),
    );
  }

  for (var index = 0; index < pairs; index++) {
    final along = index * (_actionPairWidth + _actionPairGap);
    circle(along, _actionIconDiameter);
    circle(along + _actionIconDiameter + _actionInnerGap, _actionCountDiameter);
  }
}
