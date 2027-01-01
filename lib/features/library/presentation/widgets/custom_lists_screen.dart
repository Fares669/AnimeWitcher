import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, TargetPlatform, defaultTargetPlatform, kIsWeb;
// Match existing Material widgets until AnimeWitcher migrates its UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../../../core/services/notification_service.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:octo_image/octo_image.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/app_page_header.dart';
import '../../../../shared/widgets/catalog_page.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../../domain/custom_library_list.dart';
import '../custom_lists_provider.dart';
import '../library_lists.dart' show libraryForegroundAccent;
import 'bookmarks_tab.dart' show openLibraryItem;
import 'custom_list_add_picker.dart';
import 'library_selection_pane.dart';

Future<void> openCustomLibraryLists(BuildContext context) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => const CustomListsScreen()),
  );
}

typedef CustomListAddPicker = Future<void> Function(
  BuildContext context, {
  required String listTitle,
  required bool Function(MultimediaItem) containsTitle,
  required Future<bool> Function(MultimediaItem) onAdd,
  ValueListenable<bool>? ownerActive,
});

final customListAddPickerProvider = Provider<CustomListAddPicker>(
  (_) => showCustomListAddPicker,
);

bool _ownsScope(CustomLibraryScope? current, CustomLibraryScope expected) =>
    identical(current, expected) && expected.isCurrentAccount;

String _newListLabel(BuildContext context) =>
    appText(context, english: 'New list', arabic: 'قائمة جديدة');

String _editListLabel(BuildContext context) =>
    appText(context, english: 'Edit list', arabic: 'تعديل القائمة');

String _chooseCoverLabel(BuildContext context) =>
    appText(context, english: 'Choose cover', arabic: 'اختيار غلاف');

String _deleteListLabel(BuildContext context) =>
    appText(context, english: 'Delete list', arabic: 'حذف القائمة');

String _cancelLabel(BuildContext context) =>
    appText(context, english: 'Cancel', arabic: 'إلغاء');

String _scopeChangedTitle(BuildContext context) => appText(
  context,
  english: 'The account or source changed',
  arabic: 'تغيّر الحساب أو المصدر',
);

String _scopeChangedHint(BuildContext context) => appText(
  context,
  english: 'Go back to the library to open your current lists.',
  arabic: 'ارجع إلى المكتبة لفتح قوائمك الحالية.',
);

PreferredSizeWidget _listPageHeader(
  BuildContext context,
  String title, {
  List<Widget> actions = const [],
}) => AppPageAppBar.fittingTitle(
  context,
  title: title,
  paneWidth: MediaQuery.sizeOf(context).width,
  canPop: ModalRoute.canPopOf(context) ?? false,
  actions: actions,
  // The full-screen list details has only the standard 48dp overflow action.
  titleActionClearance: 56,
  titleDirection: catalogTextDirection(
    title,
    fallback: Directionality.of(context),
  ),
);

Text _nameText(
  BuildContext context,
  String name, {
  TextStyle? style,
  int? maxLines,
}) {
  final flow = Directionality.of(context);
  return Text(
    name,
    style: style,
    maxLines: maxLines,
    overflow: maxLines == null ? null : TextOverflow.ellipsis,
    textDirection: catalogTextDirection(name, fallback: flow),
    // Keep the text aligned to the poster/list start, even when the name
    // itself reads in the opposite direction.
    textAlign: flow == TextDirection.rtl ? TextAlign.right : TextAlign.left,
  );
}

Color _customListCardColor(ColorScheme colors) {
  final isDark = colors.brightness == Brightness.dark;
  return Color.alphaBlend(
    colors.primary.withValues(alpha: isDark ? 0.08 : 0.06),
    colors.surfaceContainerHigh,
  );
}

ShapeBorder _customListCardShape(ColorScheme colors) {
  final isDark = colors.brightness == Brightness.dark;
  return RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(14),
    side: BorderSide(
      color: colors.primary.withValues(alpha: isDark ? 0.22 : 0.24),
    ),
  );
}

String _coverPresetLabel(BuildContext context, CustomListCoverPreset preset) =>
    appText(context, english: preset.englishLabel, arabic: preset.arabicLabel);

