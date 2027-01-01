import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/account/animewitcher_account_models.dart';
import '../../../core/account/animewitcher_account_service.dart';
import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/account/firestore_rest_client.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/utils/account_profile_avatar.dart';
import '../../../core/utils/account_profile_cover.dart';
import '../../../core/utils/artwork_quality.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/account_notifications_button.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/catalog_page.dart';
import '../../../shared/widgets/mouse_drag_refresh_indicator.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../comments/presentation/animewitcher_my_comments_screen.dart';
import '../../comments/presentation/widgets/animewitcher_account_activity_card.dart';
import '../../comments/presentation/widgets/animewitcher_comment_sort_control.dart';
import '../../comments/presentation/widgets/comment_list_skeleton.dart';
import '../../comments/presentation/widgets/animewitcher_discussion_report_action.dart';
import '../../home/presentation/widgets/home_shelf_rail.dart';
import '../../home/presentation/widgets/home_section_header.dart';
import '../../more/presentation/more_sidebar_shell.dart';
import 'account_screen.dart';

part 'widgets/animewitcher_profile_content.dart';
part 'widgets/animewitcher_profile_favorites.dart';

final _profileProvider = FutureProvider.autoDispose
    .family<AnimeWitcherPublicProfile?, String>((ref, documentId) async {
      // Discard remote presentation data when the active account or its
      // privacy settings change. Never paint the previous AsyncValue on reload.
      ref.watch(
        animeWitcherAccountControllerProvider.select(
          (value) => value.asData?.value.profile,
        ),
      );
      return ref
          .watch(animeWitcherAccountServiceProvider)
          .loadPublicProfile(documentId);
    }, retry: (_, _) => null);

/// The social profile, separate from the authenticated account settings.
/// A null [profileId] opens the active user's account; a social entry passes
/// the author document ID from the verified AnimeWitcher activity record.
class AnimeWitcherProfileScreen extends ConsumerWidget {
  const AnimeWitcherProfileScreen({super.key, this.profileId});

  final String? profileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(
      animeWitcherAccountControllerProvider.select(
        (value) => (loading: value.isLoading, profile: value.asData?.value.profile),
      ),
    );
    final active = account.profile;
    final target = profileId ?? active?.documentId;
    final owner = active != null &&
            target != null &&
            (target == active.documentId ||
                ref.watch(animeWitcherAccountServiceProvider)
                    .ownsProfileDocument(target))
        ? active
        : null;
    final profileQuery =
        target == null || account.loading ? null : _profileProvider(target);
    final result = profileQuery == null ? null : ref.watch(profileQuery);
    final fetched = result?.isLoading == false ? result?.asData?.value : null;
    final profile = fetched ??
        (owner == null ? null : AnimeWitcherPublicProfile.fromCachedOwner(owner));

    Future<void> refresh() async {
      if (profileQuery == null) return;
      try {
        await ref.refresh(profileQuery.future);
      } catch (_) {
        // The AsyncValue already renders the failure without server details.
      }
    }

    return LayoutBuilder(
      builder: (context, frame) {
        final header = AppPageAppBar.fittingTitle(
          context,
          paneWidth: frame.maxWidth,
          title: owner != null
              ? appText(context, english: 'Account', arabic: 'الحساب')
              : appText(context, english: 'Profile', arabic: 'الملف الشخصي'),
          canPop: !MorePaneScope.of(context) && Navigator.of(context).canPop(),
          titleActionClearance: 106,
          actions: [
            if (owner != null) ...[
              const AccountNotificationsButton(containLargeBadge: true),
              PopupMenuButton<_ProfileAction>(
                key: const ValueKey('animewitcher-profile-options'),
                icon: const Icon(Icons.more_vert_rounded),
                position: PopupMenuPosition.under,
                tooltip: appText(
                  context,
                  english: 'Account options',
                  arabic: 'خيارات الحساب',
                ),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    key: const ValueKey('animewitcher-profile-account-settings'),
                    value: _ProfileAction.settings,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.settings_outlined),
                      title: Text(
                        appText(
                          context,
                          english: 'Account settings',
                          arabic: 'إعدادات الحساب',
                        ),
                      ),
                    ),
                  ),
                ],
                onSelected: (_) {
                  final current = ref
                      .read(animeWitcherAccountControllerProvider)
                      .asData
                      ?.value
                      .profile;
                  if (current?.uid != owner.uid ||
                      current?.documentId != owner.documentId) {
                    return;
                  }
                  unawaited(
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => AnimeWitcherAccountSettingsScreen(
                          owner: (uid: owner.uid, documentId: owner.documentId),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ],
        );
        // The profile is used on both full routes and the More sidebar. Use
        // the actual fitted header height and the outer safe area once, then
        // put it in the scroll content rather than above the viewport. The
        // shared header can now blur the artwork and panels sliding behind it.
        final topInset =
            MediaQuery.paddingOf(context).top + header.preferredSize.height;
        return Scaffold(
          extendBodyBehindAppBar: true,
          appBar: header,
          body: SafeArea(
            top: false,
            bottom: false,
            child: switch ((account.loading, result?.isLoading, profile)) {
              (_, _, final visible?) => _ProfileBody(
                key: ValueKey((active?.uid, active?.documentId, visible.documentId, owner != null)),
                profile: visible,
                owner: owner,
                checkingProfile: result?.isLoading == true,
                refresh: refresh,
                topInset: topInset,
              ),
              (true, _, _) || (_, true, _) => Padding(
                padding: EdgeInsets.only(top: topInset),
                child: const Center(child: CircularProgressIndicator()),
              ),
              _ => Padding(
                padding: EdgeInsets.only(top: topInset),
                child: Center(
                  child: _ProfileMessage(
                    icon: Icons.person_off_outlined,
                    title: appText(
                      context,
                      english: 'Profile unavailable',
                      arabic: 'الملف الشخصي غير متاح',
                    ),
                    action: profileQuery == null
                        ? null
                        : TextButton(
                            onPressed: () => unawaited(refresh()),
                            child: Text(_retryLabel(context)),
                          ),
                  ),
                ),
              ),
            },
          ),
        );
      },
    );
  }
}

