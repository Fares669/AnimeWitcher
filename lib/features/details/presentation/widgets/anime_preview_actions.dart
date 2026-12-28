import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_account_service.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/storage/library_category.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/account_avatar_button.dart';
import '../../../library/domain/custom_library_list.dart';
import '../../../library/presentation/custom_lists_provider.dart';
import '../../../library/presentation/library_auth.dart';
import '../../../library/presentation/library_provider.dart';
import '../details_library_membership.dart';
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
    if (customListAnimeId(widget.item) != null) scheduleLibraryRead();
  }

  @override
  void didUpdateWidget(covariant AnimePreviewActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider) {
      _expandedOwner = null;
      scheduleLibraryRead();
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
    _PreviewListChoice choice,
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
      switch (choice) {
        case _StandardListChoice(:final category):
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
        case _CustomListChoice(:final id, :final scope, :final remove):
          final activeScope = ref.read(customListScopeProvider);
          if (!identical(activeScope, scope) || !scope.isCurrentAccount) {
            _showOwnerChanged();
            return;
          }
          final lists = ref.read(customListsProvider).asData?.value;
          final list = lists == null ? null : customListById(lists, id);
          if (list == null || list.containsTitle(item) != remove) {
            _showOwnerChanged();
            return;
          }
          final notifier = ref.read(customListsProvider.notifier);
          setState(() => _editing = true);
          if (remove) {
            await notifier.removeTitle(scope, id, item);
          } else {
            await notifier.addTitle(scope, id, item);
          }
      }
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
    if (customListAnimeId(widget.item) == null) return const SizedBox.shrink();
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
    final colors = Theme.of(context).colorScheme;
    final category = membership.category;
    final expandedOwner = _expandedOwner;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: const ValueKey('anime-preview-favorite'),
          dense: true,
          contentPadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 0),
          leading: Icon(
            membership.favorite ? Icons.favorite : Icons.favorite_border,
            color: membership.favorite ? colors.error : null,
          ),
          title: Text(
            membership.favorite
                ? appText(context, english: 'Remove favorite', arabic: 'إزالة من المفضلة')
                : appText(context, english: 'Add to favorites', arabic: 'إضافة إلى المفضلة'),
          ),
          onTap: disabled ? null : _toggleFavorite,
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        ListTile(
          key: const ValueKey('anime-preview-choose-list'),
          dense: true,
          contentPadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 0),
          leading: Icon(
            category == null
                ? Icons.bookmark_add_outlined
                : _menu.iconFor(category),
          ),
          title: Text(
            appText(context, english: 'Add to my lists', arabic: 'إضافة إلى قوائمي'),
          ),
          subtitle: category == null ? null : Text(_menu.labelFor(context, category)),
          trailing: loading || _editing
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : AnimatedRotation(
                  turns: expandedOwner == null ? 0 : 0.5,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 200),
                  child: const Icon(Icons.keyboard_arrow_down_rounded),
                ),
          onTap: _busy || (loading && expandedOwner == null)
              ? null
              : _chooseList,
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

sealed class _PreviewListChoice {
  const _PreviewListChoice();
}

class _StandardListChoice extends _PreviewListChoice {
  const _StandardListChoice(this.category);
  final LibraryCategory? category;
}

class _CustomListChoice extends _PreviewListChoice {
  const _CustomListChoice(this.id, this.scope, {required this.remove});
  final String id;
  final CustomLibraryScope scope;
  final bool remove;
}

/// One explicit selection changes only that membership. Custom named lists
/// remain independent from the standard category and from one another.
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
    _PreviewListChoice choice,
    MultimediaItem item,
    LibraryMembership membership,
  ) onPick;
  static const _menu = DetailsLibraryMenuPresentation.anime;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(accountDataRevisionProvider);
    ref.watch(
      animeWitcherAccountControllerProvider.select(
        (state) => state.asData?.value.profile?.documentId,
      ),
    );
    final active = currentOwner();
    final scope = active ? ref.watch(customListScopeProvider) : null;
    final custom = scope == null || !scope.isCurrentAccount || !scope.isSynced
        ? null
        : ref.watch(customListsProvider);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('anime-preview-inline-lists'),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 10),
      child: Material(
        color: colors.surfaceContainerLow.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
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
                      visualDensity: VisualDensity.compact,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      horizontalTitleGap: 8,
                      leading: Icon(_menu.iconFor(category)),
                      title: Text(_menu.labelFor(context, category)),
                      trailing: membership.category == category
                          ? Icon(Icons.check_rounded, color: colors.primary)
                          : null,
                      selected: membership.category == category,
                      onTap: enabled
                          ? () => onPick(
                              _StandardListChoice(category),
                              item,
                              membership,
                            )
                          : null,
                    ),
                  if (membership.category != null)
                    ListTile(
                      dense: true,
                      minTileHeight: 44,
                      visualDensity: VisualDensity.compact,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      horizontalTitleGap: 8,
                      leading: Icon(Icons.remove_circle_outline, color: colors.error),
                      title: Text(
                        appText(context, english: 'Remove from list', arabic: 'إزالة من القائمة'),
                        style: TextStyle(color: colors.error),
                      ),
                      onTap: enabled
                          ? () => onPick(
                              const _StandardListChoice(null),
                              item,
                              membership,
                            )
                          : null,
                    ),
                  if (custom != null && scope != null) ...[
                    const Divider(height: 1, indent: 12, endIndent: 12),
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 4),
                      child: Text(
                        appText(context, english: 'My custom lists', arabic: 'قوائمي المخصصة'),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    if (custom.isLoading)
                      const Center(child: CircularProgressIndicator())
                    else if (custom.hasError)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(appText(context, english: 'Could not load custom lists.', arabic: 'تعذّر تحميل القوائم المخصصة.')),
                      )
                    else if (custom.asData?.value.isEmpty ?? true)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(appText(context, english: 'No custom lists yet.', arabic: 'لا توجد قوائم مخصصة بعد.')),
                      )
                    else
                      for (final list in custom.asData!.value)
                        ListTile(
                          dense: true,
                          minTileHeight: 44,
                          visualDensity: VisualDensity.compact,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                          horizontalTitleGap: 8,
                          leading: const Icon(Icons.playlist_add_rounded),
                          title: Text(list.name),
                          subtitle: list.containsTitle(item)
                              ? Text(appText(context, english: 'In this list · tap to remove', arabic: 'ضمن القائمة · اضغط للإزالة'))
                              : null,
                          trailing: list.containsTitle(item)
                              ? Icon(Icons.check_rounded, color: colors.primary)
                              : null,
                          onTap: enabled
                              ? () => onPick(
                                  _CustomListChoice(
                                    list.id,
                                    scope,
                                    remove: list.containsTitle(item),
                                  ),
                                  item,
                                  membership,
                                )
                              : null,
                        ),
                  ],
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
      ),
    );
  }
}
