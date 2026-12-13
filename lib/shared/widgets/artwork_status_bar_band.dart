import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The page-colored area above artwork on portrait phones.
class ArtworkStatusBarBand extends StatelessWidget {
  const ArtworkStatusBarBand({super.key});

  static double heightOf(BuildContext context) {
    final view = View.of(context);
    return math.max(
      MediaQuery.viewPaddingOf(context).top,
      view.viewPadding.top / view.devicePixelRatio,
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: heightOf(context),
      child: ColoredBox(color: Theme.of(context).scaffoldBackgroundColor),
    );
  }
}