enum _ProfileAction { settings }

class _ProfileBody extends StatelessWidget {
  const _ProfileBody({
    super.key,
    required this.profile,
    required this.owner,
    required this.checkingProfile,
    required this.refresh,
    required this.topInset,
  });

  final AnimeWitcherPublicProfile profile;
  final AnimeWitcherProfile? owner;
  final bool checkingProfile;
  final RefreshCallback refresh;
  final double topInset;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 916),
        child: MouseDragRefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            key: const ValueKey('profile-scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 24 + inset),
            children: [
              _ProfileHero(
                key: const ValueKey('profile-hero'),
                profile: profile,
                avatarOwnerUid: owner?.uid,
              ),
              const SizedBox(height: 12),
              _ProfileFacts(profile: profile),
              if (checkingProfile)
                const _ProfileFavoritesLoading()
              else
                _ProfileFavorites(
                  profileId: profile.documentId,
                  isVisible: profile.showFavorites,
                ),
              const SizedBox(height: 12),
              _ProfileActivity(profile: profile, owner: owner),
            ],
          ),
        ),
      ),
    );
  }
}

String _profileName(BuildContext context, AnimeWitcherPublicProfile profile) {
  final name = profile.userName?.trim();
  if (name != null &&
      name.isNotEmpty &&
      !RegExp(r'[^\s@]+@[^\s@]+\.[^\s@]+').hasMatch(name)) {
    return name;
  }
  return appText(
    context,
    english: 'AnimeWitcher member',
    arabic: 'عضو AnimeWitcher',
  );
}

String? _profileArtwork(String? value) {
  final raw = value?.trim();
  if (raw == null || raw.isEmpty) return null;
  final uri = Uri.tryParse(raw);
  return uri != null && uri.isScheme('https') &&
      uri.host.isNotEmpty && uri.userInfo.isEmpty ? raw : null;
}

class _ProfileHero extends StatelessWidget {
  const _ProfileHero({super.key, required this.profile, this.avatarOwnerUid});

  final AnimeWitcherPublicProfile profile;
  final String? avatarOwnerUid;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = _profileName(context, profile);
    final cover = _profileArtwork(profile.coverUrl);
    final avatar = _profileArtwork(profile.photoUrl);
    final largeText = MediaQuery.textScalerOf(context).scale(16) > 24;
    final radius = largeText ? 32.0 : 46.0;
    final avatarSize = 2 * radius + 8;
    final overlap = avatarSize * 0.55;

