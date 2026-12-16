import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';

/// Loading counterpart of the public and account comment/review cards.
class CommentListSkeleton extends StatefulWidget {
  const CommentListSkeleton({
    super.key,
    required this.topInset,
    this.mine = false,
    this.showDownvote = false,
  }) : footer = false;

  const CommentListSkeleton.footer({
    super.key,
    this.mine = false,
    this.showDownvote = false,
  }) : topInset = 0,
       footer = true;

  // Use the same inset as loaded cards. Scaffold already adds the app bar
  // to the nested MediaQuery when its body extends behind the header.
  final double topInset;

  final bool mine;
  final bool footer;
  final bool showDownvote;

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

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(height: widget.mine ? 10 : 8);
    return Semantics(
      container: true,
      excludeSemantics: true,
      liveRegion: true,
      label: AppLocalizations.of(context)?.loading ?? 'جارٍ التحميل...',
      child: widget.footer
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
    final slot = math.min(60.0, rect.width / (showDownvote ? 3 : 2));
    for (int i = 0; i < (showDownvote ? 3 : 2); i++) {
      bar(
        height - (mine ? 20 : 30),
        slot * .6,
        12,
        inset: rect.width - slot * (i + .8),
      );
    }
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
