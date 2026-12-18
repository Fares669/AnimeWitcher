import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/extensions/item_provider_resolution.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/utils/catalog_vocabulary.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../details/presentation/widgets/details_hero_actions.dart';
import '../../../home/presentation/view_all_screen.dart';

/// Browsing from a manga opens a separate collection, without changing the
/// search tab's query, domain, filters or selected provider.
class MangaGenreChips extends ConsumerWidget {
  const MangaGenreChips({
    super.key,
    required this.genres,
    required this.sourceId,
  });

  final List<String> genres;
  final String? sourceId;

  Future<void> _open(
    BuildContext context,
    AnimeWitcherProvider source,
    String genre,
  ) async {
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final filters = ProviderSearchFilters(genres: {genre});
    final cancel = CancelToken();
    Future<ProviderMediaPage> loadPage(int offset) => source.searchMangaPage(
      '',
      filters,
      offset: offset,
      limit: source.searchPageSize,
      cancelToken: cancel,
    );
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (resultsContext) => ViewAllScreen(
            title: _genreLabel(resultsContext, genre),
            category: ViewAllCategory.providerContent,
            initialMediaList: const [],
            forcePortrait: true,
            emptyMessage:
                AppLocalizations.of(resultsContext)?.noResultsFound ??
                'لم يتم العثور على نتائج.',
            loadPage: loadPage,
            onTap: (item) => MangaDetailsRoute(
              $extra: MangaDetailsRouteExtra(
                item: item.provider == source.packageName
                    ? item
                    : item.copyWith(provider: source.packageName),
              ),
            ).push<void>(resultsContext),
          ),
        ),
      );
    } finally {
      cancel.cancel();
    }
  }

  String _genreLabel(BuildContext context, String genre) =>
      appUsesEnglish(context) ? catalogEnglishLabel('genres', genre) : genre;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = resolveItemProvider(
      ref.watch(extensionManagerProvider),
      sourceId,
      null, // Never use a different catalog for an unavailable source.
    );
    final canBrowse =
        source?.supportedTypes.contains(ProviderType.manga) == true;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Wrap(
      spacing: 7,
      runSpacing: 7,
      children: [
        for (final genre in genres)
          ActionChip(
            key: ValueKey<String>('manga-genre-$genre'),
            label: Text(_genreLabel(context, genre)),
            labelStyle: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurface,
              fontWeight: FontWeight.w600,
            ),
            color: const WidgetStatePropertyAll(kDetailsHeroGlassFallback),
            shape: const StadiumBorder(),
            side: BorderSide(
              color: colors.onSurfaceVariant.withValues(alpha: 0.16),
            ),
            onPressed: canBrowse ? () => _open(context, source!, genre) : null,
          ),
      ],
    );
  }
}