    return _ProfileSurface(
      child: LayoutBuilder(
        builder: (context, frame) {
          final coverHeight = (frame.maxWidth * 0.4).clamp(136.0, 222.0).toDouble();
          return Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: coverHeight,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _CoverBackdrop(colors: colors),
                        if (cover != null)
                          ArtworkDecode(
                            paintedWidth: frame.maxWidth,
                            builder: (context, decodeWidth) => Image(
                              image: ResizeImage.resizeIfNeeded(
                                decodeWidth,
                                null,
                                accountProfileCover(
                                  avatarOwnerUid ?? profile.documentId,
                                  cover,
                                ),
                              ),
                              excludeFromSemantics: true,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const SizedBox.shrink(),
                            ),
                          ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Colors.black38],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(minHeight: avatarSize - overlap + 12),
                    child: Padding(
                      padding: EdgeInsetsDirectional.fromSTEB(
                        avatarSize + 26,
                        12,
                        16,
                        14,
                      ),
                      child: Semantics(
                        header: true,
                        child: Text(
                          name,
                          key: const ValueKey('profile-display-name'),
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              PositionedDirectional(
                top: coverHeight - overlap,
                start: 14,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: CircleAvatar(
                      radius: radius,
                      backgroundColor: colors.primaryContainer,
                      foregroundImage: avatar == null
                          ? null
                          : AccountProfileAvatar(NetworkImage(avatar)),
                      onForegroundImageError: avatar == null ? null : (_, _) {},
                      child: Icon(
                        Icons.person_rounded,
                        size: radius * 0.97,
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CoverBackdrop extends StatelessWidget {
  const _CoverBackdrop({required this.colors});

  final ColorScheme colors;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: AlignmentDirectional.bottomEnd,
        end: AlignmentDirectional.topStart,
        colors: [
          colors.surfaceContainerHigh,
          Color.alphaBlend(
            colors.primary.withValues(alpha: 0.26),
            colors.surfaceContainerHighest,
          ),
          colors.secondaryContainer,
        ],
      ),
    ),
    child: CustomPaint(
      painter: _CoverLines(colors.onSurface.withValues(alpha: 0.10)),
      child: const SizedBox.expand(),
    ),
  );
}

class _CoverLines extends CustomPainter {
  const _CoverLines(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final center = Offset(size.width * 0.18, size.height * 0.26);
    for (var i = 0; i < 7; i++) {
      canvas.drawCircle(center, size.height * (0.34 + 0.16 * i), ink);
    }
  }

  @override
  bool shouldRepaint(_CoverLines oldDelegate) => color != oldDelegate.color;
}

class _ProfileFacts extends StatelessWidget {
  const _ProfileFacts({required this.profile});

  final AnimeWitcherPublicProfile profile;

  @override
  Widget build(BuildContext context) {
    final bio = profile.bio?.trim() ?? '';
    final country = profile.country?.trim() ?? '';
    final year = profile.birthYear?.trim() ?? '';
    final joined = profile.joinedAt;
    final time = profile.watchTime;
    final episodes = profile.watchedEpisodes;
    final movies = profile.watchedMovies;
    final aboutPresent =
        bio.isNotEmpty || country.isNotEmpty || year.isNotEmpty || joined != null;
    final watchPresent = time != null || episodes != null || movies != null;
    if (!aboutPresent && !watchPresent) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final about = aboutPresent ? _ProfilePanel(
      title: appText(context, english: 'About', arabic: 'نبذة تعريفية'),
      icon: Icons.person_outline_rounded,
      children: [
        if (bio.isNotEmpty)
          SelectableText(
            bio,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.5,
            ),
          ),
        if (country.isNotEmpty || year.isNotEmpty) ...[
          if (bio.isNotEmpty) const SizedBox(height: 12),
          _ProfileFactGrid([
            if (country.isNotEmpty)
              (
                label: appText(context, english: 'Country', arabic: 'البلد'),
                value: country,
              ),
            if (year.isNotEmpty)
              (
                label: appText(context, english: 'Birth year', arabic: 'سنة الميلاد'),
                value: year,
              ),
          ]),
        ],
        if (joined != null) ...[
          if (bio.isNotEmpty || country.isNotEmpty || year.isNotEmpty)
            const Divider(height: 20),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 16,
            runSpacing: 4,
            children: [
              Text(
                appText(context, english: 'Joined', arabic: 'تاريخ الانضمام'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              Text(
                MaterialLocalizations.of(context).formatCompactDate(joined.toLocal()),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ],
      ],
    ) : null;
    final watch = watchPresent ? _ProfilePanel(
      title: appText(context, english: 'Watch time', arabic: 'وقت المشاهدة'),
      icon: Icons.schedule_rounded,
      children: [
        if (time != null)
          _ProfileFactGrid([
            (
              label: appText(context, english: 'Months', arabic: 'شهر'),
              value: _twoDigits(time.inDays ~/ 30),
            ),
            (
              label: appText(context, english: 'Days', arabic: 'يوم'),
              value: _twoDigits(time.inDays % 30),
            ),
            (
              label: appText(context, english: 'Hours', arabic: 'ساعة'),
              value: _twoDigits(time.inHours % 24),
            ),
          ]),
        if (episodes != null || movies != null) ...[
          if (time != null) const Divider(height: 20),
          _ProfileFactGrid([
            if (episodes != null)
              (
                label: appText(
                  context,
                  english: 'Episodes watched',
                  arabic: 'الحلقات المُشاهدة',
                ),
                value: '$episodes',
              ),
            if (movies != null)
              (
                label: appText(
                  context,
                  english: 'Movies watched',
                  arabic: 'الأفلام المُشاهدة',
                ),
                value: '$movies',
              ),
          ]),
        ],
      ],
    ) : null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: LayoutBuilder(
        builder: (context, frame) {
          if (about != null && watch != null && frame.maxWidth >= 640) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: about),
                const SizedBox(width: 12),
                Expanded(child: watch),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (about != null) about,
              if (about != null && watch != null) const SizedBox(height: 12),
              if (watch != null) watch,
            ],
          );
        },
      ),
    );
  }

  String _twoDigits(int number) => number.toString().padLeft(2, '0');
}

class _ProfileFactGrid extends StatelessWidget {
  const _ProfileFactGrid(this.facts);

  final List<({String label, String value})> facts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 21;
    return LayoutBuilder(
      builder: (context, frame) {
        final columns = largeText ? 1 : facts.length;
        final width = (frame.maxWidth - (columns - 1) * 12) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 10,
          children: [
            for (final (:label, :value) in facts)
              SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
