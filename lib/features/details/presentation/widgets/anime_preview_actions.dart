import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_account_service.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/storage/library_category.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/account_avatar_button.dart';
import '../../../library/presentation/library_auth.dart';
import '../../../library/presentation/library_provider.dart';
import '../details_library_membership.dart';
import 'details_hero_actions.dart';
import 'details_hero_library_actions.dart';

/// The native anime quick-preview actions, using the same remote membership
/// read, independent favorite/category fields, and library notifier as Details.
class AnimePreviewActions extends ConsumerStatefulWidget {
  const AnimePreviewActions({super.key, required this.item});

  final MultimediaItem item;

  @override
  ConsumerState<AnimePreviewActions> createState() => _AnimePreviewActionsState();
}

typedef _Owner = ({
  AnimeWitcherAccountService service,
  String? uid,
  Object? session,
});

class _AnimePreviewActionsState extends ConsumerState<AnimePreviewActions>
    with DetailsLibraryMembership<AnimePreviewActions> {
  bool _busy = false;
  bool _editing = false;
  _Owner? _expandedOwner;
  static const _menu = DetailsLibraryMenuPresentation.anime;

  @override
  MultimediaItem get libraryItem => widget.item;

  @override
  void initState() {
    super.initState();
    if (AnimeWitcherSyncIds.nativePreviewAnimeId(widget.item) != null) {
      scheduleLibraryRead();
    }
  }

  @override
  void didUpdateWidget(covariant AnimePreviewActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider) {
      _expandedOwner = null;
      if (AnimeWitcherSyncIds.nativePreviewAnimeId(widget.item) != null) {
        scheduleLibraryRead();
      }
    }
  }

  _Owner? _owner(AnimeWitcherAccountService service) {
    if (!service.isSignedIn) return null;
    return (
      service: service,
      uid: service.accountUid,
      session: service.animeLibrarySessionIdentity,
    );
  }

  bool Function() _currentOwner(_Owner expected) {
    final container = ProviderScope.containerOf(context, listen: false);
    return () {
      try {
        final service = container.read(animeWitcherAccountServiceProvider);
        return identical(service, expected.service) &&
            _owner(service) == expected;
      } catch (_) {
        return false;
      }
    };
  }

  void _showOwnerChanged() {
    if (!mounted) return;
    ref.read(notificationServiceProvider).showInfo(
      appText(
        context,
        english: 'Your account or list changed. Choose again.',
        arabic: 'تغيّر الحساب أو القائمة. اختر من جديد.',
      ),
    );
  }

  Future<_Owner?> _readyOwner() async {
    final account = ref.read(animeWitcherAccountServiceProvider);
    if (!account.isSignedIn) {
      ref.read(notificationServiceProvider).showInfo(
        librarySignInRequiredMessage(english: appUsesEnglish(context)),
        icon: Icons.lock_outline_rounded,
      );
      await openAccountScreen(context);
      // Do not replay a mutation under a newly signed-in account. Let the
      // action show its own freshly confirmed membership first.
      if (mounted) retryLibraryRead();
      return null;
    }
    if (libraryReadState == DetailsLibraryReadState.unavailable) {
      retryLibraryRead();
      return null;
    }
    if (libraryReadState != DetailsLibraryReadState.confirmed) return null;
    return _owner(account);
  }

  Future<void> _editMembership(
    _Owner owner,
    LibraryMembership previous,
    LibraryMembership next, {
    required bool favorite,
  }) async {
    if (previous == next || !mounted) return;
    final item = widget.item;
    final current = _currentOwner(owner);
    if (!current()) {
      _showOwnerChanged();
      return;
    }
    final library = ref.read(libraryProvider.notifier);
    setState(() => _editing = true);
    // Details' edit helper preserves the other field, displays optimistic
    // local state, and rolls it back if the foreground operation fails.
    await editLibrary(
      next,
      () => library.editNativeAnimePreviewMembership(
        item,
        previous: previous,
        next: next,
        isCurrent: current,
      ),
      favorite: favorite,
    );
  }

  void _showFailure(Object error) {
    if (!mounted) return;
    ref.read(notificationServiceProvider).showError(
      appText(
        context,
        english: 'Could not update your list. Try again.',
        arabic: 'تعذّر تحديث قائمتك. حاول مرة أخرى.',
      ),
    );
  }

  Future<void> _toggleFavorite() async {
    if (_busy) return;
    final item = widget.item;
    setState(() => _busy = true);
    try {
      final owner = await _readyOwner();
      if (!mounted || owner == null) return;
      if (widget.item.url != item.url ||
          widget.item.provider != item.provider ||
          _owner(ref.read(animeWitcherAccountServiceProvider)) != owner ||
          libraryReadState != DetailsLibraryReadState.confirmed) {
        _showOwnerChanged();
        return;
      }
      final current = libraryMembership;
      await _editMembership(
        owner,
        current,
        (category: current.category, favorite: !current.favorite),
        favorite: true,
      );
    } catch (error) {
      _showFailure(error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _editing = false;
        });
      }
    }
  }

  Future<void> _chooseList() async {
    if (_busy) return;
    if (_expandedOwner != null) {
      setState(() => _expandedOwner = null);
      return;
    }
    final item = widget.item;
    setState(() => _busy = true);
    try {
      final owner = await _readyOwner();
      if (!mounted || owner == null) return;
      final currentOwner = _currentOwner(owner);
      if (!currentOwner() ||
          widget.item.url != item.url ||
          widget.item.provider != item.provider ||
          libraryReadState != DetailsLibraryReadState.confirmed) {
        _showOwnerChanged();
        return;
      }
      setState(() => _expandedOwner = owner);
    } catch (error) {
      _showFailure(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyChoice(
    LibraryCategory? category,
    _Owner owner,
    MultimediaItem item,
    LibraryMembership previous,
  ) async {
    if (_busy || _expandedOwner != owner) return;
    setState(() => _busy = true);
    try {
      final currentOwner = _currentOwner(owner);
      if (!currentOwner() ||
          widget.item.url != item.url ||
          widget.item.provider != item.provider ||
          libraryReadState != DetailsLibraryReadState.confirmed) {
        _showOwnerChanged();
        return;
      }
      // A changed category or now-ineligible choice must be reviewed.
      final membership = libraryMembership;
      if (membership.category != previous.category ||
          (category != null &&
              !LibraryCategory.assignmentValuesFor(widget.item)
                  .contains(category))) {
        _showOwnerChanged();
        return;
      }
      await _editMembership(
        owner,
        membership,
        (category: category, favorite: membership.favorite),
        favorite: false,
      );
    } catch (error) {
      _showFailure(error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _editing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (AnimeWitcherSyncIds.nativePreviewAnimeId(widget.item) == null) {
      return const SizedBox.shrink();
    }
    listenToLibraryAccount();
    ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => state.asData?.value.profile?.documentId,
      ),
    );
    final account = ref.watch(animeWitcherAccountServiceProvider);
    // Guests have not confirmed the server-side state; do not initialize an
    // entire local library shelf just to paint two disabled membership values.
    final known = account.isSignedIn &&
        libraryReadState == DetailsLibraryReadState.confirmed;
    final LibraryMembership membership = known
        ? libraryMembership
        : const (category: null, favorite: false);
    final loading = account.isSignedIn &&
        libraryReadState == DetailsLibraryReadState.loading;
    final unavailable = account.isSignedIn &&
        libraryReadState == DetailsLibraryReadState.unavailable;
    final disabled = loading || _busy;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fallbackColor =
        theme.brightness == Brightness.dark ? Colors.black45 : Colors.white54;
    final category = membership.category;
    final expandedOwner = _expandedOwner;
    final addToList = appText(
      context,
      english: 'Add to list',
      arabic: 'أضف لقائمة',
    );
    final listLabel = category == null
        ? addToList
        : _menu.labelFor(context, category);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DetailsHeroActionRow(
          // Unlike the multi-action Details toolbar, this dedicated preview
          // need not reserve the width of every possible list label.
          readablePrimaryLabels: [listLabel],
          children: [
            DetailsHeroPill(
              key: const ValueKey('anime-preview-choose-list'),
              readableLabel: true,
              label: listLabel,
              icon: category == null
                  ? Icons.bookmark_border_rounded
                  : _menu.iconFor(category),
              selected: category != null,
              tooltip: appText(
                context,
                english: 'Choose list',
                arabic: 'اختر قائمة',
              ),
              fallbackColor: fallbackColor,
              trailing: loading || _editing
                  ? SizedBox.square(
                      dimension: kDetailsHeroPillTrailingSize,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.onSurface,
                      ),
                    )
                  : AnimatedRotation(
                      turns: expandedOwner == null ? 0 : 0.5,
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      child: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: kDetailsHeroPillTrailingSize,
                      ),
                    ),
              onPressed: _busy || (loading && expandedOwner == null)
                  ? null
                  : _chooseList,
            ),
            DetailsHeroFavoriteButton(
              key: const ValueKey('anime-preview-favorite'),
              favorite: membership.favorite,
              foregroundColor: colors.onSurface,
              fallbackColor: fallbackColor,
              onPressed: disabled ? null : _toggleFavorite,
            ),
          ],
        ),
        AnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: Curves.easeInOutCubic,
          alignment: Alignment.topCenter,
          child: expandedOwner == null
              ? const SizedBox.shrink()
              : _InlinePreviewLists(
                  item: widget.item,
                  membership: membership,
                  currentOwner: _currentOwner(expandedOwner),
                  enabled: !disabled && known,
                  onPick: (choice, item, previous) => _applyChoice(
                    choice,
                    expandedOwner,
                    item,
                    previous,
                  ),
                ),
        ),
        if (unavailable)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 10),
            child: Text(
              appText(
                context,
                english: 'Membership unavailable. Tap either action to retry.',
                arabic: 'تعذّر تحميل قوائمك. اضغط لإعادة المحاولة.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

/// One explicit selection changes only the standard category membership.
/// The quick preview does not initialize or display named custom lists.
class _InlinePreviewLists extends ConsumerWidget {
  const _InlinePreviewLists({
    required this.item,
    required this.membership,
    required this.currentOwner,
    required this.enabled,
    required this.onPick,
  });

  final MultimediaItem item;
  final LibraryMembership membership;
  final bool Function() currentOwner;
  final bool enabled;
  final Future<void> Function(
    LibraryCategory? category,
    MultimediaItem item,
    LibraryMembership membership,
  ) onPick;
  static const _menu = DetailsLibraryMenuPresentation.anime;

  double _panelWidth(BuildContext context, double available) {
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = Theme.of(context).textTheme.bodyMedium;
    final labels = [
      for (final category in LibraryCategory.assignmentValuesFor(item))
        _menu.labelFor(context, category),
      if (membership.category != null)
        appText(context, english: 'Remove from list', arabic: 'إزالة من القائمة'),
    ];
    var longest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: titleStyle),
        textDirection: Directionality.of(context),
        locale: Localizations.maybeLocaleOf(context),
        textScaler: scaler,
      )..layout();
      longest = math.max(longest, painter.width);
      painter.dispose();
    }
    // Reserve both icons, two 8px gaps and the 12px side insets. Keep the
    // simple menu narrow at normal text sizes; larger labels can wrap or
    // grow with accessibility scaling, never past the available viewport.
    final desired = math.max(216.0, longest.ceilToDouble() + 88.0);
    final scale = math.max(1.0, scaler.scale(14) / 14);
    return math.min(available, math.min(desired, 245.0 * scale));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(accountDataRevisionProvider);
    ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => state.asData?.value.profile?.documentId,
      ),
    );
    final active = currentOwner();
    final colors = Theme.of(context).colorScheme;
    final panel = Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: active
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final category in LibraryCategory.assignmentValuesFor(item))
                    ListTile(
                      dense: true,
                      minTileHeight: 44,
                      visualDensity: VisualDensity.standard,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      horizontalTitleGap: 8,
                      minLeadingWidth: 24,
                      leading: Icon(_menu.iconFor(category)),
                      title: Text(_menu.labelFor(context, category)),
                      trailing: membership.category == category
                          ? Icon(Icons.check_rounded, color: colors.primary)
                          : null,
                      selected: membership.category == category,
                      onTap: enabled
                          ? () => onPick(
                              category,
                              item,
                              membership,
                            )
                          : null,
                    ),
                  if (membership.category != null)
                    ListTile(
                      dense: true,
                      minTileHeight: 44,
                      visualDensity: VisualDensity.standard,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      horizontalTitleGap: 8,
                      minLeadingWidth: 24,
                      leading: Icon(Icons.remove_circle_outline, color: colors.error),
                      title: Text(
                        appText(context, english: 'Remove from list', arabic: 'إزالة من القائمة'),
                        style: TextStyle(color: colors.error),
                      ),
                      onTap: enabled
                          ? () => onPick(
                              null,
                              item,
                              membership,
                            )
                          : null,
                    ),
                ],
              )
            : Padding(
                padding: const EdgeInsets.all(12),
                child: Text(appText(
                  context,
                  english: 'Your account changed. Collapse the list and choose again.',
                  arabic: 'تغيّر الحساب. أطوِ القائمة وافتحها مجددًا.',
                )),
              ),
    );
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          key: const ValueKey('anime-preview-inline-lists'),
          width: _panelWidth(context, constraints.maxWidth),
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: panel,
          ),
        ),
      ),
    );
  }
}
