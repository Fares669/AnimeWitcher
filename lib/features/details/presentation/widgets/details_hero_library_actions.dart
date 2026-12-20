import 'package:flutter/material.dart';

import '../../../../core/storage/library_category.dart';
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

/// Display only: each Details page still supplies its permitted lists and
/// handles its own selection, pending changes and account state.
enum DetailsLibraryMenuPresentation {
  anime,
  manga;

  String labelFor(BuildContext context, LibraryCategory category) {
    final (english, arabic) = switch (category) {
      LibraryCategory.favorite =>
        this == manga ? ('Favorites', 'المفضلة') : ('Favorite', 'مفضلة'),
      LibraryCategory.watching =>
        this == manga
            ? ('Reading', 'أقرأها حاليًا')
            : ('Watching', 'أشاهده حاليًا'),
      LibraryCategory.continueLater => (
        this == manga ? 'Read later' : 'Continue later',
        'أكملها لاحقًا',
      ),
      LibraryCategory.planToWatch =>
        this == manga
            ? ('Plan to read', 'أرغب بقراءتها')
            : ('Want to watch', 'أرغب بمشاهدته'),
      LibraryCategory.completed =>
        this == manga
            ? ('Completed', 'تمت قراءتها')
            : ('Watched', 'تمت مشاهدته'),
      LibraryCategory.notInterested => (
        'Not interested',
        this == manga ? 'لا أرغب بقراءتها' : 'لا أرغب بمشاهدته',
      ),
    };
    return appText(context, english: english, arabic: arabic);
  }

  (IconData, String) _glyphFor(LibraryCategory category) => switch (category) {
    LibraryCategory.favorite => (Icons.favorite_rounded, 'heart.fill'),
    LibraryCategory.watching =>
      this == manga
          ? (Icons.menu_book_rounded, 'book.fill')
          : (Icons.play_circle_fill_rounded, 'play.circle.fill'),
    LibraryCategory.continueLater => (
      Icons.pause_circle_filled_rounded,
      'pause.circle.fill',
    ),
    LibraryCategory.planToWatch => (Icons.schedule_rounded, 'clock'),
    LibraryCategory.completed => (
      Icons.check_circle_rounded,
      'checkmark.circle.fill',
    ),
    LibraryCategory.notInterested => (Icons.block_rounded, 'xmark.circle.fill'),
  };

  IconData iconFor(LibraryCategory category) => _glyphFor(category).$1;

  AppleNativeMenuItem _item(BuildContext context, LibraryCategory category) {
    final (icon, symbol) = _glyphFor(category);
    return AppleNativeMenuItem(
      value: category.storageKey,
      label: labelFor(context, category),
      systemImage: symbol,
      icon: icon,
    );
  }

  List<AppleNativeMenuItem> items(
    BuildContext context,
    Iterable<LibraryCategory> categories, {
    required LibraryCategory? current,
    required String removeValue,
  }) => [
    for (final category in categories) _item(context, category),
    if (current != null)
      buildDetailsRemoveFromListMenuItem(context, value: removeValue),
  ];
}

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
