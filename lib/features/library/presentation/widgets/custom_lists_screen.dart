import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
// Match existing Material widgets until AnimeWitcher migrates its UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/app_page_header.dart';
import '../../domain/custom_library_list.dart';
import '../custom_lists_provider.dart';
import '../library_lists.dart' show libraryForegroundAccent;
import 'bookmarks_tab.dart' show openLibraryItem;
import 'custom_list_add_picker.dart';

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
);

Text _nameText(BuildContext context, String name, {TextStyle? style}) {
  final flow = Directionality.of(context);
  return Text(
    name,
    style: style,
    textDirection: catalogTextDirection(name, fallback: flow),
    // Keep the text aligned to the poster/list start, even when the name
    // itself reads in the opposite direction.
    textAlign: flow == TextDirection.rtl ? TextAlign.right : TextAlign.left,
  );
}

TextStyle? _captionStyle(BuildContext context) {
  final theme = Theme.of(context);
  return theme.textTheme.bodySmall?.copyWith(
    color: theme.colorScheme.onSurfaceVariant,
  );
}

class CustomListsScreen extends ConsumerWidget {
  const CustomListsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(customListScopeProvider);
    final scope = current?.isCurrentAccount == true ? current : null;
    final snapshot = ref.watch(customListsProvider);
    final lists = scope == null ? null : snapshot.asData?.value;
    return Scaffold(
      appBar: _listPageHeader(
        context,
        appText(context, english: 'My lists', arabic: 'قوائمي'),
      ),
      floatingActionButton: scope == null || lists == null || lists.isEmpty
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('custom-list-create'),
              onPressed: () => _editList(context, ref, scope),
              icon: const Icon(Icons.add_rounded),
              label: Text(_newListLabel(context)),
            ),
      body: scope == null
          ? _ListNotice(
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
            )
          : lists == null
          ? _loadState(
              context,
              snapshot,
              onRetry: () => ref.invalidate(customListsProvider),
            )
          : lists.isEmpty
          ? _ListNotice(
              icon: Icons.collections_bookmark_outlined,
              title: appText(
                context,
                english: 'No custom lists yet',
                arabic: 'ما عندك قوائم مخصصة',
              ),
              description: appText(
                context,
                english: 'Collect the anime and manga you like. Lists are saved on this device.',
                arabic: 'اجمع الأنمي والمانجا اللي تحبها. القوائم محفوظة على هذا الجهاز.',
              ),
              action: FilledButton.icon(
                key: const ValueKey('custom-list-create'),
                onPressed: () => _editList(context, ref, scope),
                icon: const Icon(Icons.add_rounded),
                label: Text(_newListLabel(context)),
              ),
            )
          : SafeArea(
              top: false,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 98),
                itemCount: lists.length + 1,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Text(
                        appText(
                          context,
                          english: 'Your lists are saved on this device.',
                          arabic: 'قوائمك محفوظة على هذا الجهاز.',
                        ),
                        style: _captionStyle(context),
                      ),
                    );
                  }
                  final list = lists[index - 1];
                  final count = _titleCount(context, list.items.length);
                  return Card(
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: ValueKey('custom-list-${list.id}'),
                      onTap: () {
                        if (!_ownsScope(
                          ref.read(customListScopeProvider),
                          scope,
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
                      leading: _ListArtwork(
                        url: list.coverUrl,
                        width: 48,
                        height: 48,
                      ),
                      title: _nameText(context, list.name),
                      subtitle: Text(
                        list.description.isEmpty
                            ? count
                            : '$count · ${list.description}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

enum _ListAction { edit, delete }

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

  Future<void> _delete(CustomLibraryList list) async {
    final owner = widget.owner;
    final approved = await _confirmListAction(
      context,
      owner: owner,
      title: appText(context, english: 'Delete list?', arabic: 'حذف القائمة؟'),
      subject: list.name,
      description: appText(
        context,
        english: 'Only this custom list will be deleted. Your library and downloads will stay as they are.',
        arabic: 'تُحذف القائمة المخصصة فقط، وتبقى مكتبتك وتنزيلاتك كما هي.',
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

  Future<void> _remove(CustomLibraryList list, MultimediaItem item) async {
    final owner = widget.owner;
    final approved = await _confirmListAction(
      context,
      owner: owner,
      title: appText(
        context,
        english: 'Remove title?',
        arabic: 'إزالة العنوان؟',
      ),
      subject: item.title,
      description: appText(
        context,
        english: 'This title will only be removed from this list.',
        arabic: 'يزال العنوان من هذه القائمة فقط.',
      ),
      confirm: appText(
        context,
        english: 'Remove title',
        arabic: 'إزالة العنوان',
      ),
    );
    if (!approved ||
        !mounted ||
        !_ownsScope(ref.read(customListScopeProvider), owner)) {
      return;
    }
    try {
      await ref
          .read(customListsProvider.notifier)
          .removeTitle(owner, list.id, item);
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
    return Scaffold(
      appBar: _listPageHeader(
        context,
        appText(context, english: 'Custom list', arabic: 'قائمة مخصصة'),
        actions: [
          if (list != null)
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
                  case _ListAction.delete:
                    unawaited(_delete(list));
                }
              },
            ),
        ],
      ),
      floatingActionButton: list == null
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('custom-list-add-title'),
              onPressed: () => _addTitles(list),
              icon: const Icon(Icons.add_rounded),
              label: Text(
                appText(context, english: 'Add a title', arabic: 'إضافة عنوان'),
              ),
            ),
      body: !owned
          ? _ListNotice(
              icon: Icons.lock_outline_rounded,
              title: _scopeChangedTitle(context),
              description: _scopeChangedHint(context),
            )
          : rows == null
          ? _loadState(
              context,
              snapshot,
              onRetry: () => ref.invalidate(customListsProvider),
            )
          : list == null
          ? _ListNotice(
              icon: Icons.collections_bookmark_outlined,
              title: appText(
                context,
                english: 'This list no longer exists',
                arabic: 'القائمة لم تعد موجودة',
              ),
            )
          : SafeArea(
              top: false,
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(16),
                    sliver: SliverToBoxAdapter(child: _ListHeading(list: list)),
                  ),
                  if (list.items.isEmpty)
                    SliverToBoxAdapter(
                      child: _ListNotice(
                        icon: Icons.video_library_outlined,
                        title: appText(
                          context,
                          english: 'This list is empty',
                          arabic: 'القائمة فارغة',
                        ),
                        description: appText(
                          context,
                          english: 'Find anime or manga to add to this list.',
                          arabic: 'ابحث عن أنمي أو مانجا وأضفه إلى القائمة.',
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      sliver: SliverList.builder(
                        itemCount: list.items.length,
                        itemBuilder: (context, index) {
                          final item = list.items[index];
                          return Card(
                            key: ValueKey(item.url),
                            margin: const EdgeInsets.only(bottom: 8),
                            elevation: 0,
                            clipBehavior: Clip.antiAlias,
                            child: ListTile(
                              leading: _ListArtwork(
                                url: item.posterUrl,
                                width: 36,
                                height: 48,
                              ),
                              title: _nameText(context, item.title),
                              subtitle: Text(
                                item.contentType == MultimediaContentType.manga
                                    ? appText(
                                        context,
                                        english: 'Manga',
                                        arabic: 'مانجا',
                                      )
                                    : appText(
                                        context,
                                        english: 'Anime',
                                        arabic: 'أنمي',
                                      ),
                              ),
                              onTap: () {
                                if (_ownsScope(
                                  ref.read(customListScopeProvider),
                                  owner,
                                )) {
                                  openLibraryItem(context, item);
                                }
                              },
                              trailing: IconButton(
                                tooltip: appText(
                                  context,
                                  english: 'Remove ${item.title}',
                                  arabic: 'إزالة ${item.title}',
                                ),
                                onPressed: () => _remove(list, item),
                                icon: const Icon(
                                  Icons.remove_circle_outline_rounded,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 100)),
                ],
              ),
            ),
    );
  }
}

String _titleCount(BuildContext context, int count) =>
    appText(context, english: 'Titles: $count', arabic: 'عدد العناوين: $count');

class _ListHeading extends StatelessWidget {
  const _ListHeading({required this.list});
  final CustomLibraryList list;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.titleLarge;
    final name = Semantics(
      header: true,
      child: _nameText(context, list.name, style: titleStyle),
    );
    final count = Text(
      _titleCount(context, list.items.length),
      style: _captionStyle(context),
    );
    final description = list.description.isEmpty
        ? null
        : Text(list.description);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, box) {
            final largeText =
                MediaQuery.textScalerOf(context)
                    .scale(titleStyle?.fontSize ?? 22) >
                32;
            if (box.maxWidth < 320 && largeText) {
              // Let long names use the entire width instead of sharing the
              // enlarged heading line with the poster.
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  name,
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      _ListArtwork(url: list.coverUrl, width: 36, height: 48),
                      const SizedBox(width: 12),
                      Expanded(child: count),
                    ],
                  ),
                  if (description != null) ...[
                    const SizedBox(height: 8),
                    description,
                  ],
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ListArtwork(url: list.coverUrl, width: 64, height: 84),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      name,
                      const SizedBox(height: 4),
                      count,
                      if (description != null) ...[
                        const SizedBox(height: 8),
                        description,
                      ],
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ListArtwork extends StatelessWidget {
  const _ListArtwork({
    required this.url,
    required this.width,
    required this.height,
  });
  final String? url;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final local = ColoredBox(
      color: colors.primaryContainer,
      child: Center(
        child: Icon(
          Icons.collections_bookmark_outlined,
          color: colors.onPrimaryContainer,
        ),
      ),
    );
    final poster = url;
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: width,
          height: height,
          child: poster == null || poster.isEmpty
              ? local
              : CachedNetworkImage(
                  imageUrl: poster,
                  fit: BoxFit.cover,
                  memCacheWidth:
                      (width * MediaQuery.devicePixelRatioOf(context)).ceil(),
                  placeholder: (_, _) => local,
                  errorWidget: (_, _, _) => local,
                ),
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
  bool _saving = false;
  String? _error;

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
      'هذا العنوان ليس من كتالوج AnimeWitcher.' =>
        'This title is not in the AnimeWitcher catalog.',
      'القائمة لم تعد موجودة.' => 'This list no longer exists.',
      'اكتب اسمًا صالحًا للقائمة.' => 'Enter a valid list name.',
      'وصف القائمة طويل جدًا.' => 'The list description is too long.',
      _ => 'Could not save your change. Try again.',
    },
    arabic: message ?? 'تعذّر حفظ التغيير. حاول مجددًا.',
  );
}

void _showListError(BuildContext context, Object error) {
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(_listErrorText(context, error))));
}
