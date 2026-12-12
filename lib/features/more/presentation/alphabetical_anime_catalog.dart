import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart'
    show accountDataRevisionProvider;
import '../../../core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/item_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/utils/catalog_request_window.dart';
import '../../../core/utils/localized_text.dart';
import '../../home/presentation/view_all_screen.dart';
import 'more_sidebar_shell.dart';

String alphabeticalAnimeCatalogTitle(BuildContext context) =>
    appText(context, english: 'Anime catalog', arabic: 'قائمة الأنمي');

/// The official AnimeWitcher catalog, independent of the Search tab's active
/// source, query, filters and history. The provider orders the whole index;
/// sorting one visible page locally would break order across page boundaries.
class AlphabeticalAnimeCatalog extends ConsumerWidget {
  const AlphabeticalAnimeCatalog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = ref.watch(
      extensionManagerProvider.select(
        (sources) =>
            resolveItemProvider(sources, animeWitcherNativeProviderId, null),
      ),
    );
    final hidesEcchi = ref.watch(
      accountDataRevisionProvider.select(
        (_) =>
            provider is AnimeWitcherNativeProvider &&
            provider.hidesEcchiInDiscovery,
      ),
    );
    return _AnimeIndex(
      key: ValueKey((provider, hidesEcchi)),
      provider: provider,
    );
  }
}

class _AnimeIndex extends StatefulWidget {
  const _AnimeIndex({super.key, required this.provider});

  final AnimeWitcherProvider? provider;

  @override
  State<_AnimeIndex> createState() => _AnimeIndexState();
}

class _AnimeIndexState extends State<_AnimeIndex> {
  final _wait = CatalogRequestWindow();
  CancelToken? _request;

  Future<ProviderMediaPage> _loadPage(int offset) async {
    final provider = widget.provider;
    if (provider == null || !provider.hasSearch) {
      throw StateError('AnimeWitcher catalog unavailable');
    }
    final token = _request = CancelToken();
    try {
      return await _wait.run(
        () => provider.searchPage(
          '',
          const ProviderSearchFilters(sort: 'name_asc'),
          offset: offset,
          limit: provider.searchPageSize,
          cancelToken: token,
        ),
      );
    } catch (_) {
      token.cancel();
      rethrow;
    } finally {
      if (identical(_request, token)) _request = null;
    }
  }

  @override
  void dispose() {
    _wait.cancel();
    _request?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ViewAllScreen(
    title: alphabeticalAnimeCatalogTitle(context),
    initialMediaList: const [],
    category: ViewAllCategory.providerContent,
    loadPage: _loadPage,
    canPop: !MorePaneScope.of(context) && Navigator.of(context).canPop(),
    fitHeaderTitle: true,
    forcePortrait: true,
    emptyMessage: appText(
      context,
      english: 'There are no titles in the anime catalog.',
      arabic: 'لا توجد أعمال في قائمة الأنمي.',
    ),
  );
}
