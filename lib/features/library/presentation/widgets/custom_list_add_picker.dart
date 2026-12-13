import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/utils/catalog_request_window.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/fallback_poster_image.dart';
import '../../../../shared/widgets/poster_plate.dart';
import '../library_lists.dart' show libraryForegroundAccent;

/// The two title catalogs backed by the AnimeWitcher provider.
enum CustomListSearchKind { anime, manga }

typedef CustomListTitleSearch = Future<ProviderMediaPage> Function(
  String query, {
  required CustomListSearchKind kind,
  required int offset,
  required int limit,
  required CancelToken cancelToken,
});

/// Searches independently of the Search tab's query, history and filters.
/// [containsTitle] reads current membership; [onAdd] persists the result and
/// returns false if another action already added the title. A rejected write
/// throws, so the picker can offer a retry without claiming the title was saved.
/// If supplied, [ownerActive] belongs to the opening owner/catalog and stays
/// false permanently once that owner or catalog changes.
Future<void> showCustomListAddPicker(
  BuildContext context, {
  required String listTitle,
  required bool Function(MultimediaItem) containsTitle,
  required Future<bool> Function(MultimediaItem) onAdd,
  ValueListenable<bool>? ownerActive,
  CustomListTitleSearch? search,
}) => showDialog<void>(
  context: context,
  animationStyle: MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : null,
  builder: (_) {
    final picker = _CustomListAddPicker(
      listTitle: listTitle,
      containsTitle: containsTitle,
      onAdd: onAdd,
      ownerActive: ownerActive,
      search: search,
    );
    if (ownerActive == null) return picker;
    return ValueListenableBuilder<bool>(
      valueListenable: ownerActive,
      child: picker,
      builder: (context, active, child) => active
          ? child!
          : AlertDialog(
              title: Text(
                appText(
                  context,
                  english: 'This list is no longer available',
                  arabic: 'لم تعد هذه القائمة متاحة',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(AppLocalizations.of(context)!.close),
                ),
              ],
            ),
    );
  },
);

class _CustomListAddPicker extends ConsumerStatefulWidget {
  const _CustomListAddPicker({
    required this.listTitle,
    required this.containsTitle,
    required this.onAdd,
    required this.ownerActive,
    required this.search,
  });

  final String listTitle;
  final bool Function(MultimediaItem) containsTitle;
  final Future<bool> Function(MultimediaItem) onAdd;
  final ValueListenable<bool>? ownerActive;
  final CustomListTitleSearch? search;

  @override
  ConsumerState<_CustomListAddPicker> createState() => _PickerState();
}

enum _Stage { idle, loading, ready, error, loadingMore, moreError }

typedef _TitleKey = (bool, String);

_TitleKey _titleKey(MultimediaItem item) =>
    (item.contentType == MultimediaContentType.manga, item.url.trim());

class _PickerState extends ConsumerState<_CustomListAddPicker> {
  static const _pageSize = 30;
  static const _debounceDuration = Duration(milliseconds: 300);
  final _editor = TextEditingController();
  final _fieldFocus = FocusNode(debugLabel: 'Custom list title search');
  final _wait = CatalogRequestWindow();
  final _results = <MultimediaItem>[];
  final _seen = <_TitleKey>{};
  final _pending = <_TitleKey>{};
  final _added = <_TitleKey>{};
  final _addErrors = <_TitleKey>{};
  Timer? _debounce;
  CancelToken? _request;
  int _generation = 0;
  int? _nextOffset;
  String _query = '';
  _Stage _stage = _Stage.idle;
  CustomListSearchKind _kind = CustomListSearchKind.anime;

  bool get _ownerIsCurrent => widget.ownerActive?.value ?? true;

  void _cancelSearch() {
    _debounce?.cancel();
    _debounce = null;
    _wait.cancel();
    _request?.cancel();
    _request = null;
  }

  @override
  void dispose() {
    _cancelSearch();
    _editor.dispose();
    _fieldFocus.dispose();
    super.dispose();
  }

  void _updateQuery(String value, {CustomListSearchKind? kind}) {
    if (!_ownerIsCurrent) return;
    final query = value.trim();
    if (query == _query && (kind == null || kind == _kind)) return;
    _cancelSearch();
    final generation = ++_generation;
    setState(() {
      _query = query;
      if (kind != null) _kind = kind;
      _results.clear();
      _seen.clear();
      _nextOffset = null;
      _stage = query.isEmpty ? _Stage.idle : _Stage.loading;
    });
    if (query.isEmpty) return;
    _debounce = Timer(_debounceDuration, () {
      _debounce = null;
      unawaited(_search(generation));
    });
  }

