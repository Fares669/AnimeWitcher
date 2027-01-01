import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_providers.dart';
import '../../core/utils/localized_text.dart';
import '../../features/settings/presentation/account_screen.dart';
import '../../features/settings/presentation/animewitcher_profile_screen.dart';

/// Opens the AnimeWitcher account page over whatever is showing.
Future<void> openAccountScreen(
  BuildContext context, {
  bool showSettings = false,
}) async {
  await Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => AnimeWitcherAccountEntry(showSettings: showSettings),
    ),
  );
}

/// The same profile and sign-in entry works as a pushed page or a More pane.
class AnimeWitcherAccountEntry extends ConsumerWidget {
  const AnimeWitcherAccountEntry({super.key, this.showSettings = false});

  final bool showSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signedIn = ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => state.asData?.value.profile != null,
      ),
    );
    if (!signedIn) return const AnimeWitcherAccountScreen();
    return showSettings
        ? const AnimeWitcherAccountSettingsScreen()
        : const AnimeWitcherProfileScreen();
  }
}

/// The account as a round picture, the way Harbor keeps it in the corner of
/// its navigation: the profile photo when there is one, the first letter of
/// the name when there is not, and a plain person when nobody is signed in.
class AccountAvatarButton extends ConsumerWidget {
  const AccountAvatarButton({super.key, required this.onTap, this.size = 36});

  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;

    // Branch chrome only needs the values painted in this button. Profile
    // privacy, biography and sync timestamps belong to the account page.
    final (:photo, :name, :signedIn) = ref.watch(
      animeWitcherAccountControllerProvider.select((state) {
        final profile = state.asData?.value.profile;
        final userName = profile?.userName?.trim() ?? '';
        return (
          photo: profile?.photoUrl?.trim() ?? '',
          name: userName.isNotEmpty ? userName : (profile?.email?.trim() ?? ''),
          signedIn: profile != null,
        );
      }),
    );
    final initial = name.isEmpty ? '' : name.characters.first.toUpperCase();

    Widget fallback() => signedIn && initial.isNotEmpty
        ? Text(
            initial,
            style: TextStyle(
              color: colors.onPrimary,
              fontSize: size * 0.42,
              fontWeight: FontWeight.w700,
            ),
          )
        : Icon(
            Icons.person_outline_rounded,
            size: size * 0.58,
            color: colors.onSurfaceVariant,
          );

    final account = appText(context, english: 'Account', arabic: 'الحساب');
    return Tooltip(
      message: signedIn
          ? (name.isEmpty ? account : name)
          : appText(context, english: 'Sign in', arabic: 'تسجيل الدخول'),
      child: Semantics(
        button: true,
        label: account,
        child: Material(
          key: const ValueKey<String>('account-avatar-button'),
          color: signedIn && photo.isEmpty
              ? colors.primary
              : colors.surfaceContainerHighest,
          shape: CircleBorder(
            side: BorderSide(
              color: signedIn
                  ? colors.primary
                  : colors.onSurfaceVariant.withValues(alpha: 0.3),
              width: 1.5,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox.square(
              dimension: size,
              child: photo.isEmpty
                  ? Center(child: fallback())
                  : Image.network(
                      photo,
                      fit: BoxFit.cover,
                      // Decoded at the size it is drawn, not the photo's.
                      cacheWidth:
                          (size * MediaQuery.devicePixelRatioOf(context))
                              .ceil(),
                      errorBuilder: (_, _, _) => Center(child: fallback()),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
