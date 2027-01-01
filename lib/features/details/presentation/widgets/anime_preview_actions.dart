import 'dart:async';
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
import '../../../../shared/widgets/apple_liquid_glass.dart';
import '../../../../shared/widgets/interface_effects_scope.dart';
import '../../../library/presentation/library_auth.dart';
import '../../../library/presentation/library_provider.dart';
import '../details_library_membership.dart';
import 'details_hero_actions.dart';
import 'details_hero_library_actions.dart';

bool _isPreviewManga(MultimediaItem item) =>
    item.contentType == MultimediaContentType.manga;

bool _isSupportedPreviewItem(MultimediaItem item) =>
    AnimeWitcherSyncIds.nativePreviewAnimeId(item) != null ||
    AnimeWitcherSyncIds.nativePreviewMangaId(item) != null;

DetailsLibraryMenuPresentation _previewMenuFor(MultimediaItem item) =>
    _isPreviewManga(item)
    ? DetailsLibraryMenuPresentation.manga
    : DetailsLibraryMenuPresentation.anime;

List<LibraryCategory> _previewCategoriesFor(MultimediaItem item) =>
    _isPreviewManga(item)
    ? LibraryCategory.primaryValues
    : LibraryCategory.assignmentValuesFor(item);

/// Size changes in this preview are immediate when Reduce Motion is enabled.
/// A zero-duration AnimatedSize still restarts its controller during layout,
/// which can synchronously mark RenderAnimatedSize dirty inside its own layout.
/// Reparent the same child if accessibility changes while the preview is open,
/// preserving its artwork, focus and inline menu state.
class PreviewSizeTransition extends StatefulWidget {
  const PreviewSizeTransition({
    super.key,
    required this.reduceMotion,
    required this.duration,
    this.curve = Curves.linear,
    required this.child,
  });

  final bool reduceMotion;
  final Duration duration;
  final Curve curve;
  final Widget child;

  @override
  State<PreviewSizeTransition> createState() => _PreviewSizeTransitionState();
}

class _PreviewSizeTransitionState extends State<PreviewSizeTransition> {
  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    if (widget.reduceMotion) return content;
    return AnimatedSize(
      duration: widget.duration,
      curve: widget.curve,
      alignment: Alignment.topCenter,
      child: content,
    );
  }
}