class CustomListsScreen extends ConsumerWidget {
  const CustomListsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(customListScopeProvider);
    final scope = current?.isCurrentAccount == true ? current : null;
    final snapshot = ref.watch(customListsProvider);
    final lists = scope == null ? null : snapshot.asData?.value;
    final colors = Theme.of(context).colorScheme;
    final appBar = _listPageHeader(
      context,
      appText(context, english: 'My lists', arabic: 'قوائمي'),
    );
    final topInset =
        MediaQuery.paddingOf(context).top + appBar.preferredSize.height;
    final listView = lists == null || lists.isEmpty
        ? null
        : ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 98),
            itemCount: lists.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final list = lists[index];
              final count = _titleCount(context, list.items.length);
              return Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                color: _customListCardColor(colors),
                shape: _customListCardShape(colors),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  key: ValueKey('custom-list-${list.id}'),
                  onTap: () {
                    if (!_ownsScope(
                      ref.read(customListScopeProvider),
                      scope!,
                    )) {
                      return;
                    }
                    unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => CustomListContentsScreen(
                            owner: scope,
                            listId: list.id,
                          ),
                        ),
                      ),
                    );
                  },
                  leading: CustomListCoverView(
                    cover: list.cover,
                    width: 48,
                    height: 48,
                  ),
                  title: _nameText(context, list.name),
                  isThreeLine: list.description.isNotEmpty,
                  titleAlignment: ListTileTitleAlignment.center,
                  subtitle: list.description.isEmpty
                      ? Text(count)
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(count),
                            const SizedBox(height: 2),
                            _nameText(context, list.description, maxLines: 2),
                          ],
                        ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                ),
              );
            },
          );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: appBar,
      floatingActionButton: scope == null || lists == null || lists.isEmpty
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('custom-list-create'),
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              onPressed: () => _editList(context, ref, scope),
              icon: const Icon(Icons.add_rounded),
              label: Text(_newListLabel(context)),
            ),
      body: scope == null
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: _ListNotice(
                icon: Icons.lock_outline_rounded,
                title: appText(
                  context,
                  english: 'Your lists are not available right now',
                  arabic: 'قوائمك غير متاحة الآن',
                ),
                description: appText(
                  context,
                  english: 'Your lists appear with your account and the AnimeWitcher catalog.',
                  arabic: 'تظهر قوائمك مع حسابك وكتالوج AnimeWitcher.',
                ),
              ),
            )
          : lists == null
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: _loadState(
                context,
                snapshot,
                onRetry: () => ref.invalidate(customListsProvider),
              ),
            )
          : lists.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: _ListNotice(
                icon: Icons.collections_bookmark_outlined,
                title: appText(
                  context,
                  english: 'No custom lists yet',
                  arabic: 'ما عندك قوائم مخصصة',
                ),
                action: FilledButton.icon(
                  key: const ValueKey('custom-list-create'),
                  onPressed: () => _editList(context, ref, scope),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(_newListLabel(context)),
                ),
              ),
            )
          : SafeArea(
              top: false,
              child: scope.isSynced
                  ? RefreshIndicator(
                      edgeOffset: topInset,
                      onRefresh: () => ref
                          .read(customListsProvider.notifier)
                          .refreshFromServer(scope),
                      child: listView!,
                    )
                  : listView!,
            ),
    );
  }
}

enum _ListAction { edit, cover, delete }

class CustomListContentsScreen extends ConsumerStatefulWidget {
  const CustomListContentsScreen({
    super.key,
    required this.owner,
    required this.listId,
  });

  final CustomLibraryScope owner;
  final String listId;

  @override
  ConsumerState<CustomListContentsScreen> createState() =>
      _CustomListContentsScreenState();
}