  void _submit(String _) {
    _fieldFocus.unfocus();
    if (_debounce != null) {
      _debounce!.cancel();
      _debounce = null;
      unawaited(_search(_generation));
    } else if (_stage == _Stage.error) {
      unawaited(_search(_generation));
    }
  }

  Future<ProviderMediaPage> _readPage(
    String query,
    CustomListSearchKind kind,
    int offset,
    CancelToken token,
  ) async {
    final search = widget.search;
    if (search != null) {
      return search(
        query,
        kind: kind,
        offset: offset,
        limit: _pageSize,
        cancelToken: token,
      );
    }
    final provider = ref
        .read(extensionManagerProvider.notifier)
        .getProvider(animeWitcherNativeProviderId);
    if (provider == null || !provider.hasSearch) {
      throw StateError('AnimeWitcher catalog unavailable');
    }
    const filters = ProviderSearchFilters();
    return switch (kind) {
      CustomListSearchKind.anime => provider.searchPage(
        query,
        filters,
        offset: offset,
        limit: _pageSize,
        cancelToken: token,
      ),
      CustomListSearchKind.manga => provider.searchMangaPage(
        query,
        filters,
        offset: offset,
        limit: _pageSize,
        cancelToken: token,
      ),
    };
  }

  Future<void> _search(int generation, {bool more = false}) async {
    final offset = more ? _nextOffset : 0;
    if (!_ownerIsCurrent ||
        generation != _generation ||
        _query.isEmpty ||
        offset == null ||
        _request != null) {
      return;
    }
    final token = _request = CancelToken();
    final query = _query;
    final kind = _kind;
    setState(() => _stage = more ? _Stage.loadingMore : _Stage.loading);
    try {
      final page = await _wait.run(() => _readPage(query, kind, offset, token));
      if (!mounted || !_ownerIsCurrent || generation != _generation) return;
      setState(() {
        for (final item in page.items) {
          final key = _titleKey(item);
          if (key.$2.isNotEmpty && _seen.add(key)) _results.add(item);
        }
        _nextOffset = page.hasMore && page.nextOffset > offset
            ? page.nextOffset
            : null;
        _stage = _Stage.ready;
      });
    } catch (_) {
      token.cancel();
      if (!mounted || !_ownerIsCurrent || generation != _generation) return;
      setState(() => _stage = more ? _Stage.moreError : _Stage.error);
    } finally {
      if (identical(_request, token)) _request = null;
    }
  }

  Future<void> _add(MultimediaItem item) async {
    final key = _titleKey(item);
    if (!_seen.contains(key) ||
        _pending.contains(key) ||
        _added.contains(key)) {
      return;
    }
    if (widget.containsTitle(item)) {
      setState(() => _added.add(key));
      return;
    }
    setState(() {
      _pending.add(key);
      _addErrors.remove(key);
    });
    var saved = false;
    try {
      // False is also authoritative: the title was already in the list by
      // the time its write reached the manager.
      await widget.onAdd(item);
      saved = true;
    } catch (_) {
      // Keep the result and retry affordance in place.
    }
    if (!mounted || !_ownerIsCurrent) return;
    setState(() {
      _pending.remove(key);
      (saved ? _added : _addErrors).add(key);
    });
  }

