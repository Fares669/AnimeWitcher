import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/item_provider_resolution.dart';
import '../../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';
import '../../../home/presentation/widgets/news_section.dart';
import '../../../news/presentation/news_list_screen.dart';
import '../../../news/presentation/news_utils.dart';
import 'details_section_visibility.dart';

/// The Algolia news index uses Anime Witcher's own catalog IDs, not MAL IDs,
/// display titles, or another source's identifiers.
class DetailsAnimeNews extends ConsumerWidget {
  const DetailsAnimeNews({super.key, required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isAnimeWitcherAccountItem(item)) return const SizedBox.shrink();
    final id = AnimeWitcherSyncIds.animeIdFromUrl(item.url);
    if (id == null) return const SizedBox.shrink();
    final provider = ref.watch(
      itemSourceProvider(animeWitcherNativeProviderId),
    );
    if (provider is! AnimeWitcherNativeProvider) return const SizedBox.shrink();
    return DetailsAnimeNewsSection(
      key: ValueKey((provider, id)),
      animeId: id,
      animeTitle: item.title,
      loadPage: (offset) => provider.getAnimeNewsPage(id, offset: offset),
    );
  }
}

class DetailsAnimeNewsSection extends StatefulWidget {
  const DetailsAnimeNewsSection({
    super.key,
    required this.animeId,
    required this.animeTitle,
    required this.loadPage,
  });

  final String animeId;
  final String animeTitle;
  final Future<ProviderNewsPage> Function(int offset) loadPage;

  @override
  State<DetailsAnimeNewsSection> createState() =>
      _DetailsAnimeNewsSectionState();
}

class _DetailsAnimeNewsSectionState extends State<DetailsAnimeNewsSection> {
  ScrollPosition? _position;
  ProviderNewsPage? _preview;
  Object? _request;
  bool _checkScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(_position, position)) return;
    _position?.removeListener(_scheduleVisibilityCheck);
    _position = position?..addListener(_scheduleVisibilityCheck);
  }

  @override
  void didUpdateWidget(covariant DetailsAnimeNewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animeId != widget.animeId) {
      _request = null;
      _preview = null;
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_scheduleVisibilityCheck);
    super.dispose();
  }

  void _scheduleVisibilityCheck() {
    if (_request != null || _checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted || _request != null || !detailsSectionIsOnScreen(context)) {
        return;
      }
      _loadPreview();
    });
  }

  Future<void> _loadPreview() async {
    final token = _request = Object();
    ProviderNewsPage page;
    try {
      page = await widget.loadPage(0);
    } catch (_) {
      // An optional feed must not fail or stall the surrounding details page.
      page = const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
    }
    if (mounted && identical(_request, token)) setState(() => _preview = page);
  }

  void _openList(ProviderNewsPage preview) {
    final load = widget.loadPage;
    final title = widget.animeTitle.trim();
    pushOverTaskbar<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => NewsListScreen(
          title: title.isEmpty ? 'أخبار الأنمي' : 'أخبار $title',
          initialItems: preview.items,
          initialNextOffset: preview.nextOffset,
          initialHasMore: preview.hasMore,
          loadPage: (offset, _) => load(offset),
          onOpen: openNewsUrl,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    if (preview == null) {
      _scheduleVisibilityCheck();
      // A non-zero anchor is needed for viewport intersection before the API
      // has told us whether there is even a section to show.
      return const SizedBox(width: double.infinity, height: 1);
    }
    if (preview.items.isEmpty) return const SizedBox.shrink();
    final showMore =
        preview.hasMore ||
        preview.items.length >= animeWitcherRelatedNewsPageSize;
    return NewsSection(
      title: 'أخبار الأنمي',
      items: preview.items,
      onOpen: openNewsUrl,
      viewAllLabel: AppLocalizations.of(context)!.showMore,
      onViewAll: showMore ? () => _openList(preview) : null,
    );
  }
}