class _CustomListContentsScreenState
    extends ConsumerState<CustomListContentsScreen> {
  bool _isShowingPicker = false;

  Future<void> _addTitles(CustomLibraryList list) async {
    final owner = widget.owner;
    if (_isShowingPicker ||
        !_ownsScope(ref.read(customListScopeProvider), owner)) {
      return;
    }
    _isShowingPicker = true;
    // Many visible results can check the same saved list in one frame.
    // Index its canonical URLs only as far as needed, and only while this
    // picker is open. A fresh immutable list must start with an empty index.
    CustomLibraryList? indexedList;
    var nextSavedIndex = 0;
    final indexedUrls = <String>{};
    void resetIndex(CustomLibraryList? list) {
      indexedList = list;
      nextSavedIndex = 0;
      indexedUrls.clear();
    }

    final ownerActive = ValueNotifier(true);
    final subscription = ref.listenManual(customListScopeProvider, (
      _,
      current,
    ) {
      if (ownerActive.value && !_ownsScope(current, owner)) {
        resetIndex(null);
        ownerActive.value = false;
      }
    });
    try {
      await ref.read(customListAddPickerProvider)(
        context,
        listTitle: list.name,
        ownerActive: ownerActive,
        containsTitle: (item) {
          if (!mounted ||
              !_ownsScope(ref.read(customListScopeProvider), owner)) {
            return false;
          }
          final key = customListTitleKey(item);
          if (key == null) return false;

          final rows = ref.read(customListsProvider).asData?.value;
          final current = rows == null ? null : customListById(rows, list.id);
          if (!identical(indexedList, current)) resetIndex(current);
          if (current == null) return false;
          if (indexedUrls.contains(key)) return true;
          final saved = current.items;
          while (nextSavedIndex < saved.length) {
            final url = saved[nextSavedIndex++].url;
            indexedUrls.add(url);
            if (url == key) return true;
          }
          return false;
        },
        onAdd: (item) {
          if (!mounted ||
              !_ownsScope(ref.read(customListScopeProvider), owner)) {
            throw const CustomListException(
              'تغيّر الحساب. افتح القائمة من جديد.',
            );
          }
          return ref
              .read(customListsProvider.notifier)
              .addTitle(owner, list.id, item);
        },
      );
    } catch (error) {
      if (mounted) _showListError(context, error);
    } finally {
      subscription.close();
      ownerActive.dispose();
      _isShowingPicker = false;
    }
  }

  Future<void> _chooseCover(CustomLibraryList list) async {
    final owner = widget.owner;
    if (!_ownsScope(ref.read(customListScopeProvider), owner)) return;
    final posters = <({String animeId, String title, String posterUrl})>[];
    for (final item in list.items) {
      final animeId = customListAnimeId(item);
      final poster = item.posterUrl.trim();
      if (animeId != null && poster.isNotEmpty) {
        posters.add((animeId: animeId, title: item.title, posterUrl: poster));
      }
    }
    await _ownedDialog<void>(
      context,
      owner,
      _CoverPickerDialog(
        selected: list.cover,
        posterCandidates: posters,
        onSave: (cover) => ref
            .read(customListsProvider.notifier)
            .updateCover(owner, list.id, cover),
      ),
    );
  }

  Future<void> _delete(CustomLibraryList list) async {
    final owner = widget.owner;
    final approved = await _confirmListAction(
      context,
      owner: owner,
      title: appText(context, english: 'Delete list?', arabic: 'حذف القائمة؟'),
      subject: list.name,
      description: appText(
        context,
        english: 'You can’t undo this.',
        arabic: 'لا يمكن التراجع عن الحذف.',
      ),
      confirm: _deleteListLabel(context),
    );
    if (!approved ||
        !mounted ||
        !_ownsScope(ref.read(customListScopeProvider), owner)) {
      return;
    }
    final route = ModalRoute.of(context);
    try {
      await ref
          .read(customListsProvider.notifier)
          .deleteList(owner, list.id, confirmedName: list.name);
      if (mounted && route?.isCurrent == true) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) _showListError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.owner;
    final owned = _ownsScope(ref.watch(customListScopeProvider), owner);
    final snapshot = ref.watch(customListsProvider);
    final rows = owned ? snapshot.asData?.value : null;
    final list = rows == null ? null : customListById(rows, widget.listId);
    if (list == null) {
      return _page(context, owned: owned, snapshot: snapshot, list: null);
    }
    return LibrarySelectionPane<CustomLibraryScope>(
      key: ValueKey((owner, list.id)),
      items: list.items,
      scopeLabel: list.name,
      captureOwner: (_) => owner,
      isCurrentOwner: (_, captured) =>
          _ownsScope(ref.read(customListScopeProvider), captured),
      onRemove: (bulk, captured, selected) =>
          bulk.removeFromCustomList(captured, listId: list.id, items: selected),
      builder: (controls) => _page(
        context,
        owned: owned,
        snapshot: snapshot,
        list: list,
        controls: controls,
      ),
    );
  }

  Widget _page(
    BuildContext context, {
    required bool owned,
    required AsyncValue<List<CustomLibraryList>> snapshot,
    required CustomLibraryList? list,
    LibrarySelectionControls? controls,
  }) {
    final owner = widget.owner;
    final selecting = controls?.selecting ?? false;
    final colors = Theme.of(context).colorScheme;
    final appBar = _listPageHeader(
      context,
      list?.name ??
          appText(context, english: 'Custom list', arabic: 'قائمة مخصصة'),
      actions: [
        if (list != null && !selecting)
          PopupMenuButton<_ListAction>(
            key: const ValueKey('custom-list-actions'),
            tooltip: appText(
              context,
              english: 'List options',
              arabic: 'خيارات القائمة',
            ),
            itemBuilder: (menu) => [
              PopupMenuItem(
                value: _ListAction.edit,
                child: Text(_editListLabel(menu)),
              ),
              PopupMenuItem(
                key: const ValueKey('custom-list-choose-cover'),
                value: _ListAction.cover,
                child: Text(_chooseCoverLabel(menu)),
              ),
              PopupMenuItem(
                value: _ListAction.delete,
                child: Text(_deleteListLabel(menu)),
              ),
            ],
            onSelected: (action) {
              if (!_ownsScope(ref.read(customListScopeProvider), owner)) {
                return;
              }
              switch (action) {
                case _ListAction.edit:
                  _editList(context, ref, owner, list: list);
                case _ListAction.cover:
                  unawaited(_chooseCover(list));
                case _ListAction.delete:
                  unawaited(_delete(list));
              }
            },
          ),
      ],
    );
    final topInset =
        MediaQuery.paddingOf(context).top + appBar.preferredSize.height;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: appBar,
      floatingActionButton: list == null || selecting
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('custom-list-add-title'),
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              onPressed: () => _addTitles(list),
              icon: const Icon(Icons.add_rounded),
              label: Text(
                appText(context, english: 'Add anime', arabic: 'إضافة أنمي'),
              ),
            ),
      body: !owned
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: _ListNotice(
                icon: Icons.lock_outline_rounded,
                title: _scopeChangedTitle(context),
                description: _scopeChangedHint(context),
              ),
            )
          : snapshot.asData == null
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: _loadState(
                context,
                snapshot,
                onRetry: () => ref.invalidate(customListsProvider),
              ),
            )
          : list == null
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: _ListNotice(
                icon: Icons.collections_bookmark_outlined,
                title: appText(
                  context,
                  english: 'This list no longer exists',
                  arabic: 'القائمة لم تعد موجودة',
                ),
              ),
            )
          : SafeArea(
              top: false,
              child: CatalogBody(
                topInset: topInset,
                bottomPadding: 100,
                itemsHaveRepaintBoundaries: true,
                onRefresh: owner.isSynced
                    ? () => ref
                          .read(customListsProvider.notifier)
                          .refreshFromServer(owner)
                    : null,
                emptyWidget: _ListNotice(
                  icon: Icons.video_library_outlined,
                  title: appText(
                    context,
                    english: 'This list is empty',
                    arabic: 'القائمة فارغة',
                  ),
                  description: appText(
                    context,
                    english: 'Tap “Add anime” to search.',
                    arabic: 'اضغط على «إضافة أنمي» للبحث.',
                  ),
                ),
                itemCount: list.items.length,
                itemBuilder: (context, index) {
                  final item = list.items[index];
                  Widget buildCard(bool? selection) => MultimediaCard.fromItem(
                    key: ValueKey(item.url),
                    item: item,
                    heroTag: heroTagWithId(
                      'custom-list-${list.id}',
                      item,
                      index,
                      dashed: true,
                    ),
                    selection: selection,
                    enableKeyboardSelection: controls != null,
                    onTap: () {
                      if (!_ownsScope(
                        ref.read(customListScopeProvider),
                        owner,
                      )) {
                        return;
                      }
                      if (selecting) {
                        controls!.toggle(item);
                      } else {
                        openLibraryItem(context, item);
                      }
                    },
                    onSelectionLongPress: () => controls?.toggle(item) ?? false,
                  );
                  return controls == null
                      ? buildCard(null)
                      : controls.project(item, key: item.url, builder: buildCard);
                },
              ),
            ),
    );
  }
}