  Widget _searchStatus(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return switch (_stage) {
      _Stage.idle => _PickerNotice(
        icon: Icons.search_rounded,
        message: appText(
          context,
          english: 'Find a title and add it directly to this list.',
          arabic: 'ابحث عن عنوان وأضفه مباشرةً إلى هذه القائمة.',
        ),
      ),
      _Stage.loading || _Stage.loadingMore => _PickerNotice(
        loading: true,
        message: appText(context, english: 'Searching…', arabic: 'جارٍ البحث…'),
      ),
      _Stage.error || _Stage.moreError => _PickerNotice(
        icon: Icons.error_outline_rounded,
        message: appText(
          context,
          english: 'Could not load results.',
          arabic: 'تعذّر تحميل نتائج البحث.',
        ),
        action: TextButton.icon(
          onPressed: () =>
              unawaited(_search(_generation, more: _stage == _Stage.moreError)),
          icon: const Icon(Icons.refresh_rounded),
          label: Text(l10n.retry),
        ),
      ),
      _Stage.ready when _nextOffset != null => Center(
        child: TextButton(
          onPressed: () => unawaited(_search(_generation, more: true)),
          child: Text(
            appText(context, english: 'More results', arabic: 'نتائج إضافية'),
          ),
        ),
      ),
      _Stage.ready when _results.isEmpty => _PickerNotice(
        icon: Icons.search_off_rounded,
        message: l10n.noResultsFound,
      ),
      _Stage.ready => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fieldAccent = libraryForegroundAccent(colors);
    final focusedBorder = theme.inputDecorationTheme.focusedBorder;
    final l10n = AppLocalizations.of(context)!;
    final direction = Directionality.of(context);
    final title = appText(
      context,
      english: 'Add to list',
      arabic: 'إضافة إلى القائمة',
    );
    final fieldLabel = appText(
      context,
      english: 'Search by title',
      arabic: 'ابحث بالاسم',
    );
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      constraints: const BoxConstraints(maxWidth: 520, maxHeight: 580),
      clipBehavior: Clip.antiAlias,
      child: CustomScrollView(
        primary: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 7),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(
                                  title,
                                  style: theme.textTheme.titleLarge,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                widget.listTitle,
                                textDirection: catalogTextDirection(
                                  widget.listTitle,
                                  fallback: direction,
                                ),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.close,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const ValueKey('custom-list-title-query'),
                    controller: _editor,
                    focusNode: _fieldFocus,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    cursorColor: fieldAccent,
                    textDirection: catalogTextDirection(
                      _query,
                      fallback: direction,
                    ),
                    onChanged: _updateQuery,
                    onSubmitted: _submit,
                    decoration: InputDecoration(
                      labelText: fieldLabel,
                      floatingLabelStyle: WidgetStateTextStyle.resolveWith(
                        (states) => TextStyle(
                          color: states.contains(WidgetState.focused)
                              ? fieldAccent
                              : colors.onSurfaceVariant,
                        ),
                      ),
                      focusedBorder: focusedBorder?.copyWith(
                        borderSide: focusedBorder.borderSide.copyWith(
                          color: fieldAccent,
                        ),
                      ),
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close_rounded),
                              tooltip: appText(
                                context,
                                english: 'Clear search',
                                arabic: 'مسح البحث',
                              ),
                              onPressed: () {
                                _editor.clear();
                                _updateQuery('');
                                _fieldFocus.requestFocus();
                              },
                            ),
                      filled: true,
                      fillColor: colors.surfaceContainerHigh,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(color: colors.outlineVariant),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final kind in CustomListSearchKind.values)
                        ChoiceChip(
                          label: Text(switch (kind) {
                            CustomListSearchKind.anime =>
                              l10n.searchDomainAnime,
                            CustomListSearchKind.manga =>
                              l10n.searchDomainManga,
                          }),
                          // Material chips can inherit a platform typeface
                          // instead of the bundled Arabic typeface.
                          labelStyle: TextStyle(
                            fontFamily: theme.textTheme.labelLarge?.fontFamily,
                          ),
                          checkmarkColor: fieldAccent,
                          selected: _kind == kind,
                          onSelected: (selected) {
                            if (selected) _updateQuery(_query, kind: kind);
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            sliver: SliverList.builder(
              itemCount: _results.length,
              itemBuilder: (_, index) {
                final item = _results[index];
                final key = _titleKey(item);
                return _TitleRow(
                  key: ValueKey(key),
                  item: item,
                  added:
                      !_pending.contains(key) &&
                      (_added.contains(key) || widget.containsTitle(item)),
                  pending: _pending.contains(key),
                  failed: _addErrors.contains(key),
                  onAdd: () => unawaited(_add(item)),
                );
              },
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
            sliver: SliverToBoxAdapter(child: _searchStatus(context)),
          ),
        ],
      ),
    );
  }
}

class _PickerNotice extends StatelessWidget {
  const _PickerNotice({
    required this.message,
    this.icon,
    this.loading = false,
    this.action,
  });