/// The native catalog quick-preview actions, using the same remote membership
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
  DetailsLibraryMenuPresentation get _menu => _previewMenuFor(widget.item);

  @override
  MultimediaItem get libraryItem => widget.item;

  @override
  bool get requireConfirmedMangaLibrary => true;

  @override
  void initState() {
    super.initState();
    if (_isSupportedPreviewItem(widget.item)) {
      scheduleLibraryRead();
    }
  }

  @override
  void didUpdateWidget(covariant AnimePreviewActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider ||
        oldWidget.item.contentType != widget.item.contentType) {
      _expandedOwner = null;
      if (_isSupportedPreviewItem(widget.item)) {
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
    final edit = _isPreviewManga(item)
        ? library.editNativeMangaPreviewMembership
        : library.editNativeAnimePreviewMembership;
    await editLibrary(
      next,
      () => edit(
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
              !_previewCategoriesFor(widget.item).contains(category))) {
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
    if (!_isSupportedPreviewItem(widget.item)) {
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
        PreviewSizeTransition(
          reduceMotion: MediaQuery.disableAnimationsOf(context),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOutCubic,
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

/// Space to reserve before opening the inline menu. A confirmed membership
/// can add a sixth (remove) choice while the preview is already visible.
double previewExpandedActionsHeight(
  BuildContext context,
  MultimediaItem item,
  double width,
) {
  final menu = _previewMenuFor(item);
  final style = Theme.of(context).textTheme.bodyMedium ??
      const TextStyle(fontSize: 14);
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  final locale = Localizations.maybeLocaleOf(context);
  double height(String label, double maxWidth, TextStyle textStyle) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: textStyle),
      textDirection: direction,
      locale: locale,
      textScaler: scaler,
    )..layout(maxWidth: math.max(1.0, maxWidth));
    final result = painter.height.ceilToDouble();
    painter.dispose();
    return result;
  }

  final categoryLabels = [
    for (final category in LibraryCategory.primaryValues)
      menu.labelFor(context, category),
  ];
  final removeLabel = buildDetailsRemoveFromListMenuItem(
    context,
    value: 'remove',
  ).label;
  // The actual menu may get wider, never narrower than 216 when that
  // fits. Use its narrower bound to allow for wrapped labels at large
  // text sizes, including the selected and destructive weights.
  final panelInkWidth = math.min(width, 216.0) - 60;
  final menuStyle = style.copyWith(fontWeight: FontWeight.w600);
  var menuHeight = 8.0; // gap above the menu
  for (final label in [...categoryLabels, removeLabel]) {
    final ink = height(label, panelInkWidth, menuStyle);
    // Same 44px minimum row, 10px vertical padding and 2px outer
    // margin above and below as the shared Details glass menu.
    menuHeight += math.max(44.0, 20 + ink) + 4;
  }

  var pillHeight = kDetailsHeroActionHeight;
  final actionStyle = style.copyWith(fontSize: 14, fontWeight: FontWeight.w500);
  for (final label in [
    ...categoryLabels,
    appText(context, english: 'Add to list', arabic: 'أضف لقائمة'),
  ]) {
    pillHeight = math.max(pillHeight, height(label, width - 94, actionStyle) + 12);
  }
  // With very little room the existing Details toolbar can stack.
  final stacked = width < 144 || (width < 280 && scaler.scale(14) > 22);
  return pillHeight + menuHeight + (stacked ? kDetailsHeroActionHeight + 8 : 0);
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
  static const _removeValue = '__remove_from_preview_list__';

  double _panelWidth(
    BuildContext context,
    double available,
    List<AppleNativeMenuItem> items,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = Theme.of(context).textTheme.bodyMedium;
    var longest = 0.0;
    for (final item in items) {
      final painter = TextPainter(
        text: TextSpan(
          text: item.label,
          style: titleStyle?.copyWith(
            fontWeight: item.destructive ||
                    membership.category?.storageKey == item.value
                ? FontWeight.w600
                : null,
          ),
        ),
        textDirection: Directionality.of(context),
        locale: Localizations.maybeLocaleOf(context),
        textScaler: scaler,
      )..layout();
      longest = math.max(longest, painter.width);
      painter.dispose();
    }
    // Match the actual Details menu rows: 28px glyph/check, two 6px row
    // margins and two 10px paddings. Extra room is only for label wrapping.
    final desired = math.max(216.0, longest.ceilToDouble() + 60.0);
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
    final categories = _previewCategoriesFor(item);
    final items = _previewMenuFor(item).items(
      context,
      categories,
      current: membership.category,
      removeValue: _removeValue,
    );
    final panel = active
        ? Material(
            type: MaterialType.transparency,
            child: BlurredMenuPanel(
              items: items,
              selectedValue: membership.category?.storageKey ?? '',
              tint: colors.onSurface,
              fallbackIcon: Icons.bookmark_border_rounded,
              opaqueSurface: !InterfaceEffectsScope.blurEnabledOf(context),
              wrapLabels: true,
              rowsEnabled: enabled,
              onPick: (value) {
                if (!enabled || !currentOwner()) return;
                if (value == _removeValue && membership.category != null) {
                  unawaited(onPick(null, item, membership));
                  return;
                }
                for (final category in categories) {
                  if (category.storageKey == value) {
                    unawaited(onPick(category, item, membership));
                    return;
                  }
                }
              },
            ),
          )
        : Material(
            color: colors.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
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
          width: _panelWidth(context, constraints.maxWidth, items),
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: panel,
          ),
        ),
      ),
    );
  }
}