String _titleCount(BuildContext context, int count) => appText(
  context,
  english: 'Anime count: $count',
  arabic: 'عدد الأنميات: $count',
);

/// Renders a custom list cover (one of the 24 Android v1.5.1 presets or a
/// chosen anime poster) with 10dp rounded corners.
class CustomListCoverView extends StatelessWidget {
  const CustomListCoverView({
    super.key,
    required this.cover,
    required this.width,
    required this.height,
    this.borderRadius = 10,
  });

  final CustomListCover cover;
  final double width;
  final double height;
  final double borderRadius;

  Widget _presetBox(CustomListCoverPreset preset) {
    final baseColor = Color(preset.colorValue);
    final symbolSize = (math.min(width, height) * 0.48).clamp(16.0, 32.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: preset.isGradient ? null : baseColor,
        gradient: preset.isGradient
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [baseColor, Color.lerp(baseColor, Colors.black, 0.45)!],
              )
            : null,
      ),
      child: Center(
        child: Text(
          preset.symbol,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            fontSize: symbolSize,
            color: Colors.white,
            height: 1,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fallback = _presetBox(cover.preset);
    final poster = cover.posterUrl;
    // The 44dp picker and 48dp list/editor share the same tiny square
    // poster. Keep one decode at the larger existing display size.
    final decodeWidth = width == height && width >= 44 && width <= 48
        ? 48.0
        : width;
    Widget posterImage(String url) {
      final cacheWidth = (decodeWidth * MediaQuery.devicePixelRatioOf(context)).ceil();
      return OctoImage(
        // These small cover slots already use the default cache at a fixed
        // decode width. Avoid copying the entire encoded poster into Dart.
        // Keep the stock provider at the artwork policy's full-size boundary.
        image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows && cacheWidth > 0 && cacheWidth < 1920
            ? QueuedPosterImageProvider.defaultCacheDisk(url)
            : CachedNetworkImageProvider(url),
        fit: BoxFit.cover,
        memCacheWidth: cacheWidth,
        placeholderBuilder: (_) => fallback,
        errorBuilder: (_, _, _) => fallback,
      );
    }
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: SizedBox(
          width: width,
          height: height,
          child: !cover.isPoster || poster == null || poster.isEmpty
              ? fallback
              : posterImage(poster),
        ),
      ),
    );
  }
}

