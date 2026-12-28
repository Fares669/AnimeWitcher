import 'package:flutter/material.dart';

import '../../core/account/animewitcher_profile_document_id.dart';
import '../../core/utils/localized_text.dart';
import '../../features/settings/presentation/animewitcher_profile_screen.dart';

/// Gives a native social avatar its own target without taking over the
/// surrounding comment, review, or notification card.
class AnimeWitcherProfileLink extends StatelessWidget {
  const AnimeWitcherProfileLink({
    super.key,
    required this.profileId,
    required this.child,
    this.enabled = true,
    this.onOpen,
  });

  /// The author's native Firestore document ID, never an inferred name,
  /// account email, or the ID of the notification recipient.
  final String? profileId;
  final Widget child;
  final bool enabled;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final id = profileId;
    if (id == null || !isAnimeWitcherProfileDocumentId(id)) return child;
    final label = appText(
      context,
      english: 'View profile',
      arabic: 'عرض الملف الشخصي',
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
        if (enabled)
          Positioned.fill(
            child: Tooltip(
              message: label,
              // The card can still recognize its own long-press action.
              triggerMode: TooltipTriggerMode.manual,
              excludeFromSemantics: true,
              child: Semantics(
                button: true,
                label: label,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: const ValueKey('animewitcher-profile-link'),
                    customBorder: const CircleBorder(),
                    onTap: onOpen ?? () {
                      Navigator.of(context, rootNavigator: true).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              AnimeWitcherProfileScreen(profileId: id),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
