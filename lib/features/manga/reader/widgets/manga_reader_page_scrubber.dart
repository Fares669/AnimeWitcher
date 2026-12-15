import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The Reader's page slider, at the bottom or pointing down in the side dock.
/// The caller still owns chapter identity, preview and committing a jump.
class MangaReaderPageScrubber extends StatefulWidget {
  const MangaReaderPageScrubber({
    super.key,
    required this.index,
    required this.lastIndex,
    required this.vertical,
    required this.label,
    required this.semanticFormatterCallback,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final int index;
  final int lastIndex;
  final bool vertical;
  final String label;
  final SemanticFormatterCallback semanticFormatterCallback;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<MangaReaderPageScrubber> createState() =>
      _MangaReaderPageScrubberState();
}

class _MangaReaderPageScrubberState extends State<MangaReaderPageScrubber> {
  FocusNode? _verticalFocus;

  @override
  void dispose() {
    _verticalFocus?.dispose();
    super.dispose();
  }

  KeyEventResult _handlePageArrow(FocusNode _, KeyEvent event) {
    final onChanged = widget.onChanged;
    if (!widget.vertical ||
        onChanged == null ||
        MediaQuery.navigationModeOf(context) != NavigationMode.traditional ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isAltPressed ||
        keys.isControlPressed ||
        keys.isMetaPressed ||
        keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    // The rotated Material track increases toward the bottom. Match that
    // physical order without changing native touch or accessibility actions.
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    final current = widget.index.clamp(0, widget.lastIndex);
    final next = (current + delta).clamp(0, widget.lastIndex);
    if (next != current) {
      widget.onChangeStart?.call(current.toDouble());
      onChanged(next.toDouble());
      widget.onChangeEnd?.call(next.toDouble());
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final slider = Slider(
      min: 0,
      max: widget.lastIndex.toDouble(),
      divisions: widget.lastIndex <= 0 ? null : widget.lastIndex,
      value: widget.index.clamp(0, widget.lastIndex).toDouble(),
      label: widget.label,
      semanticFormatterCallback: widget.semanticFormatterCallback,
      onChangeStart: widget.onChangeStart,
      onChanged: widget.onChanged,
      onChangeEnd: widget.onChangeEnd,
      focusNode: widget.vertical
          ? _verticalFocus ??= FocusNode(
              debugLabel: 'Manga reader vertical page slider',
              onKeyEvent: _handlePageArrow,
            )
          : null,
    );
    return widget.vertical
        ? RotatedBox(
            quarterTurns: 1,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: slider,
            ),
          )
        : slider;
  }
}

/// The horizontal dock's printed numbers, independent of slider actions.
class MangaReaderHorizontalScrubberLayout extends StatelessWidget {
  const MangaReaderHorizontalScrubberLayout({
    super.key,
    required this.currentLabel,
    required this.totalLabel,
    required this.currentWidth,
    required this.totalWidth,
    required this.labelStyle,
    required this.slider,
  });

  final String currentLabel;
  final String totalLabel;
  final double currentWidth;
  final double totalWidth;
  final TextStyle labelStyle;
  final Widget slider;

  Widget _label(String text) => Text(
    text,
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: labelStyle,
  );

  Widget _fullWidthLabel(String text, AlignmentGeometry alignment) => Align(
    alignment: alignment,
    child: FittedBox(fit: BoxFit.scaleDown, child: _label(text)),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (currentWidth + totalWidth + 64 > box.maxWidth) {
        // Base the layout on the widest planned labels, not the current
        // page, so scrubbing never alternates between one and two rows.
        final labelsFitSideBySide = currentWidth + totalWidth <= box.maxWidth;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (labelsFitSideBySide)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  SizedBox(width: currentWidth, child: _label(currentLabel)),
                  SizedBox(width: totalWidth, child: _label(totalLabel)),
                ],
              )
            else ...[
              _fullWidthLabel(currentLabel, AlignmentDirectional.centerStart),
              _fullWidthLabel(totalLabel, AlignmentDirectional.centerEnd),
            ],
            slider,
          ],
        );
      }
      return Row(
        children: [
          SizedBox(width: currentWidth, child: _label(currentLabel)),
          Expanded(child: slider),
          SizedBox(width: totalWidth, child: _label(totalLabel)),
        ],
      );
    },
  );
}