Widget _loadState(
  BuildContext context,
  AsyncValue<List<CustomLibraryList>> state, {
  required VoidCallback onRetry,
}) => state.hasError
    ? _ListNotice(
        icon: Icons.error_outline_rounded,
        title: appText(
          context,
          english: 'Could not load your lists',
          arabic: 'تعذّر قراءة قوائمك',
        ),
        description: appText(
          context,
          english: 'Your saved list data was not deleted.',
          arabic: 'لم تُمسح بيانات القوائم.',
        ),
        action: OutlinedButton(
          onPressed: onRetry,
          child: Text(
            appText(context, english: 'Try again', arabic: 'حاول مجددًا'),
          ),
        ),
      )
    : const Center(child: CircularProgressIndicator());

class _ListNotice extends StatelessWidget {
  const _ListNotice({
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });
  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final notice = Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 38),
          const SizedBox(height: 12),
          Text(
            title,
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          if (description != null) ...[
            const SizedBox(height: 8),
            Text(description!, textAlign: TextAlign.center),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
    return LayoutBuilder(
      builder: (_, box) => Center(
        child: box.hasBoundedHeight
            ? SingleChildScrollView(primary: false, child: notice)
            : notice,
      ),
    );
  }
}

Future<T?> _ownedDialog<T>(
  BuildContext context,
  CustomLibraryScope owner,
  Widget child,
) => showDialog<T>(
  context: context,
  barrierDismissible: false,
  builder: (context) => Consumer(
    builder: (_, ref, _) {
      if (_ownsScope(ref.watch(customListScopeProvider), owner)) return child;
      return AlertDialog(
        title: Text(_scopeChangedTitle(context)),
        content: Text(_scopeChangedHint(context)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(appText(context, english: 'Close', arabic: 'إغلاق')),
          ),
        ],
      );
    },
  ),
);

Future<bool> _confirmListAction(
  BuildContext context, {
  required CustomLibraryScope owner,
  required String title,
  required String subject,
  required String description,
  required String confirm,
}) async =>
    (await _ownedDialog<bool>(
      context,
      owner,
      Builder(
        builder: (dialog) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _nameText(dialog, subject),
              const SizedBox(height: 8),
              Text(description),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(_cancelLabel(dialog)),
            ),
            FilledButton(
              key: const ValueKey('custom-list-confirm-action'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialog).colorScheme.error,
                foregroundColor: Theme.of(dialog).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(confirm),
            ),
          ],
        ),
      ),
    )) ??
    false;

