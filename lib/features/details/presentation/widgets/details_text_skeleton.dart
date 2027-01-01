import 'package:flutter/material.dart';

import '../../../../shared/widgets/shimmer_placeholder.dart';

/// Text-sized lines that stay themed even when the sweep is not painting.
///
/// Individual shapes are painted directly by the shared shimmer ticker;
/// there is no white mask under the gradient or offscreen compositing pass.
class DetailsTextSkeleton extends StatelessWidget {
  const DetailsTextSkeleton({
    super.key,
    required this.widthFactors,
    required this.fontSize,
    this.maxWidth,
    this.lineHeight = 1.25,
  });

  final List<double> widthFactors;
  final double fontSize;
  final double? maxWidth;
  final double lineHeight;

  @override
  Widget build(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context).scale(fontSize);
    final thickness = scaled * 0.52;
    final width = maxWidth == null
        ? double.infinity
        : maxWidth! * (scaled / fontSize);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final factor in widthFactors)
              FractionallySizedBox(
                widthFactor: factor,
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  height: scaled * lineHeight,
                  child: Center(
                    child: ShimmerPlaceholder.rectangular(
                      width: double.infinity,
                      height: thickness,
                      borderRadius: thickness / 2,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