  final String message;
  final IconData? icon;
  final bool loading;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        children: [
          if (loading)
            const ExcludeSemantics(
              child: SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (icon != null)
            Icon(icon, size: 26, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

class _TitleRow extends StatefulWidget {
  const _TitleRow({
    super.key,
    required this.item,
    required this.added,
    required this.pending,
    required this.failed,
    required this.onAdd,
  });

  final MultimediaItem item;
  final bool added;
  final bool pending;
  final bool failed;
  final VoidCallback onAdd;

  @override
  State<_TitleRow> createState() => _TitleRowState();
}

class _TitleRowState extends State<_TitleRow> {
  FocusNode? _actionFocus;

  @override
  void dispose() {
    _actionFocus?.dispose();
    super.dispose();
  }

  Widget _action(BuildContext context) {
    final item = widget.item;
    final added = widget.added;
    final pending = widget.pending;
    final failed = widget.failed;
    final l10n = AppLocalizations.of(context)!;
    if (added || pending) {
      final label = added
          ? appText(context, english: 'Added', arabic: 'مضاف')
          : appText(context, english: 'Adding…', arabic: 'جارٍ الإضافة…');
      final status = Semantics(
        container: true,
        liveRegion: true,
        label: added
            ? appText(
                context,
                english: '${item.title} is in this list',
                arabic: '${item.title} موجود في القائمة',
              )
            : appText(
                context,
                english: 'Adding ${item.title}',
                arabic: 'جارٍ إضافة ${item.title}',
              ),
        child: ExcludeSemantics(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (added)
                const Icon(Icons.check_circle_outline_rounded, size: 18)
              else
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              const SizedBox(width: 6),
              Flexible(child: Text(label)),
            ],
          ),
        ),
      );
      final focus = _actionFocus;
      if (!pending || focus == null) return status;
      // Carry existing keyboard focus through Add → Adding → Retry without
      // making the pending status a tab stop or requesting focus back.
      return Focus(
        focusNode: focus,
        skipTraversal: true,
        includeSemantics: false,
        child: status,
      );
    }
    final focus = _actionFocus ??= FocusNode(
      debugLabel: 'Custom list row action',
    );
    // A supplied FocusNode carries its traversal flag from the pending status.
    focus.skipTraversal = false;
    return FilledButton.tonal(
      focusNode: focus,
      onPressed: widget.onAdd,
      child: Text(
        failed ? l10n.retry : appText(context, english: 'Add', arabic: 'إضافة'),
        textAlign: TextAlign.center,
        semanticsLabel: failed
            ? appText(
                context,
                english: 'Retry adding ${item.title}',
                arabic: 'أعد محاولة إضافة ${item.title}',
              )
            : appText(
                context,
                english: 'Add ${item.title}',
                arabic: 'إضافة ${item.title}',
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final added = widget.added;
    final failed = widget.failed;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final direction = Directionality.of(context);
    final l10n = AppLocalizations.of(context)!;
    final manga = item.contentType == MultimediaContentType.manga;
    final type = manga ? l10n.searchDomainManga : l10n.searchDomainAnime;
    final year = item.year;
    final placeholder = PosterPlate(
      seed: item.title,
      child: const Center(
        child: Icon(Icons.theaters_outlined, color: Colors.white70),
      ),
    );
    final summary = Row(
      children: [
        ExcludeSemantics(
          child: SizedBox(
            width: 40,
            height: 56,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: item.posterImageUrl.isEmpty
                  ? placeholder
                  : FallbackPosterImage(
                      imageUrl: item.posterImageUrl,
                      malId: null,
                      placeholder: (_) => placeholder,
                      errorWidget: (_) => placeholder,
                      memCacheWidth: 120,
                    ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                textDirection: catalogTextDirection(
                  item.title,
                  fallback: direction,
                ),
                textAlign: direction == TextDirection.rtl
                    ? TextAlign.right
                    : TextAlign.left,
                style: theme.textTheme.titleSmall,
              ),
              Text(
                year == null ? type : '$type · $year',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: LayoutBuilder(
            builder: (_, box) {
              final largeText = MediaQuery.textScalerOf(context).scale(14) > 22;
              final stacked = box.maxWidth < 220 || largeText || failed;
              if (!stacked) {
                return Row(
                  children: [
                    Expanded(child: summary),
                    const SizedBox(width: 10),
                    _action(context),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  summary,
                  if (failed && !added)
                    Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          appText(
                            context,
                            english: 'Could not add this title.',
                            arabic: 'تعذّرت إضافة هذا العنوان.',
                          ),
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: _action(context),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