void _editList(
  BuildContext context,
  WidgetRef ref,
  CustomLibraryScope owner, {
  CustomLibraryList? list,
}) {
  if (!_ownsScope(ref.read(customListScopeProvider), owner)) return;
  unawaited(
    _ownedDialog<void>(context, owner, _ListEditor(owner: owner, list: list)),
  );
}

class _ListEditor extends ConsumerStatefulWidget {
  const _ListEditor({required this.owner, this.list});
  final CustomLibraryScope owner;
  final CustomLibraryList? list;

  @override
  ConsumerState<_ListEditor> createState() => _ListEditorState();
}

class _ListEditorState extends ConsumerState<_ListEditor> {
  final _form = GlobalKey<FormState>();
  final _nameFieldAnchor = GlobalKey();
  final _nameFocus = FocusNode(debugLabel: 'Custom list name');
  late final _name = TextEditingController(text: widget.list?.name);
  late final _description = TextEditingController(
    text: widget.list?.description,
  );
  CustomListCover _cover = CustomListCover.defaultCover;
  bool _saving = false;
  String? _error;

  Future<void> _pickCover() async {
    if (_saving) return;
    final picked = await _ownedDialog<CustomListCover>(
      context,
      widget.owner,
      _CoverPickerDialog(selected: _cover, posterCandidates: const []),
    );
    if (picked != null && mounted) {
      setState(() => _cover = picked);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_form.currentState?.validate() != true) {
      _nameFocus.requestFocus();
      // The inline error changes the field height. Reveal the complete field
      // after layout, if the person is still correcting the name here.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            ModalRoute.isCurrentOf(context) != true ||
            !_nameFocus.hasFocus) {
          return;
        }
        final field = _nameFieldAnchor.currentContext;
        if (field != null) unawaited(Scrollable.ensureVisible(field));
      });
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final controller = ref.read(customListsProvider.notifier);
      final list = widget.list;
      if (list == null) {
        await controller.createList(
          widget.owner,
          name: _name.text,
          description: _description.text,
          cover: _cover,
        );
      } else {
        await controller.updateList(
          widget.owner,
          list.id,
          name: _name.text,
          description: _description.text,
        );
      }
      if (mounted &&
          ModalRoute.isCurrentOf(context) == true &&
          _ownsScope(ref.read(customListScopeProvider), widget.owner)) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = _listErrorText(context, error);
      });
    }
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Widget _field(
    BuildContext context, {
    required String label,
    required Widget Function(InputDecoration, Color) editor,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = libraryForegroundAccent(colors);
    final enlarged = MediaQuery.textScalerOf(context).scale(16) > 24;
    final focusedBorder = theme.inputDecorationTheme.focusedBorder;
    final field = editor(
      InputDecoration(
        labelText: enlarged ? null : label,
        focusedBorder: focusedBorder?.copyWith(
          borderSide: focusedBorder.borderSide.copyWith(color: accent),
        ),
        floatingLabelStyle: WidgetStateTextStyle.resolveWith((states) {
          if (states.contains(WidgetState.error)) {
            return TextStyle(color: colors.error);
          }
          return TextStyle(
            color: states.contains(WidgetState.focused)
                ? accent
                : colors.onSurfaceVariant,
          );
        }),
      ),
      accent,
    );
    if (!enlarged) return field;
    // Outlined floating labels reserve one line. Keep the whole label and
    // its optional marker readable above the same input at larger scales.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(child: Text(label)),
        const SizedBox(height: 6),
        Semantics(label: label, child: field),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(
        widget.list == null ? _newListLabel(context) : _editListLabel(context),
      ),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.list == null) ...[
              InkWell(
                key: const ValueKey('custom-list-cover-picker'),
                borderRadius: BorderRadius.circular(12),
                onTap: _saving ? null : _pickCover,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 2,
                  ),
                  child: Row(
                    children: [
                      CustomListCoverView(cover: _cover, width: 48, height: 48),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _chooseCoverLabel(context),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            KeyedSubtree(
              key: _nameFieldAnchor,
              child: _field(
                context,
                label: appText(
                  context,
                  english: 'List name',
                  arabic: 'اسم القائمة',
                ),
                editor: (decoration, accent) => TextFormField(
                  key: const ValueKey('custom-list-name'),
                  controller: _name,
                  focusNode: _nameFocus,
                  enabled: !_saving,
                  maxLength: customListNameLimit,
                  textInputAction: TextInputAction.next,
                  cursorColor: accent,
                  decoration: decoration.copyWith(errorMaxLines: 3),
                  validator: (value) => isCustomListNameValid(value ?? '')
                      ? null
                      : appText(
                          context,
                          english: 'Enter a list name',
                          arabic: 'اكتب اسمًا للقائمة',
                        ),
                ),
              ),
            ),
            _field(
              context,
              label: appText(
                context,
                english: 'Description (optional)',
                arabic: 'الوصف (اختياري)',
              ),
              editor: (decoration, accent) => TextFormField(
                key: const ValueKey('custom-list-description'),
                controller: _description,
                enabled: !_saving,
                maxLength: customListDescriptionLimit,
                minLines: 2,
                maxLines: 4,
                cursorColor: accent,
                decoration: decoration,
              ),
            ),
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(_cancelLabel(context)),
        ),
        FilledButton(
          key: const ValueKey('custom-list-save'),
          onPressed: _saving ? null : _save,
          child: Text(
            _saving
                ? appText(context, english: 'Saving…', arabic: 'جارٍ الحفظ…')
                : appText(context, english: 'Save', arabic: 'حفظ'),
          ),
        ),
      ],
    ),
  );
}

