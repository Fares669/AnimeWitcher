import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
// Match existing Material widgets until AnimeWitcher migrates its UI.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../domain/custom_library_list.dart';
import '../custom_lists_provider.dart';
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

class CustomListsScreen extends ConsumerWidget {
  const CustomListsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(customListScopeProvider);
    final scope = current?.isCurrentAccount == true ? current : null;
    final snapshot = ref.watch(customListsProvider);
    final lists = scope == null ? null : snapshot.asData?.value;
    return Scaffold(
      appBar: AppBar(title: const Text('قوائمي')),
      floatingActionButton: scope == null || lists == null || lists.isEmpty
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('custom-list-create'),
              onPressed: () => _editList(context, ref, scope),
              icon: const Icon(Icons.add_rounded),
              label: const Text('قائمة جديدة'),
            ),
      body: scope == null
          ? const _ListNotice(
              icon: Icons.lock_outline_rounded,
              title: 'قوائمك غير متاحة الآن',
              description: 'تظهر قوائمك مع حسابك وكتالوج AnimeWitcher.',
            )
          : lists == null
          ? _loadState(
              snapshot,
              onRetry: () => ref.invalidate(customListsProvider),
            )
          : lists.isEmpty
          ? _ListNotice(
              icon: Icons.collections_bookmark_outlined,
              title: 'ما عندك قوائم مخصصة',
              description: 'اجمع الأنمي والمانجا اللي تحبها. القوائم محفوظة على هذا الجهاز.',
              action: FilledButton.icon(
                key: const ValueKey('custom-list-create'),
                onPressed: () => _editList(context, ref, scope),
                icon: const Icon(Icons.add_rounded),
                label: const Text('قائمة جديدة'),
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
                        'قوائمك محفوظة على هذا الجهاز.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    );
                  }
                  final list = lists[index - 1];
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
                      title: Text(list.name),
                      subtitle: Text(
                        list.description.isEmpty
                            ? _titleCount(list.items.length)
                            : '${_titleCount(list.items.length)} · ${list.description}',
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
    final ownerActive = ValueNotifier(true);
    final subscription = ref.listenManual(customListScopeProvider, (
      _,
      current,
    ) {
      if (ownerActive.value && !_ownsScope(current, owner)) {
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
          final rows = ref.read(customListsProvider).asData?.value;
          return rows != null &&
              customListById(rows, list.id)?.containsTitle(item) == true;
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
      title: 'حذف القائمة؟',
      subject: list.name,
      description: 'تُحذف القائمة المخصصة فقط، وتبقى مكتبتك وتنزيلاتك كما هي.',
      confirm: 'حذف القائمة',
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
      title: 'إزالة العنوان؟',
      subject: item.title,
      description: 'يزال العنوان من هذه القائمة فقط.',
      confirm: 'إزالة العنوان',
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
      appBar: AppBar(
        title: const Text('قائمة مخصصة'),
        actions: [
          if (list != null)
            PopupMenuButton<_ListAction>(
              key: const ValueKey('custom-list-actions'),
              tooltip: 'خيارات القائمة',
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: _ListAction.edit,
                  child: Text('تعديل القائمة'),
                ),
                PopupMenuItem(
                  value: _ListAction.delete,
                  child: Text('حذف القائمة'),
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
              label: const Text('إضافة عنوان'),
            ),
      body: !owned
          ? const _ListNotice(
              icon: Icons.lock_outline_rounded,
              title: 'تغيّر الحساب أو المصدر',
              description: 'ارجع إلى المكتبة لفتح قوائمك الحالية.',
            )
          : rows == null
          ? _loadState(
              snapshot,
              onRetry: () => ref.invalidate(customListsProvider),
            )
          : list == null
          ? const _ListNotice(
              icon: Icons.collections_bookmark_outlined,
              title: 'القائمة لم تعد موجودة',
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
                    const SliverToBoxAdapter(
                      child: _ListNotice(
                        icon: Icons.video_library_outlined,
                        title: 'القائمة فارغة',
                        description: 'ابحث عن أنمي أو مانجا وأضفه إلى القائمة.',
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
                              title: Text(item.title),
                              subtitle: Text(
                                item.contentType == MultimediaContentType.manga
                                    ? 'مانجا'
                                    : 'أنمي',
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
                                tooltip: 'إزالة ${item.title}',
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

String _titleCount(int count) => 'عدد العناوين: $count';

class _ListHeading extends StatelessWidget {
  const _ListHeading({required this.list});
  final CustomLibraryList list;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _ListArtwork(url: list.coverUrl, width: 64, height: 84),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(list.name, style: theme.textTheme.titleLarge),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _titleCount(list.items.length),
                    style: theme.textTheme.bodySmall,
                  ),
                  if (list.description.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(list.description),
                  ],
                ],
              ),
            ),
          ],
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
  AsyncValue<List<CustomLibraryList>> state, {
  required VoidCallback onRetry,
}) => state.hasError
    ? _ListNotice(
        icon: Icons.error_outline_rounded,
        title: 'تعذّر قراءة قوائمك',
        description: 'لم تُمسح بيانات القوائم.',
        action: OutlinedButton(
          onPressed: onRetry,
          child: const Text('حاول مجددًا'),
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
  Widget build(BuildContext context) => Center(
    child: Padding(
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
    ),
  );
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
        title: const Text('تغيّر الحساب أو المصدر'),
        content: const Text('ارجع إلى المكتبة لفتح قوائمك الحالية.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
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
              Text(subject),
              const SizedBox(height: 8),
              Text(description),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('إلغاء'),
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
  late final _name = TextEditingController(text: widget.list?.name);
  late final _description = TextEditingController(
    text: widget.list?.description,
  );
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_saving || _form.currentState?.validate() != true) return;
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
        _error = _listErrorText(error);
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(widget.list == null ? 'قائمة جديدة' : 'تعديل القائمة'),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const ValueKey('custom-list-name'),
              controller: _name,
              enabled: !_saving,
              maxLength: customListNameLimit,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'اسم القائمة'),
              validator: (value) => isCustomListNameValid(value ?? '')
                  ? null
                  : 'اكتب اسمًا للقائمة',
            ),
            TextFormField(
              key: const ValueKey('custom-list-description'),
              controller: _description,
              enabled: !_saving,
              maxLength: customListDescriptionLimit,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(labelText: 'الوصف (اختياري)'),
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
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const ValueKey('custom-list-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ'),
        ),
      ],
    ),
  );
}

String _listErrorText(Object error) => error is CustomListException
    ? error.message
    : 'تعذّر حفظ التغيير. حاول مجددًا.';

void _showListError(BuildContext context, Object error) {
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(_listErrorText(error))));
}
