import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';
import 'details_hero_actions.dart';

/// The library controls are shared between anime and manga. Only the labels,
/// choices, and mutations belong to the individual pages.
class DetailsLibraryToolbar extends StatelessWidget {
  const DetailsLibraryToolbar({
    super.key,
    required this.listLabel,
    required this.listIcon,
    required this.selectedList,
    required this.menuItems,
    required this.onPickList,
    required this.favorite,
    required this.onToggleFavorite,
  });

  final String listLabel;
  final IconData listIcon;
  final String? selectedList;
  final List<AppleNativeMenuItem> Function() menuItems;
  final ValueChanged<String>? onPickList;
  final bool favorite;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fallback = theme.brightness == Brightness.dark
        ? Colors.black45
        : Colors.white54;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: PopupMenuButton<String>(
            tooltip: appText(
              context,
              english: 'Choose list',
              arabic: 'اختر قائمة',
            ),
            borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
            padding: EdgeInsets.zero,
            position: PopupMenuPosition.under,
            offset: const Offset(0, 4),
            color: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            shadowColor: Colors.transparent,
            elevation: 0,
            shape: const RoundedRectangleBorder(),
            enabled: onPickList != null,
            onSelected: onPickList,
            itemBuilder: (menuContext) => [
              PopupMenuItem<String>(
                enabled: false,
                padding: EdgeInsets.zero,
                child: BlurredMenuPanel(
                  items: menuItems(),
                  selectedValue: selectedList ?? '',
                  tint: colors.onSurface,
                  fallbackIcon: Icons.bookmark_border_rounded,
                  onPick: (value) => Navigator.of(menuContext).pop(value),
                ),
              ),
            ],
            child: DetailsHeroPill(
              fallbackColor: fallback,
              label: listLabel,
              icon: listIcon,
              selected: selectedList != null,
              trailing: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 20,
                color: selectedList == null ? colors.onSurface : colors.primary,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        DetailsHeroIconButton(
          icon: favorite
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          tooltip: favorite
              ? appText(
                  context,
                  english: 'Remove favorite',
                  arabic: 'إزالة من المفضلة',
                )
              : appText(
                  context,
                  english: 'Add to favorites',
                  arabic: 'إضافة إلى المفضلة',
                ),
          foregroundColor: favorite
              ? const Color(0xFFFF3B30)
              : colors.onSurface,
          fallbackColor: fallback,
          onPressed: onToggleFavorite,
        ),
      ],
    );
  }
}
