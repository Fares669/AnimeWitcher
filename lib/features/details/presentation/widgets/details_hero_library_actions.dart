import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';
import 'details_hero_actions.dart';

/// Builds the destructive item shown when a title is assigned to a list.
AppleNativeMenuItem buildDetailsRemoveFromListMenuItem(
  BuildContext context, {
  required String value,
}) => AppleNativeMenuItem(
  value: value,
  label: appText(
    context,
    english: 'Remove from list',
    arabic: 'إزالة من القائمة',
  ),
  systemImage: 'trash',
  icon: Icons.delete_outline_rounded,
  destructive: true,
);

/// The list pill used in the scrolling anime and manga detail heroes.
class DetailsHeroLibraryMenu extends StatelessWidget {
  const DetailsHeroLibraryMenu({
    super.key,
    required this.label,
    required this.icon,
    required this.selectedList,
    required this.menuItems,
    required this.onPick,
    this.foregroundColor,
    this.fallbackColor,
    this.readableLabel = false,
  });

  final String label;
  final IconData icon;
  final String? selectedList;
  final List<AppleNativeMenuItem> Function() menuItems;
  final ValueChanged<String>? onPick;
  final Color? foregroundColor;
  final Color? fallbackColor;
  final bool readableLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      tooltip: appText(context, english: 'Choose list', arabic: 'اختر قائمة'),
      borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
      padding: EdgeInsets.zero,
      offset: const Offset(0, 8),
      color: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      enabled: onPick != null,
      onSelected: onPick,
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
        fallbackColor: fallbackColor,
        readableLabel: readableLabel,
        label: label,
        icon: icon,
        selected: selectedList != null,
        trailing: Icon(
          Icons.keyboard_arrow_down_rounded,
          size: kDetailsHeroPillTrailingSize,
          color: readableLabel
              ? null
              : selectedList == null
              ? foregroundColor ?? colors.onSurface
              : colors.primary,
        ),
      ),
    );
  }
}

class DetailsHeroFavoriteButton extends StatelessWidget {
  const DetailsHeroFavoriteButton({
    super.key,
    required this.favorite,
    required this.onPressed,
    this.foregroundColor,
    this.fallbackColor,
  });

  final bool favorite;
  final VoidCallback? onPressed;
  final Color? foregroundColor;
  final Color? fallbackColor;

  @override
  Widget build(BuildContext context) => DetailsHeroIconButton(
    icon: favorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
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
    foregroundColor: favorite ? const Color(0xFFFF3B30) : foregroundColor,
    fallbackColor: fallbackColor,
    onPressed: onPressed,
  );
}