class _CoverPickerDialog extends StatefulWidget {
  const _CoverPickerDialog({
    required this.selected,
    required this.posterCandidates,
    this.onSave,
  });

  final CustomListCover selected;
  final List<({String animeId, String title, String posterUrl})>
  posterCandidates;
  final Future<void> Function(CustomListCover)? onSave;

  @override
  State<_CoverPickerDialog> createState() => _CoverPickerDialogState();
}

class _CoverPickerDialogState extends State<_CoverPickerDialog> {
  final _choicesScroll = ScrollController();
  late bool _showPosters = widget.selected.isPoster;
  late CustomListCover _draft = widget.selected;
  bool _saving = false;
  String? _error;

  int get _posterRowCount {
    final posters = widget.posterCandidates;
    return posters.isEmpty ? 0 : 2 + (_showPosters ? posters.length : 0);
  }

  @override
  void dispose() {
    _choicesScroll.dispose();
    super.dispose();
  }

  void _select(CustomListCover cover) {
    if (widget.onSave == null) {
      Navigator.of(context).pop(cover);
      return;
    }
    setState(() {
      _draft = cover;
      _error = null;
    });
  }

  Future<void> _save() async {
    final save = widget.onSave;
    if (save == null || _saving || _draft == widget.selected) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await save(_draft);
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = _listErrorText(context, error);
      });
      if (_choicesScroll.hasClients) _choicesScroll.jumpTo(0);
    }
  }

  Widget _coverTile({
    required Key key,
    required CustomListCover cover,
    required Widget title,
    required Color accent,
  }) {
    final selected = _draft == cover;
    return ListTile(
      key: key,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      selected: selected,
      selectedTileColor: accent.withValues(alpha: 0.14),
      leading: CustomListCoverView(cover: cover, width: 44, height: 44),
      title: title,
      trailing: selected ? Icon(Icons.check_rounded, color: accent) : null,
      onTap: _saving ? null : () => _select(cover),
    );
  }

  Widget _choices(Color accent) {
    final posters = widget.posterCandidates;
    final posterRows = _posterRowCount;
    final styles = CustomListCover.pickerOrder;
    return SliverList.builder(
      itemCount: posterRows + styles.length,
      itemBuilder: (context, index) {
        if (index >= posterRows) {
          final style = styles[index - posterRows];
          return _coverTile(
            key: ValueKey('custom-list-cover-style-$style'),
            cover: CustomListCover.preset(style),
            title: Text(
              _coverPresetLabel(context, CustomListCover.presets[style]),
            ),
            accent: accent,
          );
        }
        if (index == 0) {
          return ListTile(
            key: const ValueKey('custom-list-toggle-posters'),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            leading: const Icon(Icons.photo_library_outlined),
            title: Text(
              _showPosters
                  ? appText(
                      context,
                      english: 'Hide anime posters',
                      arabic: 'إخفاء ملصقات الأنمي',
                    )
                  : appText(
                      context,
                      english: 'Show anime posters',
                      arabic: 'عرض ملصقات الأنمي',
                    ),
            ),
            trailing: Icon(
              _showPosters
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
            ),
            onTap: _saving
                ? null
                : () => setState(() => _showPosters = !_showPosters),
          );
        }
        if (index == posterRows - 1) return const Divider(height: 16);
        final candidate = posters[index - 1];
        return _coverTile(
          key: ValueKey('custom-list-cover-poster-${candidate.animeId}'),
          cover: CustomListCover.poster(
            animeId: candidate.animeId,
            posterUrl: candidate.posterUrl,
          ),
          title: _nameText(context, candidate.title),
          accent: accent,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = _chooseCoverLabel(context);
    final media = MediaQuery.of(context);
    // At accessibility text sizes a pinned heading and stacked actions can
    // take more than the entire height. Let only the heading scroll with the
    // list in short windows; keeping actions pinned makes retry reachable.
    final scrollHeading =
        media.size.height - media.viewInsets.vertical < 420 &&
        media.textScaler.scale(14) > 28;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        semanticLabel: scrollHeading ? title : null,
        title: scrollHeading ? null : Text(title),
        insetPadding: scrollHeading
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
            : null,
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        content: SizedBox(
          width: 320,
          height: 400,
          child: CustomScrollView(
            controller: _choicesScroll,
            semanticChildCount:
                _posterRowCount + CustomListCover.pickerOrder.length,
            slivers: [
              // Keep feedback in the choices' scroll area so large text
              // cannot displace the choices in a short dialog.
              if (_error != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(color: colors.error),
                      ),
                    ),
                  ),
                ),
              if (scrollHeading)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        style:
                            theme.dialogTheme.titleTextStyle ??
                            (theme.useMaterial3
                                ? theme.textTheme.headlineSmall
                                : theme.textTheme.titleLarge),
                      ),
                    ),
                  ),
                ),
              _choices(colors.primary),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: Text(_cancelLabel(context)),
          ),
          if (widget.onSave != null)
            FilledButton(
              key: const ValueKey('custom-list-save-cover'),
              onPressed: _saving || _draft == widget.selected ? null : _save,
              child: Text(
                _saving
                    ? appText(
                        context,
                        english: 'Saving…',
                        arabic: 'جارٍ الحفظ…',
                      )
                    : appText(context, english: 'Save', arabic: 'حفظ'),
              ),
            ),
        ],
      ),
    );
  }
}

