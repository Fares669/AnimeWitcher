import 'package:flutter/material.dart';

import 'apple_liquid_glass.dart';

/// Shared sort trigger used by Search and comment/review lists.
///
/// The current sort glyph is the button: no disclosure arrow is drawn. Opening
/// the menu hides that glyph with the same fade/scale/slide motion everywhere,
/// then restores it when the popup closes.
class AnimatedSortMenuButton extends StatefulWidget {
  const AnimatedSortMenuButton({
    super.key,
    required this.tooltip,
    required this.selectedValue,
    required this.items,
    required this.onSelected,
    required this.icon,
    required this.systemImage,
    this.tintColor,
    this.size = 46,
    this.fallbackIcon = Icons.swap_vert_rounded,
  });

  final String tooltip;
  final String selectedValue;
  final List<AppleNativeMenuItem> items;
  final ValueChanged<String> onSelected;
  final IconData icon;
  final String? systemImage;
  final Color? tintColor;
  final double size;
  final IconData fallbackIcon;

  @override
  State<AnimatedSortMenuButton> createState() => _AnimatedSortMenuButtonState();
}

class _AnimatedSortMenuButtonState extends State<AnimatedSortMenuButton> {
  static const _hideDuration = Duration(milliseconds: 160);
  static const _showDuration = Duration(milliseconds: 200);

  bool _menuOpen = false;

  void _setMenuOpen(bool open) {
    if (!mounted || _menuOpen == open) return;
    setState(() => _menuOpen = open);
  }

  String? _textGlyph(String? systemImage) => switch (systemImage) {
    'animewitcher.abc' => 'ABC',
    'animewitcher.zyx' => 'ZYX',
    _ => null,
  };

  Widget _glyph(
    Color tint, {
    required IconData icon,
    required String? systemImage,
    double iconSize = 22,
    double textSize = 15,
  }) {
    final textGlyph = _textGlyph(systemImage);
    if (textGlyph != null) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          height: iconSize,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              textGlyph,
              maxLines: 1,
              style: TextStyle(
                color: tint,
                fontSize: textSize,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
                height: 1,
              ),
            ),
          ),
        ),
      );
    }
    return Icon(icon, size: iconSize, color: tint);
  }

  @override
  Widget build(BuildContext context) {
    final tint = widget.tintColor ?? Theme.of(context).colorScheme.primary;
    final visible = !_menuOpen;
    final animatedGlyph = AnimatedOpacity(
      key: const ValueKey<String>('animated-sort-glyph'),
      opacity: visible ? 1 : 0,
      duration: visible ? _showDuration : _hideDuration,
      curve: visible ? Curves.easeOutCubic : Curves.easeInCubic,
      child: AnimatedScale(
        scale: visible ? 1 : 0.88,
        duration: visible ? _showDuration : _hideDuration,
        curve: visible ? Curves.easeOutBack : Curves.easeInCubic,
        child: AnimatedSlide(
          offset: visible ? Offset.zero : const Offset(0, -0.18),
          duration: visible ? _showDuration : _hideDuration,
          curve: visible ? Curves.easeOutCubic : Curves.easeInCubic,
          child: _glyph(
            tint,
            icon: widget.icon,
            systemImage: widget.systemImage,
          ),
        ),
      ),
    );

    return PopupMenuButton<String>(
      enabled: widget.items.isNotEmpty,
      tooltip: widget.tooltip,
      borderRadius: BorderRadius.circular(widget.size / 2),
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 8),
      constraints: const BoxConstraints(minWidth: 224, maxWidth: 320),
      color: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      onOpened: () => _setMenuOpen(true),
      onCanceled: () => _setMenuOpen(false),
      onSelected: (value) {
        _setMenuOpen(false);
        if (ModalRoute.of(context)?.isCurrent != false &&
            widget.items.any((item) => item.value == value)) {
          widget.onSelected(value);
        }
      },
      itemBuilder: (_) {
        if (_menuOpen || widget.items.isEmpty) return const [];
        final items = List<AppleNativeMenuItem>.of(
          widget.items,
          growable: false,
        );
        final selected = widget.selectedValue;
        final fallback = widget.fallbackIcon;
        var picked = false;
        return [
          _SortMenuEntry(
            child: Builder(
              builder: (popupContext) {
                final route = ModalRoute.of(popupContext);
                return BlurredMenuPanel(
                  items: items,
                  selectedValue: selected,
                  tint: tint,
                  readableSortRows: true,
                  fallbackIcon: fallback,
                  leadingBuilder: (item, color) => _glyph(
                    color,
                    icon: item.icon ?? fallback,
                    systemImage: item.systemImage,
                    iconSize: 18,
                    textSize: 11.5,
                  ),
                  onPick: (value) {
                    // This context belongs to the popup, not the page that
                    // opened it. A retired row must never pop another route.
                    if (picked ||
                        !popupContext.mounted ||
                        route?.isCurrent != true) {
                      return;
                    }
                    picked = true;
                    final valid =
                        mounted &&
                        items.any(
                          (shown) =>
                              shown.value == value &&
                              widget.items.any(
                                (current) =>
                                    current.value == value &&
                                    current.label == shown.label &&
                                    current.destructive == shown.destructive,
                              ),
                        );
                    Navigator.of(popupContext).pop(valid ? value : null);
                  },
                );
              },
            ),
          ),
        ];
      },
      child: SizedBox.square(
        dimension: widget.size,
        child: Center(child: animatedGlyph),
      ),
    );
  }
}

// A single painted surface, not a disabled menu item that merges all the
// choices into a single unavailable accessibility node.
class _SortMenuEntry extends PopupMenuEntry<String> {
  const _SortMenuEntry({required this.child});

  final Widget child;

  @override
  double get height => 48; // Not used: there is no PopupMenu initialValue.

  @override
  bool represents(String? value) => false;

  @override
  State<_SortMenuEntry> createState() => _SortMenuEntryState();
}

class _SortMenuEntryState extends State<_SortMenuEntry> {
  @override
  Widget build(BuildContext context) => widget.child;
}
