import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The app's compact search field used by Library and Search.
///
/// Keep the visual contract here so both screens stay pixel-identical.
class AppSearchField extends StatelessWidget {
  const AppSearchField({
    super.key,
    required this.controller,
    required this.hintText,
    this.fieldKey,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.suffixIcon,
    this.textDirection,
    this.fieldExtent = height,
  });

  static const double height = 42;

  /// Room for Search's single-line editor without scaling text down. The
  /// bundled Readex face needs 1.5 em including its Arabic line metrics.
  /// Callers that cannot grow their surrounding toolbar keep [height].
  static double accessibleExtentOf(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.useMaterial3
        ? theme.textTheme.bodyLarge
        : theme.textTheme.titleMedium;
    final size = MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 16);
    final line = size * math.max(1.5, style?.height ?? 1.5);
    return math.max(height, (line + 8).ceilToDouble());
  }

  final Key? fieldKey;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffixIcon;
  final TextDirection? textDirection;
  final double fieldExtent;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final field = TextField(
      key: fieldKey,
      controller: controller,
      focusNode: focusNode,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      textDirection: textDirection,
      textAlign: TextAlign.start,
      textAlignVertical: TextAlignVertical.center,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hintText,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: colors.surfaceContainerHighest.withValues(alpha: 0.6),
        contentPadding: EdgeInsets.zero,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(99),
          borderSide: BorderSide.none,
        ),
      ),
    );

    return SizedBox(
      height: fieldExtent,
      child: textDirection == null
          ? field
          : Directionality(textDirection: textDirection!, child: field),
    );
  }
}