String _listErrorText(BuildContext context, Object error) {
  // Only surface the feature's authored action feedback; never show raw
  // storage or underlying errors. Unknown messages use the retry copy in EN.
  final message = error is CustomListException ? error.message : null;
  return appText(
    context,
    english: switch (message) {
      'تغيّر الحساب. افتح القائمة من جديد.' =>
        'The account changed. Reopen this list.',
      'تغيّر الحساب أو المصدر. افتح قوائمك من جديد.' =>
        'The account or source changed. Reopen your lists.',
      'تغيّر اسم القائمة. راجعها وحاول مجددًا.' =>
        'The list name changed. Review it and try again.',
      'القوائم المخصصة تدعم الأنمي من كتالوج AnimeWitcher فقط.' =>
        'Custom lists only support anime from the AnimeWitcher catalog.',
      'هذا العنوان ليس من كتالوج AnimeWitcher.' =>
        'This title is not in the AnimeWitcher catalog.',
      'تعذّرت مزامنة التغيير مع السيرفر.' =>
        'Could not sync this change with the server. Try again.',
      'القائمة لم تعد موجودة.' => 'This list no longer exists.',
      'الأنمي المختار لم يعد في هذه القائمة.' =>
        'That anime is no longer in this list.',
      'اكتب اسمًا صالحًا للقائمة.' => 'Enter a valid list name.',
      'وصف القائمة طويل جدًا.' => 'The list description is too long.',
      _ => 'Could not save your change. Try again.',
    },
    arabic: message ?? 'تعذّر حفظ التغيير. حاول مجددًا.',
  );
}

void _showListError(BuildContext context, Object error) {
  notificationServiceOf(context).showError(
    _listErrorText(context, error),
    duration: const Duration(seconds: 4),
  );
}
